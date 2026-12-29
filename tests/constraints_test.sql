-- Each bad statement must be rejected by the named constraint. Everything is rolled back.
\set ON_ERROR_STOP on
\set QUIET on
BEGIN;

CREATE FUNCTION pg_temp.expect(p_constraint text, p_sql text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE v_name text; v_column text;
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN integrity_constraint_violation OR not_null_violation OR foreign_key_violation
                OR restrict_violation OR unique_violation OR check_violation OR exclusion_violation THEN
        GET STACKED DIAGNOSTICS v_name = CONSTRAINT_NAME, v_column = COLUMN_NAME;
        v_name := coalesce(nullif(v_name, ''), 'not_null:' || v_column);
        IF v_name = p_constraint THEN RETURN 'PASS  ' || p_constraint; END IF;
        RAISE EXCEPTION 'expected %, got %', p_constraint, v_name;
    END;
    RAISE EXCEPTION 'not rejected: %', p_constraint;
END $$;

INSERT INTO departments (name, floor) VALUES ('Test Dept', 1);
INSERT INTO doctors (department_id, license_no, title, first_name, last_name)
SELECT department_id, 'T-' || n, 'Dr.', 'Test', 'Doctor' || n
FROM departments, generate_series(1, 2) n WHERE name = 'Test Dept';
INSERT INTO patients (national_id, first_name, last_name, birth_date, gender, phone) VALUES
    ('99999999901', 'Test', 'One', '1990-01-01', 'F', '05000000001'),
    ('99999999902', 'Test', 'Two', '1990-01-01', 'M', '05000000002');

SELECT doctor_id AS d1 FROM doctors WHERE license_no = 'T-1' \gset
SELECT doctor_id AS d2 FROM doctors WHERE license_no = 'T-2' \gset
SELECT patient_id AS p1 FROM patients WHERE national_id = '99999999901' \gset
SELECT patient_id AS p2 FROM patients WHERE national_id = '99999999902' \gset

INSERT INTO appointments (patient_id, doctor_id, start_at, end_at)
VALUES (:p1, :d1, '2030-01-07 10:00', '2030-01-07 10:30');

\pset format unaligned
\pset tuples_only on
SELECT pg_temp.expect('uq_patients_national_id',
  $$INSERT INTO patients (national_id, first_name, last_name, birth_date, gender, phone) VALUES ('99999999901','A','B','1990-01-01','F','05000000003')$$);
SELECT pg_temp.expect('ck_patients_national_id',
  $$INSERT INTO patients (national_id, first_name, last_name, birth_date, gender, phone) VALUES ('0123','A','B','1990-01-01','F','05000000003')$$);
SELECT pg_temp.expect('not_null:last_name',
  $$INSERT INTO patients (national_id, first_name, birth_date, gender, phone) VALUES ('99999999903','A','1990-01-01','F','05000000003')$$);
SELECT pg_temp.expect('fk_appointments_doctor',
  format($$INSERT INTO appointments (patient_id, doctor_id, start_at, end_at) VALUES (%s,-1,'2030-01-08 10:00','2030-01-08 10:30')$$, :p1));
SELECT pg_temp.expect('fk_appointments_patient',
  format('DELETE FROM patients WHERE patient_id = %s', :p1));
SELECT pg_temp.expect('ck_appointments_duration',
  format($$INSERT INTO appointments (patient_id, doctor_id, start_at, end_at) VALUES (%s,%s,'2030-01-08 10:30','2030-01-08 10:00')$$, :p1, :d1));
SELECT pg_temp.expect('ck_appointments_cancel_reason', $$UPDATE appointments SET status = 'cancelled' WHERE start_at = '2030-01-07 10:00'$$);
SELECT pg_temp.expect('ex_appointments_doctor_overlap',
  format($$INSERT INTO appointments (patient_id, doctor_id, start_at, end_at) VALUES (%s,%s,'2030-01-07 10:15','2030-01-07 10:45')$$, :p2, :d1));
SELECT pg_temp.expect('ex_appointments_patient_overlap',
  format($$INSERT INTO appointments (patient_id, doctor_id, start_at, end_at) VALUES (%s,%s,'2030-01-07 10:15','2030-01-07 10:45')$$, :p1, :d2));
SELECT pg_temp.expect('tg_examinations_completed',
  $$INSERT INTO examinations (appointment_id, complaint, diagnosis) SELECT appointment_id, 'x', 'y' FROM appointments WHERE start_at = '2030-01-07 10:00'$$);
SELECT pg_temp.expect('tg_examinations_completed',
  $$UPDATE appointments SET status = 'no_show' WHERE appointment_id = (SELECT min(appointment_id) FROM examinations)$$);
SELECT pg_temp.expect('tg_prescriptions_items',
  $$INSERT INTO prescriptions (examination_id, prescription_no) SELECT min(examination_id), 'T-1' FROM examinations; SET CONSTRAINTS ALL IMMEDIATE$$);
SELECT pg_temp.expect('tg_prescriptions_items',
  $$DELETE FROM prescription_items WHERE prescription_id = (SELECT min(prescription_id) FROM prescriptions); SET CONSTRAINTS ALL IMMEDIATE$$);

-- Must succeed: back-to-back slot, then reuse of a cancelled slot.
INSERT INTO appointments (patient_id, doctor_id, start_at, end_at)
VALUES (:p2, :d1, '2030-01-07 10:30', '2030-01-07 11:00');
UPDATE appointments SET status = 'cancelled', cancel_reason = 'test' WHERE doctor_id = :d1 AND start_at = '2030-01-07 10:00';
INSERT INTO appointments (patient_id, doctor_id, start_at, end_at)
VALUES (:p2, :d1, '2030-01-07 10:00', '2030-01-07 10:30');
\echo 'PASS  valid bookings accepted'
ROLLBACK;
