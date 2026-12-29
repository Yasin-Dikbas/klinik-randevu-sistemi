-- Exercises functions, views, procedures and triggers. Everything is rolled back.
\set ON_ERROR_STOP on
BEGIN;
DO $$
DECLARE
    v_user int := (SELECT user_id FROM app_users WHERE username = 'sekreter1');
    v_doctor int; v_p1 int; v_p2 int; v_appt int; v_past int; v_exam int; v_rx int; v_count int; v_slots int; v_doctor2 int; v_dept int; v_items jsonb;
    v_day date := date_trunc('week', CURRENT_DATE)::date + 42;
    v_start timestamptz := v_day + TIME '09:00';
BEGIN
    SELECT min(doctor_id) INTO v_doctor2 FROM doctors;
    SELECT min(department_id) INTO v_dept FROM departments;
    SELECT jsonb_agg(jsonb_build_object('medicine_id', medicine_id, 'dose', '1 tablet', 'times_per_day', 2, 'duration_days', 7))
    INTO v_items FROM (SELECT medicine_id FROM medicines ORDER BY 1 LIMIT 2) m;
    PERFORM set_config('clinic.user_id', v_user::text, true);

    ASSERT calculate_age('2000-06-15', '2020-06-14') = 19 AND calculate_age('2000-06-15', '2020-06-15') = 20, 'age';
    ASSERT mask_national_id('12345678901') = '123******01', 'mask id';
    ASSERT mask_phone('05001234567') = '0500*****67', 'mask phone';

    INSERT INTO doctors (department_id, license_no, title, first_name, last_name)
    SELECT min(department_id), 'T-1', 'Dr.', 'Test', 'Doctor' FROM departments RETURNING doctor_id INTO v_doctor;
    INSERT INTO patients (national_id, first_name, last_name, birth_date, gender, phone)
    VALUES ('99999999901', 'Test', 'One', '1990-01-01', 'F', '05000000001') RETURNING patient_id INTO v_p1;
    INSERT INTO patients (national_id, first_name, last_name, birth_date, gender, phone)
    VALUES ('99999999902', 'Test', 'Two', '1990-01-01', 'M', '05000000002') RETURNING patient_id INTO v_p2;

    SELECT count(*) INTO v_slots FROM available_slots(v_doctor, v_day);
    ASSERT v_slots = 21, 'empty weekday has 21 slots';
    ASSERT NOT EXISTS (SELECT FROM available_slots(v_doctor, v_day + 5)), 'weekend';
    ASSERT NOT EXISTS (SELECT FROM available_slots(v_doctor, CURRENT_DATE - 7)), 'past';

    CALL create_appointment(v_p1, v_doctor, v_start, v_appt);
    ASSERT (SELECT created_by = v_user AND status = 'scheduled' FROM appointments WHERE appointment_id = v_appt), 'created';
    SELECT count(*) INTO v_slots FROM available_slots(v_doctor, v_day);
    ASSERT v_slots = 20, 'slot is taken';
    BEGIN CALL create_appointment(v_p2, v_doctor, v_start, v_count); ASSERT false, 'double booking';
    EXCEPTION WHEN raise_exception THEN NULL; END;
    BEGIN CALL create_appointment(v_p2, v_doctor, v_day + TIME '12:20', v_count); ASSERT false, 'lunch break';
    EXCEPTION WHEN raise_exception THEN NULL; END;
    BEGIN CALL create_appointment(v_p1, v_doctor2, v_start, v_count); ASSERT false, 'patient overlap';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%hastanın%', SQLERRM; END;
    BEGIN CALL create_appointment(-1, v_doctor, v_start + INTERVAL '1 hour', v_count); ASSERT false, 'unknown patient';
    EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE 'Hasta bulunamadı%', SQLERRM; END;

    BEGIN CALL complete_examination(v_appt, 'x', 'y', NULL, v_exam); ASSERT false, 'future examination';
    EXCEPTION WHEN raise_exception THEN NULL; END;
    BEGIN CALL cancel_appointment(v_appt, ' '); ASSERT false, 'empty reason';
    EXCEPTION WHEN raise_exception THEN NULL; END;
    BEGIN CALL mark_no_show(v_appt); ASSERT false, 'future no-show';
    EXCEPTION WHEN raise_exception THEN NULL; END;
    CALL cancel_appointment(v_appt, 'Hasta talebi');
    BEGIN CALL cancel_appointment(v_appt, 'again'); ASSERT false, 'double cancel';
    EXCEPTION WHEN raise_exception THEN NULL; END;
    CALL create_appointment(v_p2, v_doctor, v_start, v_count);

    INSERT INTO appointments (patient_id, doctor_id, start_at, end_at)
    VALUES (v_p1, v_doctor, '2020-01-06 10:00', '2020-01-06 10:20') RETURNING appointment_id INTO v_past;
    BEGIN
        CALL mark_no_show(v_past);
        ASSERT (SELECT status = 'no_show' FROM appointments WHERE appointment_id = v_past), 'no-show';
        BEGIN CALL mark_no_show(v_past); ASSERT false, 'double no-show';
        EXCEPTION WHEN raise_exception THEN NULL; END;
        RAISE EXCEPTION 'undo' USING ERRCODE = 'P0002';
    EXCEPTION WHEN no_data_found THEN NULL; END;
    CALL complete_examination(v_past, 'Baş ağrısı', 'Migren', NULL, v_exam);
    ASSERT (SELECT status = 'completed' FROM appointments WHERE appointment_id = v_past), 'completed';
    BEGIN CALL create_prescription(v_exam, '[]', v_count); ASSERT false, 'empty prescription';
    EXCEPTION WHEN raise_exception THEN NULL; END;
    ASSERT NOT EXISTS (SELECT FROM prescriptions WHERE examination_id = v_exam), 'empty prescription left behind';
    CALL create_prescription(v_exam, v_items, v_rx);

    ASSERT (SELECT national_id = '999******01' AND age >= 30 FROM v_patients_masked WHERE patient_id = v_p1), 'v_patients_masked';
    ASSERT (SELECT diagnosis = 'Migren' FROM v_patient_history WHERE patient_id = v_p1), 'v_patient_history';
    ASSERT (SELECT count(*) = 2 FROM v_prescription_details WHERE prescription_id = v_rx), 'v_prescription_details';
    ASSERT (SELECT upcoming = 1 FROM v_doctor_workload WHERE doctor_id = v_doctor), 'v_doctor_workload';
    ASSERT (SELECT sum(appointment_count) FROM v_department_stats) = (SELECT count(*) FROM appointments), 'v_department_stats';
    ASSERT (SELECT count(*) FROM v_daily_appointments) = (SELECT count(*) FROM appointments WHERE start_at::date = CURRENT_DATE), 'v_daily_appointments';

    ASSERT (SELECT count(*) = 2 AND bool_and(user_id = v_user) FROM audit_log WHERE table_name = 'appointments' AND record_id = v_appt), 'audit insert + update';
    ASSERT (SELECT new_data ->> 'national_id' = '999******01' AND new_data ->> 'phone' = '0500*****01' AND old_data IS NULL
            FROM audit_log WHERE table_name = 'patients' AND record_id = v_p1), 'audit masking';
    SELECT count(*) INTO v_count FROM audit_log;
    UPDATE patients SET phone = phone WHERE patient_id = v_p1;
    ASSERT (SELECT count(*) = v_count FROM audit_log), 'no-op update is not logged';
    DELETE FROM patients WHERE patient_id = (SELECT patient_id FROM patients p WHERE NOT EXISTS (SELECT FROM appointments a WHERE a.patient_id = p.patient_id) LIMIT 1);

    CALL create_doctor(v_dept, 'T-2', 'Dr.', 'Yeni', 'Doktor', 'yeni.doktor', 'Demo1234!', v_doctor2);
    ASSERT (SELECT role = 'doctor' AND display_name = 'Dr. Yeni Doktor' FROM authenticate('yeni.doktor', 'Demo1234!')), 'new doctor can log in';
    BEGIN CALL create_doctor(v_dept, 'T-2', 'Dr.', 'A', 'B', 'baska.doktor', 'Demo1234!', v_count);
        ASSERT false, 'duplicate license'; EXCEPTION WHEN unique_violation THEN NULL; END;
    ASSERT NOT EXISTS (SELECT FROM app_users WHERE username = 'baska.doktor'), 'login left behind';
    BEGIN CALL create_user('kisa.sifre', '1234567', 'secretary', v_count); ASSERT false, 'short password';
    EXCEPTION WHEN raise_exception THEN NULL; END;
    CALL create_appointment(v_p1, v_doctor2, v_start + INTERVAL '2 hours', v_appt);
    BEGIN CALL set_doctor_active(v_doctor2, false); ASSERT false, 'doctor with upcoming appointments';
    EXCEPTION WHEN raise_exception THEN NULL; END;
    CALL cancel_appointment(v_appt, 'test');
    CALL set_doctor_active(v_doctor2, false);
    ASSERT NOT EXISTS (SELECT FROM authenticate('yeni.doktor', 'Demo1234!')), 'inactive doctor cannot log in';
    ASSERT (SELECT NOT is_user_active(user_id) FROM doctors WHERE doctor_id = v_doctor2), 'open session ends';
    BEGIN CALL set_user_active(v_user, false); ASSERT false, 'own account';
    EXCEPTION WHEN raise_exception THEN NULL; END;
    RAISE NOTICE 'PASS  functions, views, procedures and triggers';
END $$;
ROLLBACK;
