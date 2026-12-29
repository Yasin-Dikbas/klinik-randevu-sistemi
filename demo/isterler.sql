-- Hocanın isterlerini sırayla gösterir. Her adımda Enter beklenir; hiçbir değişiklik kalıcı değildir.
-- docker exec -it clinic-db psql -U postgres -d clinic -f /demo/isterler.sql
\set QUIET on
\pset pager off
\pset null '-'
\timing off
SET search_path = clinic, public;
SET lc_messages = 'C';
\set VERBOSITY terse

\echo
\echo '=== 1. EN AZ 6 VARLIK: 10 tablo ==='
SELECT 'departments' AS tablo, count(*) AS kayit FROM departments
UNION ALL SELECT 'app_users', count(*) FROM app_users
UNION ALL SELECT 'doctors', count(*) FROM doctors
UNION ALL SELECT 'patients', count(*) FROM patients
UNION ALL SELECT 'appointments', count(*) FROM appointments
UNION ALL SELECT 'examinations', count(*) FROM examinations
UNION ALL SELECT 'prescriptions', count(*) FROM prescriptions
UNION ALL SELECT 'prescription_items', count(*) FROM prescription_items
UNION ALL SELECT 'medicines', count(*) FROM medicines
UNION ALL SELECT 'audit_log', count(*) FROM audit_log;
\prompt 'Devam: Enter ' x

\echo
\echo '=== 2. NORMALIZASYON: tek recete, 8 tablodan JOIN ile birlesiyor (docs/normalization.md) ==='
\set ECHO queries
SELECT pr.prescription_no, p.first_name || ' ' || p.last_name AS hasta, dep.name AS bolum,
       d.last_name AS doktor, e.diagnosis AS tani, m.name AS ilac, i.dose AS doz
FROM prescriptions pr
JOIN examinations e USING (examination_id)
JOIN appointments a USING (appointment_id)
JOIN patients p USING (patient_id)
JOIN doctors d USING (doctor_id)
JOIN departments dep USING (department_id)
JOIN prescription_items i USING (prescription_id)
JOIN medicines m USING (medicine_id)
WHERE pr.prescription_id = 1;
\set ECHO none
\prompt 'Devam: Enter ' x

\echo
\echo '=== 3. ANAHTARLAR VE BUTUNLUK STRATEJISI: yabanci anahtarlar ve silme kurallari ==='
SELECT conrelid::regclass AS tablo, confrelid::regclass AS bagli_tablo,
       CASE confdeltype WHEN 'r' THEN 'RESTRICT' WHEN 'c' THEN 'CASCADE' WHEN 'n' THEN 'SET NULL' END AS silinince
FROM pg_constraint WHERE contype = 'f' AND connamespace = 'clinic'::regnamespace ORDER BY 3, 1;
\echo 'Randevusu olan doktoru silmeyi dene (hata beklenir):'
\set ECHO queries
DELETE FROM doctors WHERE doctor_id = 1;
\set ECHO none
\prompt 'Devam: Enter ' x

\echo
\echo '=== 4. EN AZ 3 TURDE 5 KISIT: 5 turde 49 kisit ==='
SELECT CASE contype WHEN 'p' THEN 'PRIMARY KEY' WHEN 'f' THEN 'FOREIGN KEY' WHEN 'u' THEN 'UNIQUE'
                    WHEN 'c' THEN 'CHECK' WHEN 'x' THEN 'EXCLUDE' END AS tur, count(*) AS adet
FROM pg_constraint WHERE connamespace = 'clinic'::regnamespace AND contype IN ('p', 'f', 'u', 'c', 'x') GROUP BY 1 ORDER BY 1;
\echo 'CHECK: gecersiz telefon (hata beklenir):'
\set ECHO queries
UPDATE patients SET phone = '123' WHERE patient_id = 1;
\set ECHO none
\echo 'UNIQUE: baska hastanin TC numarasi (hata beklenir):'
\set ECHO queries
UPDATE patients SET national_id = (SELECT national_id FROM patients WHERE patient_id = 2) WHERE patient_id = 1;
\set ECHO none
\echo 'EXCLUDE: doktorun dolu saatine ikinci randevu (hata beklenir):'
\set ECHO queries
INSERT INTO appointments (patient_id, doctor_id, start_at, end_at)
SELECT 1, doctor_id, start_at + INTERVAL '5 minutes', end_at + INTERVAL '5 minutes'
FROM appointments WHERE status = 'scheduled' ORDER BY start_at DESC LIMIT 1;
\set ECHO none
\prompt 'Devam: Enter ' x

