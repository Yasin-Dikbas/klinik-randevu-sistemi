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
