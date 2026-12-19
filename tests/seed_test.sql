\set ON_ERROR_STOP on
\pset format unaligned
\pset tuples_only on
SELECT format('%-20s %s', t, n) FROM (
    SELECT 'app_users' t, count(*) n FROM app_users UNION ALL SELECT 'departments', count(*) FROM departments
    UNION ALL SELECT 'doctors', count(*) FROM doctors UNION ALL SELECT 'patients', count(*) FROM patients
    UNION ALL SELECT 'appointments', count(*) FROM appointments UNION ALL SELECT 'examinations', count(*) FROM examinations
    UNION ALL SELECT 'medicines', count(*) FROM medicines UNION ALL SELECT 'prescriptions', count(*) FROM prescriptions
    UNION ALL SELECT 'prescription_items', count(*) FROM prescription_items) c;
SELECT status, count(*) FROM appointments GROUP BY 1 ORDER BY 2 DESC;

DO $$
BEGIN
    ASSERT (SELECT count(*) = 40 FROM doctors WHERE user_id IS NOT NULL), 'doctors without login';
    ASSERT (SELECT count(*) > 100000 FROM appointments), 'too few appointments';
    ASSERT NOT EXISTS (SELECT FROM examinations JOIN appointments USING (appointment_id) WHERE status <> 'completed'), 'exam on uncompleted appointment';
    ASSERT NOT EXISTS (SELECT FROM appointments LEFT JOIN examinations e USING (appointment_id) WHERE status = 'completed' AND e.examination_id IS NULL), 'completed without exam';
    ASSERT NOT EXISTS (SELECT FROM appointments a JOIN app_users u ON u.user_id = a.created_by WHERE u.role <> 'secretary'), 'wrong creator role';
    ASSERT NOT EXISTS (SELECT FROM prescriptions LEFT JOIN prescription_items i USING (prescription_id) WHERE i.medicine_id IS NULL), 'empty prescription';
    ASSERT NOT EXISTS (SELECT FROM appointments a JOIN doctors USING (doctor_id) JOIN departments d USING (department_id) JOIN patients p USING (patient_id)
                       WHERE (d.name = 'Çocuk Sağlığı') <> (age(a.start_at::date, p.birth_date) < INTERVAL '18 years')), 'age does not fit department';
    ASSERT NOT EXISTS (SELECT FROM appointments WHERE extract(isodow FROM start_at) > 5 OR extract(hour FROM start_at) NOT BETWEEN 9 AND 16), 'outside working hours';
    ASSERT NOT EXISTS (SELECT FROM patients WHERE (SELECT sum(x::int) FROM regexp_split_to_table(left(national_id, 10), '') x) % 10 = right(national_id, 1)::int), 'valid national id';
    ASSERT (SELECT password_hash = public.crypt('Demo1234!', password_hash) FROM app_users WHERE username = 'admin'), 'admin password';
    RAISE NOTICE 'PASS  seed data is consistent';
END $$;