\echo
\echo '=== 5. SORGU PERFORMANSI: ayni sorgu indeks yokken ve varken ==='
SELECT patient_id AS hasta FROM appointments GROUP BY 1 ORDER BY count(*) DESC, 1 LIMIT 1 \gset
\echo 'INDEKS YOK:'
BEGIN;
DROP INDEX ix_appointments_patient_start;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY ON) SELECT * FROM appointments WHERE patient_id = :hasta;
ROLLBACK;
\echo 'INDEKS VAR:'
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY ON) SELECT * FROM appointments WHERE patient_id = :hasta;
\prompt 'Devam: Enter ' x

\echo
\echo '=== 6. EN AZ 2 STORED PROCEDURE: 10 procedure ==='
SELECT proname AS procedure FROM pg_proc WHERE pronamespace = 'clinic'::regnamespace AND prokind = 'p' ORDER BY 1;
SELECT slot_start AS saat FROM generate_series(CURRENT_DATE + 14, CURRENT_DATE + 21, INTERVAL '1 day') g,
       available_slots(1, g::date) ORDER BY 1 LIMIT 1 \gset
\echo 'Randevu olustur, sonra ayni saati baska hastaya vermeyi dene (ikincisinde hata beklenir):'
\set ECHO queries
BEGIN;
CALL create_appointment(1, 1, :'saat', NULL);
CALL create_appointment(2, 1, :'saat', NULL);
ROLLBACK;
\set ECHO none
\prompt 'Devam: Enter ' x

\echo
\echo '=== 7. EN AZ 5 VIEW: 7 view ve 1 materialized view ==='
SELECT relname AS view, CASE relkind WHEN 'm' THEN 'materialized view' ELSE 'view' END AS tur
FROM pg_class WHERE relnamespace = 'clinic'::regnamespace AND relkind IN ('v', 'm') ORDER BY 2 DESC, 1;
\set ECHO queries
SELECT * FROM v_department_stats ORDER BY appointment_count DESC LIMIT 3;
SELECT doctor_name, department, completed_last_30_days, upcoming FROM v_doctor_workload LIMIT 3;
\set ECHO none
\prompt 'Devam: Enter ' x

\echo
\echo '=== 8. EN AZ 2 KULLANICI TANIMLI FONKSIYON: 10 fonksiyon ==='
SELECT proname AS fonksiyon, pg_get_function_result(oid) AS donus FROM pg_proc p
WHERE pronamespace = 'clinic'::regnamespace AND prokind = 'f' AND prorettype <> 'trigger'::regtype
  AND NOT EXISTS (SELECT FROM pg_depend d WHERE d.objid = p.oid AND d.deptype = 'e') ORDER BY 1;
\set ECHO queries
SELECT calculate_age('2004-05-20') AS yas, mask_national_id('12345678901') AS tc, mask_phone('05001234567') AS telefon;
SELECT * FROM available_slots(1, (:'saat')::timestamptz::date) LIMIT 3;
\set ECHO none
\prompt 'Devam: Enter ' x

\echo
\echo '=== 9. YETKILENDIRME VE MASKELEME ==='
SELECT user_id AS doktor_hesabi FROM doctors WHERE doctor_id = 1 \gset
\echo 'SEKRETER maskeli veriyi gorur, gercek TC numarasini goremez (hata beklenir):'
\set ECHO queries
BEGIN;
SET LOCAL ROLE clinic_secretary;
SELECT first_name, last_name, national_id, phone FROM v_patients_masked LIMIT 2;
SELECT national_id FROM patients LIMIT 2;
ROLLBACK;
\set ECHO none
\echo 'DOKTOR yalnizca kendi randevularini gorur (satir bazli guvenlik):'
SELECT count(*) AS tum_randevular FROM appointments;
BEGIN;
SELECT set_config('clinic.user_id', :'doktor_hesabi', true) AS ayar \gset
\set ECHO queries
SET LOCAL ROLE clinic_doctor;
SELECT count(*) AS doktorun_gordugu FROM appointments;
ROLLBACK;
\set ECHO none
\echo 'YONETICI tibbi kayitlari goremez (hata beklenir):'
\set ECHO queries
BEGIN;
SET LOCAL ROLE clinic_admin;
SELECT diagnosis FROM examinations LIMIT 1;
ROLLBACK;
\set ECHO none
\prompt 'Devam: Enter ' x

\echo
\echo '=== 10. ON YUZ: http://127.0.0.1:8000 (sifre: Demo1234!) ==='
\echo '  sekreter1       randevu ver, iptal et, maskeli hasta ara'
\echo '  mehmet.yilmaz   haftalik takvim, muayene, recete'
\echo '  admin           istatistikler, yonetim, islem kaydi'
\echo
