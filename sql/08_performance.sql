SET search_path = clinic, public;
CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public;

-- PK, UNIQUE and EXCLUDE constraints already have indexes; these cover the remaining frequent lookups.
-- Equality column first, range column second.
CREATE INDEX IF NOT EXISTS ix_appointments_doctor_start  ON appointments (doctor_id, start_at);
CREATE INDEX IF NOT EXISTS ix_appointments_patient_start ON appointments (patient_id, start_at);
CREATE INDEX IF NOT EXISTS ix_appointments_start         ON appointments (start_at);
-- PostgreSQL does not index foreign keys by itself.
CREATE INDEX IF NOT EXISTS ix_prescriptions_examination  ON prescriptions (examination_id);
-- A B-tree cannot serve LIKE '%text%'; a trigram GIN index can.
CREATE INDEX IF NOT EXISTS ix_patients_search_name ON patients
    USING gin (normalize_name(first_name || ' ' || last_name) public.gin_trgm_ops);

CREATE MATERIALIZED VIEW IF NOT EXISTS mv_monthly_stats AS
SELECT date_trunc('month', a.start_at)::date AS month,
       dep.department_id, dep.name AS department,
       count(*) FILTER (WHERE a.status = 'completed') AS completed,
       count(*) FILTER (WHERE a.status = 'cancelled') AS cancelled,
       count(*) FILTER (WHERE a.status = 'no_show')   AS no_show,
       count(DISTINCT a.patient_id)                   AS patient_count
FROM appointments a
JOIN doctors d USING (doctor_id)
JOIN departments dep USING (department_id)
GROUP BY 1, dep.department_id;

-- REFRESH ... CONCURRENTLY needs a unique index; readers are not blocked meanwhile.
CREATE UNIQUE INDEX IF NOT EXISTS uq_mv_monthly_stats ON mv_monthly_stats (month, department_id);

CREATE OR REPLACE PROCEDURE refresh_statistics()
LANGUAGE plpgsql SECURITY DEFINER SET search_path = clinic, pg_temp AS $$
BEGIN
    REFRESH MATERIALIZED VIEW CONCURRENTLY mv_monthly_stats;
END $$;

REVOKE ALL ON PROCEDURE refresh_statistics FROM PUBLIC;
GRANT EXECUTE ON PROCEDURE refresh_statistics TO clinic_admin;
GRANT SELECT ON mv_monthly_stats TO clinic_admin;

ANALYZE;
