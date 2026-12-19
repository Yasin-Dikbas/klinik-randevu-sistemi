SET search_path = clinic, public;

CREATE OR REPLACE VIEW v_patients_masked AS
SELECT patient_id, first_name, last_name,
       mask_national_id(national_id) AS national_id,
       mask_phone(phone) AS phone,
       calculate_age(birth_date) AS age,
       gender,
       normalize_name(first_name || ' ' || last_name) AS search_name
FROM patients;

-- No medical data: safe for the reception desk.
CREATE OR REPLACE VIEW v_daily_appointments AS
SELECT a.appointment_id, a.start_at, a.end_at, a.status,
       a.patient_id, p.first_name || ' ' || p.last_name AS patient_name, mask_phone(p.phone) AS patient_phone,
       a.doctor_id, d.title || ' ' || d.first_name || ' ' || d.last_name AS doctor_name,
       dep.name AS department
FROM appointments a
JOIN patients p USING (patient_id)
JOIN doctors d USING (doctor_id)
JOIN departments dep USING (department_id)
WHERE a.start_at >= CURRENT_DATE AND a.start_at < CURRENT_DATE + 1;

-- security_invoker: row level security of the querying user applies.
CREATE OR REPLACE VIEW v_doctor_appointments WITH (security_invoker = true) AS
SELECT a.appointment_id, a.doctor_id, a.start_at, a.end_at, a.status,
       a.patient_id, p.first_name || ' ' || p.last_name AS patient_name, p.phone AS patient_phone,
       calculate_age(p.birth_date) AS patient_age, p.gender, p.blood_type
FROM appointments a
JOIN patients p USING (patient_id);

CREATE OR REPLACE VIEW v_patient_history WITH (security_invoker = true) AS
SELECT a.patient_id, p.first_name || ' ' || p.last_name AS patient_name,
       e.examination_id, e.examined_at,
       dep.name AS department,
       a.doctor_id, d.title || ' ' || d.first_name || ' ' || d.last_name AS doctor_name,
       e.complaint, e.diagnosis, e.notes
FROM examinations e
JOIN appointments a USING (appointment_id)
JOIN patients p USING (patient_id)
JOIN doctors d USING (doctor_id)
JOIN departments dep USING (department_id);

CREATE OR REPLACE VIEW v_prescription_details WITH (security_invoker = true) AS
SELECT pr.prescription_id, pr.prescription_no, pr.issued_at, pr.examination_id,
       a.patient_id, a.doctor_id, e.diagnosis,
       m.name AS medicine, m.form, m.strength,
       i.dose, i.times_per_day, i.duration_days
FROM prescriptions pr
JOIN examinations e USING (examination_id)
JOIN appointments a USING (appointment_id)
JOIN prescription_items i USING (prescription_id)
JOIN medicines m USING (medicine_id);

-- Last 30 days and upcoming bookings; LEFT JOIN keeps doctors with none.
CREATE OR REPLACE VIEW v_doctor_workload AS
SELECT d.doctor_id, d.title || ' ' || d.first_name || ' ' || d.last_name AS doctor_name,
       dep.name AS department,
       count(*) FILTER (WHERE a.status = 'completed') AS completed_last_30_days,
       count(*) FILTER (WHERE a.status = 'no_show')   AS no_show_last_30_days,
       count(*) FILTER (WHERE a.status = 'scheduled' AND a.start_at >= now()) AS upcoming
FROM doctors d
JOIN departments dep USING (department_id)
LEFT JOIN appointments a ON a.doctor_id = d.doctor_id AND a.start_at >= CURRENT_DATE - 30
GROUP BY d.doctor_id, dep.name;

CREATE OR REPLACE VIEW v_department_stats AS
SELECT dep.department_id, dep.name AS department,
       count(DISTINCT d.doctor_id)  AS doctor_count,
       count(a.appointment_id)      AS appointment_count,
       count(DISTINCT a.patient_id) AS patient_count,
       round(100.0 * count(*) FILTER (WHERE a.status = 'no_show')
             / nullif(count(*) FILTER (WHERE a.status IN ('completed', 'no_show')), 0), 1) AS no_show_percent
FROM departments dep
LEFT JOIN doctors d USING (department_id)
LEFT JOIN appointments a USING (doctor_id)
GROUP BY dep.department_id;
