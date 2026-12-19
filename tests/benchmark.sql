-- Runs the same queries without and with the indexes of 08_performance.sql.
-- Indexes are dropped inside a transaction that is rolled back; do not run while others use the database.
\set ON_ERROR_STOP on
\set QUIET on
SET search_path = clinic, public;

CREATE TEMP TABLE bench_queries AS
WITH p AS (SELECT patient_id FROM appointments WHERE status = 'completed' GROUP BY 1 ORDER BY count(*) DESC, 1 LIMIT 1),
     d AS (SELECT doctor_id FROM doctors ORDER BY 1 LIMIT 1),
     e AS (SELECT examination_id FROM prescriptions ORDER BY 1 DESC LIMIT 1),
     w AS (SELECT date_trunc('week', CURRENT_DATE)::date - 28 AS monday)
SELECT 1 AS id, 'Patient history' AS name, format('SELECT * FROM v_patient_history WHERE patient_id = %s ORDER BY examined_at DESC', patient_id) AS stmt FROM p
UNION ALL SELECT 2, 'Doctor week calendar', format('SELECT * FROM v_doctor_appointments WHERE doctor_id = %s AND start_at >= %L AND start_at < %L', doctor_id, monday, monday + 7) FROM d, w
UNION ALL SELECT 3, 'All appointments of a day', format('SELECT a.*, p.first_name, p.last_name FROM appointments a JOIN patients p USING (patient_id) WHERE a.start_at >= %L AND a.start_at < %L', monday, monday + 1) FROM w
UNION ALL SELECT 4, 'Prescription of an examination', format('SELECT * FROM v_prescription_details WHERE examination_id = %s', examination_id) FROM e
UNION ALL SELECT 5, 'Patient name search', 'SELECT * FROM v_patients_masked WHERE search_name LIKE ''%ayse sah%''';

CREATE FUNCTION pg_temp.measure(p_sql text, OUT median_ms numeric, OUT plan_scans text) LANGUAGE plpgsql AS $$
DECLARE v_plan json; v_times numeric[] := '{}';
BEGIN
    FOR i IN 1..11 LOOP
        EXECUTE 'EXPLAIN (ANALYZE, TIMING OFF, FORMAT JSON) ' || p_sql INTO v_plan;
        v_times := v_times || (v_plan -> 0 ->> 'Execution Time')::numeric;
    END LOOP;
    SELECT round(percentile_cont(0.5) WITHIN GROUP (ORDER BY t)::numeric, 3) INTO median_ms FROM unnest(v_times) t;
    SELECT string_agg(DISTINCT coalesce(n ->> 'Index Name', 'Seq Scan ' || (n ->> 'Relation Name')), ', ') INTO plan_scans
    FROM jsonb_path_query(v_plan::jsonb, 'strict $.**') n
    WHERE jsonb_typeof(n) = 'object' AND (n ? 'Index Name' OR n ->> 'Node Type' = 'Seq Scan');
END $$;

BEGIN;
DROP INDEX ix_appointments_doctor_start, ix_appointments_patient_start, ix_appointments_start, ix_prescriptions_examination, ix_patients_search_name;
\echo '--- WITHOUT INDEXES'
SELECT id, name, m.* FROM bench_queries, pg_temp.measure(stmt) m ORDER BY id;
ROLLBACK;
\echo '--- WITH INDEXES'
SELECT id, name, m.* FROM bench_queries, pg_temp.measure(stmt) m ORDER BY id;

\echo '--- MONTHLY STATISTICS: live query, then materialized view'
SELECT pg_get_viewdef('mv_monthly_stats'::regclass) AS q \gset
SELECT * FROM pg_temp.measure(rtrim(:'q', ';'));
SELECT * FROM pg_temp.measure('SELECT * FROM mv_monthly_stats');

\echo '--- INDEX SIZES'
SELECT indexrelname, pg_size_pretty(pg_relation_size(indexrelid)) AS size FROM pg_stat_user_indexes WHERE indexrelname LIKE 'ix\_%' ORDER BY 1;
