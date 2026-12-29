SET search_path = clinic, public;

CREATE SEQUENCE IF NOT EXISTS prescription_no_seq;
SELECT setval('prescription_no_seq', coalesce(max(right(prescription_no, 8)::bigint), 0) + 1, false) FROM prescriptions;

CREATE OR REPLACE PROCEDURE create_appointment(
    p_patient_id integer, p_doctor_id integer, p_start_at timestamptz, INOUT p_appointment_id integer DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT FROM available_slots(p_doctor_id, p_start_at::date) WHERE slot_start = p_start_at) THEN
        RAISE EXCEPTION 'Doktor bu saatte uygun değil.' USING ERRCODE = 'P0001';
    END IF;
    INSERT INTO appointments (patient_id, doctor_id, created_by, start_at, end_at)
    VALUES (p_patient_id, p_doctor_id, current_app_user_id(), p_start_at, p_start_at + INTERVAL '20 minutes')
    RETURNING appointment_id INTO p_appointment_id;
EXCEPTION
    -- Also covers two users booking the same slot at the same moment.
    WHEN exclusion_violation THEN
        RAISE EXCEPTION 'Doktorun veya hastanın bu saatte başka bir randevusu var.' USING ERRCODE = 'P0001';
    WHEN foreign_key_violation THEN
        RAISE EXCEPTION 'Hasta bulunamadı.' USING ERRCODE = 'P0001';
END $$;

CREATE OR REPLACE PROCEDURE cancel_appointment(p_appointment_id integer, p_reason text)
LANGUAGE plpgsql AS $$
BEGIN
    IF coalesce(trim(p_reason), '') = '' THEN
        RAISE EXCEPTION 'İptal nedeni zorunludur.' USING ERRCODE = 'P0001';
    END IF;
    UPDATE appointments SET status = 'cancelled', cancel_reason = trim(p_reason)
    WHERE appointment_id = p_appointment_id AND status = 'scheduled';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Yalnızca planlanmış randevular iptal edilebilir.' USING ERRCODE = 'P0001';
    END IF;
END $$;

CREATE OR REPLACE PROCEDURE mark_no_show(p_appointment_id integer)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE appointments SET status = 'no_show'
    WHERE appointment_id = p_appointment_id AND status = 'scheduled' AND start_at <= now();
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Yalnızca saati gelmiş, planlanmış randevu "gelmedi" olarak işaretlenebilir.' USING ERRCODE = 'P0001';
    END IF;
END $$;

-- Saves the examination and closes the appointment together, or neither.
CREATE OR REPLACE PROCEDURE complete_examination(
    p_appointment_id integer, p_complaint text, p_diagnosis text, p_notes text, INOUT p_examination_id integer DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE appointments SET status = 'completed'
    WHERE appointment_id = p_appointment_id AND status = 'scheduled' AND start_at < CURRENT_DATE + 1;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Muayene yalnızca günü gelmiş, planlanmış randevu için kaydedilebilir.' USING ERRCODE = 'P0001';
    END IF;
    INSERT INTO examinations (appointment_id, complaint, diagnosis, notes)
    VALUES (p_appointment_id, p_complaint, p_diagnosis, p_notes)
    RETURNING examination_id INTO p_examination_id;
END $$;

-- p_items: [{"medicine_id": 1, "dose": "1 tablet", "times_per_day": 2, "duration_days": 7}, ...]
CREATE OR REPLACE PROCEDURE create_prescription(
    p_examination_id integer, p_items jsonb, INOUT p_prescription_id integer DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO prescriptions (examination_id, prescription_no)
    VALUES (p_examination_id, 'RX-' || lpad(nextval('prescription_no_seq')::text, 8, '0'))
    RETURNING prescription_id INTO p_prescription_id;

    INSERT INTO prescription_items (prescription_id, medicine_id, dose, times_per_day, duration_days)
    SELECT p_prescription_id, i.medicine_id, i.dose, i.times_per_day, i.duration_days
    FROM jsonb_to_recordset(p_items) AS i (medicine_id integer, dose text, times_per_day smallint, duration_days smallint);
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Reçetede en az bir ilaç olmalıdır.' USING ERRCODE = 'P0001';
    END IF;
END $$;

CREATE OR REPLACE PROCEDURE create_user(p_username text, p_password text, p_role text, INOUT p_user_id integer DEFAULT NULL)
LANGUAGE plpgsql AS $$
BEGIN
    IF length(coalesce(p_password, '')) < 8 THEN
        RAISE EXCEPTION 'Şifre en az 8 karakter olmalıdır.' USING ERRCODE = 'P0001';
    END IF;
    INSERT INTO app_users (username, password_hash, role)
    VALUES (p_username, crypt(p_password, gen_salt('bf', 8)), p_role)
    RETURNING user_id INTO p_user_id;
END $$;

-- Creates the login account and the doctor together, or neither.
CREATE OR REPLACE PROCEDURE create_doctor(
    p_department_id integer, p_license_no text, p_title text, p_first_name text, p_last_name text,
    p_username text, p_password text, INOUT p_doctor_id integer DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE v_user_id integer;
BEGIN
    CALL create_user(p_username, p_password, 'doctor', v_user_id);
    INSERT INTO doctors (user_id, department_id, license_no, title, first_name, last_name)
    VALUES (v_user_id, p_department_id, p_license_no, p_title, p_first_name, p_last_name)
    RETURNING doctor_id INTO p_doctor_id;
END $$;

-- Doctors are never deleted, so that their past appointments keep a valid reference.
CREATE OR REPLACE PROCEDURE set_doctor_active(p_doctor_id integer, p_active boolean)
LANGUAGE plpgsql AS $$
DECLARE v_user_id integer;
BEGIN
    IF NOT p_active AND EXISTS (
        SELECT FROM appointments WHERE doctor_id = p_doctor_id AND status = 'scheduled' AND start_at > now()) THEN
        RAISE EXCEPTION 'Doktorun yaklaşan randevuları var. Önce bu randevuları iptal edin.' USING ERRCODE = 'P0001';
    END IF;
    UPDATE doctors SET is_active = p_active WHERE doctor_id = p_doctor_id RETURNING user_id INTO v_user_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Doktor bulunamadı.' USING ERRCODE = 'P0001';
    END IF;
    UPDATE app_users SET is_active = p_active WHERE user_id = v_user_id;
END $$;

CREATE OR REPLACE PROCEDURE set_user_active(p_user_id integer, p_active boolean)
LANGUAGE plpgsql AS $$
BEGIN
    IF p_user_id = current_app_user_id() THEN
        RAISE EXCEPTION 'Kendi hesabınızı kapatamazsınız.' USING ERRCODE = 'P0001';
    END IF;
    UPDATE app_users SET is_active = p_active WHERE user_id = p_user_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Kullanıcı bulunamadı.' USING ERRCODE = 'P0001';
    END IF;
END $$;
