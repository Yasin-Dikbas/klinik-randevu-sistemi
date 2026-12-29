-- Switches to each role and checks what it can and cannot do. Everything is rolled back.
\set ON_ERROR_STOP on
BEGIN;
DO $$
DECLARE
    v_sec int; v_doc_user int; v_doc int; v_own int; v_other int; v_past int; v_other_appt int;
    v_patient int; v_appt int; v_exam int; v_rx int; v_med int; v_sql text; v_case record;
    v_start timestamptz := date_trunc('week', CURRENT_DATE) + INTERVAL '42 days 9 hours';
BEGIN
    SELECT user_id INTO v_sec FROM app_users WHERE username = 'sekreter1';
    SELECT doctor_id, user_id INTO v_doc, v_doc_user FROM doctors ORDER BY 1 LIMIT 1;
    SELECT count(*) INTO v_own FROM appointments WHERE doctor_id = v_doc;
    SELECT min(medicine_id) INTO v_med FROM medicines;
    SELECT appointment_id INTO v_other_appt FROM appointments a
    WHERE doctor_id <> v_doc AND status = 'cancelled' LIMIT 1;

    SET LOCAL ROLE clinic_app;
    ASSERT (SELECT role = 'secretary' AND user_id = v_sec FROM authenticate('sekreter1', 'Demo1234!')), 'login';
    ASSERT NOT EXISTS (SELECT FROM authenticate('sekreter1', 'wrong')), 'wrong password';

    SET LOCAL ROLE clinic_secretary;
    PERFORM set_config('clinic.user_id', v_sec::text, true);
    ASSERT (SELECT bool_and(national_id LIKE '%******%') FROM v_patients_masked), 'masked';
    INSERT INTO patients (national_id, first_name, last_name, birth_date, gender, phone)
    VALUES ('99999999901', 'Test', 'One', '1990-01-01', 'F', '05000000001') RETURNING patient_id INTO v_patient;
    ASSERT (SELECT patient_id = v_patient AND national_id = '999******01' FROM find_patient('99999999901')), 'find_patient';
    CALL create_appointment(v_patient, v_doc, v_start, v_appt);
    CALL cancel_appointment(v_appt, 'test');
    PERFORM count(*) FROM v_daily_appointments;

    RESET ROLE;
    INSERT INTO appointments (patient_id, doctor_id, start_at, end_at)
    VALUES (v_patient, v_doc, '2020-01-06 10:00', '2020-01-06 10:20') RETURNING appointment_id INTO v_past;

    SET LOCAL ROLE clinic_doctor;
    PERFORM set_config('clinic.user_id', v_doc_user::text, true);
    ASSERT (SELECT count(*) = v_own + 2 AND bool_and(doctor_id = v_doc) FROM appointments), 'doctor sees only own appointments';
    ASSERT (SELECT count(*) = v_own + 2 FROM v_doctor_appointments), 'v_doctor_appointments';
    ASSERT (SELECT count(*) > 0 AND bool_and(doctor_id = v_doc) FROM v_patient_history), 'v_patient_history';
    ASSERT (SELECT count(*) > 0 AND bool_and(doctor_id = v_doc) FROM v_prescription_details), 'v_prescription_details';
    ASSERT (SELECT national_id = '99999999901' FROM patients WHERE patient_id = v_patient), 'doctor sees the full ID';
    CALL complete_examination(v_past, 'c', 'secret diagnosis', NULL, v_exam);
    CALL create_prescription(v_exam, jsonb_build_array(jsonb_build_object('medicine_id', v_med, 'dose', '1', 'times_per_day', 1, 'duration_days', 1)), v_rx);

    PERFORM set_config('clinic.user_id', '', true);
    ASSERT NOT EXISTS (SELECT FROM appointments) AND NOT EXISTS (SELECT FROM patients), 'no user, no rows';
    PERFORM set_config('clinic.user_id', v_doc_user::text, true);

    SET LOCAL ROLE clinic_admin;
    ASSERT EXISTS (SELECT FROM audit_log WHERE table_name = 'examinations' AND record_id = v_exam), 'audit';
    ASSERT NOT EXISTS (SELECT FROM audit_log WHERE new_data::text LIKE '%secret diagnosis%'), 'diagnosis in audit log';
    ASSERT (SELECT count(*) = 10 FROM v_department_stats), 'v_department_stats';
    PERFORM count(*) FROM v_doctor_workload;
    CALL refresh_statistics();
    ASSERT (SELECT sum(completed + cancelled + no_show) > 100000 FROM mv_monthly_stats), 'mv_monthly_stats';
    ASSERT EXISTS (SELECT FROM v_patients_masked WHERE search_name LIKE '%ayse sahin%' AND first_name = 'Ayşe'), 'name search';

    FOR v_case IN SELECT * FROM (VALUES
        ('clinic_app',       'SELECT * FROM patients'),
        ('clinic_app',       'SELECT * FROM app_users'),
        ('clinic_secretary', 'SELECT national_id FROM patients'),
        ('clinic_secretary', 'SELECT * FROM examinations'),
        ('clinic_secretary', 'SELECT * FROM v_patient_history'),
        ('clinic_secretary', 'DELETE FROM appointments'),
        ('clinic_secretary', 'UPDATE appointments SET doctor_id = 1'),
        ('clinic_secretary', 'SELECT * FROM audit_log'),
        ('clinic_secretary', 'SELECT * FROM authenticate(''admin'', ''x'')'),
        ('clinic_secretary', 'CALL create_user(''x.y'', ''Demo1234!'', ''admin'')'),
        ('clinic_secretary', 'UPDATE patients SET phone = ''05000000009'''),
        ('clinic_doctor',    'INSERT INTO departments (name, floor) VALUES (''X'', 1)'),
        ('clinic_doctor',    'SELECT * FROM app_users'),
        ('clinic_doctor',    'SELECT * FROM v_department_stats'),
        ('clinic_secretary', 'CALL refresh_statistics()'),
        ('clinic_doctor',    'CALL mark_no_show(1)'),
        ('clinic_doctor',    'SELECT * FROM mv_monthly_stats'),
        ('clinic_doctor',    'UPDATE patients SET phone = ''05000000009'''),
        ('clinic_doctor',    format('INSERT INTO examinations (appointment_id, complaint, diagnosis) VALUES (%s, ''x'', ''y'')', v_other_appt)),
        ('clinic_admin',     'SELECT password_hash FROM app_users'),
        ('clinic_admin',     'SELECT * FROM examinations'),
        ('clinic_admin',     'DELETE FROM audit_log')
    ) v (role_name, stmt) LOOP
        EXECUTE format('SET LOCAL ROLE %I', v_case.role_name);
        BEGIN
            EXECUTE v_case.stmt;
            ASSERT false, format('%s was allowed: %s', v_case.role_name, v_case.stmt);
        EXCEPTION WHEN insufficient_privilege THEN NULL;
        END;
    END LOOP;
    RESET ROLE;
    RAISE NOTICE 'PASS  roles, masking and row level security';
END $$;
ROLLBACK;
