SET search_path = clinic, public;

-- Group roles hold the privileges. The web app connects as clinic_app, which can do nothing
-- but authenticate, and switches to the user's role with SET LOCAL ROLE.
DO $$
DECLARE r text;
BEGIN
    FOREACH r IN ARRAY ARRAY['clinic_admin', 'clinic_doctor', 'clinic_secretary'] LOOP
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = r) THEN EXECUTE format('CREATE ROLE %I NOLOGIN', r); END IF;
    END LOOP;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'clinic_app') THEN CREATE ROLE clinic_app LOGIN; END IF;
END $$;
GRANT clinic_admin, clinic_doctor, clinic_secretary TO clinic_app WITH INHERIT FALSE, SET TRUE;

\getenv app_password APP_DB_PASSWORD
\if :{?app_password}
ALTER ROLE clinic_app PASSWORD :'app_password';
\endif

-- SECURITY DEFINER: callers get the answer without access to the underlying tables.
CREATE OR REPLACE FUNCTION authenticate(p_username text, p_password text)
RETURNS TABLE (user_id integer, role text, display_name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = clinic, public, pg_temp AS $$
    SELECT u.user_id, u.role, coalesce(d.title || ' ' || d.first_name || ' ' || d.last_name, u.username)
    FROM app_users u
    LEFT JOIN doctors d ON d.user_id = u.user_id
    WHERE u.username = p_username AND u.is_active
      AND u.password_hash = crypt(p_password, u.password_hash)
$$;

-- Checked on every request, so a deactivated account also loses its open sessions.
CREATE OR REPLACE FUNCTION is_user_active(p_user_id integer)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = clinic, pg_temp AS $$
    SELECT EXISTS (SELECT FROM app_users WHERE user_id = p_user_id AND is_active)
$$;

CREATE OR REPLACE FUNCTION current_doctor_id()
RETURNS integer LANGUAGE sql STABLE SECURITY DEFINER SET search_path = clinic, pg_temp AS $$
    SELECT doctor_id FROM doctors WHERE user_id = current_app_user_id()
$$;

-- Reception finds a patient by the full ID they state, but only sees masked data.
CREATE OR REPLACE FUNCTION find_patient(p_national_id text)
RETURNS SETOF v_patients_masked
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = clinic, pg_temp AS $$
    SELECT m.* FROM v_patients_masked m JOIN patients p USING (patient_id) WHERE p.national_id = p_national_id
$$;

REVOKE ALL ON DATABASE clinic FROM PUBLIC;
REVOKE ALL ON ALL ROUTINES IN SCHEMA clinic FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA clinic FROM clinic_app, clinic_admin, clinic_doctor, clinic_secretary;

GRANT CONNECT ON DATABASE clinic TO clinic_app;
GRANT USAGE ON SCHEMA clinic TO clinic_app, clinic_admin, clinic_doctor, clinic_secretary;
GRANT EXECUTE ON FUNCTION authenticate, is_user_active TO clinic_app;
GRANT EXECUTE ON FUNCTION calculate_age, mask_national_id, mask_phone, normalize_name, current_app_user_id, current_doctor_id
    TO clinic_admin, clinic_doctor, clinic_secretary;
GRANT SELECT ON departments, doctors TO clinic_admin, clinic_doctor, clinic_secretary;

-- Secretary: patients only through masked data, no medical records.
GRANT SELECT ON v_patients_masked, v_daily_appointments, appointments TO clinic_secretary;
GRANT SELECT (patient_id), INSERT (national_id, first_name, last_name, birth_date, gender, blood_type, phone, email)
    ON patients TO clinic_secretary;
GRANT INSERT, UPDATE (status, cancel_reason) ON appointments TO clinic_secretary;
GRANT EXECUTE ON FUNCTION available_slots, find_patient TO clinic_secretary;
GRANT EXECUTE ON PROCEDURE create_appointment, cancel_appointment, mark_no_show TO clinic_secretary;

-- Doctor: unmasked data, limited to their own patients by the policies below.
GRANT SELECT ON patients, appointments, examinations, prescriptions, prescription_items, medicines,
    v_doctor_appointments, v_patient_history, v_prescription_details TO clinic_doctor;
GRANT UPDATE (status) ON appointments TO clinic_doctor;
GRANT INSERT ON examinations, prescriptions, prescription_items TO clinic_doctor;
GRANT USAGE ON SEQUENCE prescription_no_seq TO clinic_doctor;
GRANT EXECUTE ON PROCEDURE complete_examination, create_prescription TO clinic_doctor;

-- Admin: management and statistics, no medical records, no password hashes, read-only log.
GRANT INSERT, UPDATE, DELETE ON departments, doctors TO clinic_admin;
GRANT SELECT, INSERT, UPDATE, DELETE ON patients, medicines TO clinic_admin;
GRANT SELECT, INSERT, UPDATE (status, cancel_reason) ON appointments TO clinic_admin;
GRANT SELECT (user_id, username, role, is_active, created_at), INSERT, UPDATE ON app_users TO clinic_admin;
GRANT SELECT ON audit_log, v_patients_masked, v_daily_appointments, v_doctor_workload, v_department_stats TO clinic_admin;
GRANT EXECUTE ON FUNCTION available_slots, find_patient TO clinic_admin;
GRANT EXECUTE ON PROCEDURE create_appointment, cancel_appointment, mark_no_show,
    create_user, create_doctor, set_doctor_active, set_user_active TO clinic_admin;

ALTER TABLE patients           ENABLE ROW LEVEL SECURITY;
ALTER TABLE appointments       ENABLE ROW LEVEL SECURITY;
ALTER TABLE examinations       ENABLE ROW LEVEL SECURITY;
ALTER TABLE prescriptions      ENABLE ROW LEVEL SECURITY;
ALTER TABLE prescription_items ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS staff_all  ON patients;
DROP POLICY IF EXISTS staff_all  ON appointments;
DROP POLICY IF EXISTS doctor_own ON patients;
DROP POLICY IF EXISTS doctor_own ON appointments;
DROP POLICY IF EXISTS doctor_own ON examinations;
DROP POLICY IF EXISTS doctor_own ON prescriptions;
DROP POLICY IF EXISTS doctor_own ON prescription_items;

CREATE POLICY staff_all ON patients     TO clinic_admin, clinic_secretary USING (true);
CREATE POLICY staff_all ON appointments TO clinic_admin, clinic_secretary USING (true);

-- Policies chain: each subquery is itself filtered by the policy of the table it reads.
CREATE POLICY doctor_own ON appointments TO clinic_doctor
    USING (doctor_id = (SELECT current_doctor_id()));
CREATE POLICY doctor_own ON patients FOR SELECT TO clinic_doctor
    USING (EXISTS (SELECT FROM appointments a WHERE a.patient_id = patients.patient_id));
CREATE POLICY doctor_own ON examinations TO clinic_doctor
    USING (EXISTS (SELECT FROM appointments a WHERE a.appointment_id = examinations.appointment_id));
CREATE POLICY doctor_own ON prescriptions TO clinic_doctor
    USING (EXISTS (SELECT FROM examinations e WHERE e.examination_id = prescriptions.examination_id));
CREATE POLICY doctor_own ON prescription_items TO clinic_doctor
    USING (EXISTS (SELECT FROM prescriptions p WHERE p.prescription_id = prescription_items.prescription_id));
