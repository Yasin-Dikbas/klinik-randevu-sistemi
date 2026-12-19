-- Fictional demo data, dated relative to the day it is loaded.
-- National IDs fail the official checksum on purpose, so none can belong to a real person.
-- All demo accounts use the password: Demo1234!
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;
SET search_path = clinic, public;
SET timezone = 'Europe/Istanbul';
BEGIN;
SELECT setseed(0.42);

CREATE FUNCTION pg_temp.ascii(p text) RETURNS text LANGUAGE sql AS
$$ SELECT lower(translate(p, 'ÇĞİÖŞÜçğıöşü', 'CGIOSUcgiosu')) $$;

CREATE TEMP TABLE seed_names ON COMMIT DROP AS SELECT
    ARRAY['Ayşe','Fatma','Zeynep','Elif','Merve','Esra','Büşra','Hatice','Emine','Selin','Derya','Gamze','Ebru','Pınar','Sevgi','Nazlı','Ceren','Damla','İrem','Melis'] AS f,
    ARRAY['Mehmet','Ahmet','Mustafa','Ali','Hüseyin','Emre','Burak','Murat','Can','Onur','Serkan','Kerem','Tolga','Volkan','Cem','Barış','Ozan','Hakan','Umut','Yiğit'] AS m,
    ARRAY['Yılmaz','Kaya','Demir','Çelik','Şahin','Yıldız','Aydın','Öztürk','Arslan','Doğan','Kılıç','Aslan','Çetin','Kara','Koç','Kurt','Özdemir','Şimşek','Polat','Korkmaz','Erdoğan','Güneş','Aksoy','Bulut','Ünal','Taş','Tekin','Acar','Yavuz','Avcı','Uçar','Duman','Işık','Toprak','Sezer','Karaca','Bozkurt','Ateş','Güler','Turan'] AS l;

INSERT INTO departments (name, floor) VALUES
    ('Kardiyoloji', 2), ('Dahiliye', 1), ('Ortopedi', 0), ('Göz Hastalıkları', 3), ('Kulak Burun Boğaz', 3),
    ('Dermatoloji', 4), ('Nöroloji', 2), ('Çocuk Sağlığı', 1), ('Üroloji', 4), ('Fizik Tedavi', 0);

CREATE TEMP TABLE seed_doctors ON COMMIT DROP AS
SELECT n,
       CASE WHEN n % 2 = 0 THEN f[1 + (n / 2) % 20] ELSE m[1 + (n / 2) % 20] END AS first_name,
       l[n] AS last_name,
       (ARRAY['Uzm. Dr.', 'Uzm. Dr.', 'Doç. Dr.', 'Prof. Dr.'])[1 + (n - 1) / 10] AS title,
       (ARRAY['Kardiyoloji','Dahiliye','Ortopedi','Göz Hastalıkları','Kulak Burun Boğaz','Dermatoloji','Nöroloji','Çocuk Sağlığı','Üroloji','Fizik Tedavi'])[1 + (n - 1) % 10] AS department
FROM seed_names, generate_series(1, 40) n;

INSERT INTO app_users (username, password_hash, role)
SELECT username, crypt('Demo1234!', gen_salt('bf', 8)), role
FROM (VALUES ('admin', 'admin'), ('sekreter1', 'secretary'), ('sekreter2', 'secretary'), ('sekreter3', 'secretary')) v (username, role)
UNION ALL
SELECT pg_temp.ascii(first_name || '.' || last_name), crypt('Demo1234!', gen_salt('bf', 8)), 'doctor' FROM seed_doctors;

INSERT INTO doctors (user_id, department_id, license_no, title, first_name, last_name)
SELECT u.user_id, d.department_id, 'DR-' || lpad(s.n::text, 5, '0'), s.title, s.first_name, s.last_name
FROM seed_doctors s
JOIN app_users u ON u.username = pg_temp.ascii(s.first_name || '.' || s.last_name)
JOIN departments d ON d.name = s.department
ORDER BY s.n;

-- Patients 1-4000 are children, the rest adults.
INSERT INTO patients (national_id, first_name, last_name, birth_date, gender, blood_type, phone, email, created_at)
SELECT base || ((SELECT sum(x::int) FROM regexp_split_to_table(base, '') x) + 1) % 10,
       first_name, last_name,
       CURRENT_DATE - CASE WHEN n <= 4000 THEN 800 + (r3 * 5600)::int ELSE 7400 + (r3 * 23000)::int END,
       gender,
       CASE WHEN r4 < 0.9 THEN (ARRAY['A+','A+','A+','0+','0+','0+','B+','AB+','A-','0-','B-','AB-'])[1 + floor(r4 / 0.9 * 12)::int] END,
       '0500' || lpad(n::text, 7, '0'),
       CASE WHEN r5 < 0.7 THEN pg_temp.ascii(first_name || '.' || last_name) || n || '@example.com' END,
       now() - INTERVAL '760 days'
FROM (
    SELECT n, (1000000000 + n::bigint * 377771)::text AS base,
           CASE WHEN r1 < 0.5 THEN 'F' ELSE 'M' END AS gender,
           CASE WHEN r1 < 0.5 THEN f[1 + floor(r1 * 40)::int] ELSE m[1 + floor((r1 - 0.5) * 40)::int] END AS first_name,
           l[1 + floor(r2 * 40)::int] AS last_name, r3, r4, r5
    FROM seed_names, (SELECT n, random() r1, random() r2, random() r3, random() r4, random() r5
                      FROM generate_series(1, 20000) n) g
) p
ORDER BY n;

INSERT INTO medicines (barcode, name, form, strength)
SELECT '8690000' || lpad(row_number() OVER ()::text, 6, '0'), v.*
FROM (VALUES
    ('Metoprolol','tablet','50 mg'), ('Ramipril','tablet','5 mg'), ('Asetilsalisilik Asit','tablet','100 mg'), ('Atorvastatin','tablet','20 mg'),
    ('Metformin','tablet','1000 mg'), ('Pantoprazol','tablet','40 mg'), ('Levotiroksin','tablet','50 mcg'), ('Parasetamol','tablet','500 mg'),
    ('İbuprofen','tablet','400 mg'), ('Diklofenak','cream','%1'), ('Tizanidin','tablet','2 mg'), ('Kalsiyum + D3','tablet','600 mg'),
    ('Suni Gözyaşı','drops','%0,5'), ('Olopatadin','drops','%0,1'), ('Tobramisin','drops','%0,3'),
    ('Amoksisilin','capsule','500 mg'), ('Mometazon','spray','50 mcg'), ('Setirizin','tablet','10 mg'),
    ('Hidrokortizon','cream','%1'), ('Nemlendirici','cream','%10'), ('Benzoil Peroksit','cream','%5'),
    ('Sumatriptan','tablet','50 mg'), ('Betahistin','tablet','24 mg'), ('B12 Vitamini','ampoule','1 mg'),
    ('Parasetamol','syrup','120 mg/5 ml'), ('İbuprofen','syrup','100 mg/5 ml'), ('Amoksisilin','syrup','250 mg/5 ml'), ('D3 Vitamini','drops','400 IU'),
    ('Tamsulosin','capsule','0,4 mg'), ('Fosfomisin','syrup','3 g')
) v (name, form, strength);

CREATE TEMP TABLE seed_cases (department text, case_no int, complaint text, diagnosis text, meds text[]) ON COMMIT DROP;
INSERT INTO seed_cases VALUES
    ('Kardiyoloji',1,'Tansiyon yüksekliği, baş ağrısı','Esansiyel hipertansiyon','{Ramipril|tablet,Metoprolol|tablet,Asetilsalisilik Asit|tablet}'),
    ('Kardiyoloji',2,'Çarpıntı','Sinüs taşikardisi','{Metoprolol|tablet}'),
    ('Kardiyoloji',3,'Kontrol muayenesi','Hiperlipidemi','{Atorvastatin|tablet,Asetilsalisilik Asit|tablet}'),
    ('Dahiliye',1,'Çok su içme, halsizlik','Tip 2 diyabet','{Metformin|tablet,Atorvastatin|tablet}'),
    ('Dahiliye',2,'Mide yanması','Gastroözofageal reflü','{Pantoprazol|tablet}'),
    ('Dahiliye',3,'Yorgunluk, kilo alma','Hipotiroidi','{Levotiroksin|tablet}'),
    ('Ortopedi',1,'Diz ağrısı','Gonartroz','{Parasetamol|tablet,Diklofenak|cream,Kalsiyum + D3|tablet}'),
    ('Ortopedi',2,'Ayak bileğinde şişlik','Ayak bileği burkulması','{İbuprofen|tablet,Diklofenak|cream}'),
    ('Ortopedi',3,'Omuz ağrısı','Omuz sıkışma sendromu','{İbuprofen|tablet,Tizanidin|tablet}'),
    ('Göz Hastalıkları',1,'Gözde batma, kuruluk','Kuru göz sendromu','{Suni Gözyaşı|drops}'),
    ('Göz Hastalıkları',2,'Gözde kaşıntı','Alerjik konjonktivit','{Olopatadin|drops,Suni Gözyaşı|drops}'),
    ('Göz Hastalıkları',3,'Gözde çapaklanma','Bakteriyel konjonktivit','{Tobramisin|drops}'),
    ('Kulak Burun Boğaz',1,'Yüzde dolgunluk, burun tıkanıklığı','Akut sinüzit','{Amoksisilin|capsule,Mometazon|spray,Parasetamol|tablet}'),
    ('Kulak Burun Boğaz',2,'Hapşırma, burun akıntısı','Alerjik rinit','{Mometazon|spray,Setirizin|tablet}'),
    ('Kulak Burun Boğaz',3,'Boğaz ağrısı','Akut farenjit','{Parasetamol|tablet}'),
    ('Dermatoloji',1,'Ciltte kuruluk, kaşıntı','Atopik dermatit','{Nemlendirici|cream,Hidrokortizon|cream,Setirizin|tablet}'),
    ('Dermatoloji',2,'Yüzde sivilce','Akne vulgaris','{Benzoil Peroksit|cream,Nemlendirici|cream}'),
    ('Dermatoloji',3,'Kaşıntılı döküntü','Ürtiker','{Setirizin|tablet}'),
    ('Nöroloji',1,'Tek taraflı baş ağrısı','Migren','{Sumatriptan|tablet,Parasetamol|tablet}'),
    ('Nöroloji',2,'Baş dönmesi','Periferik vertigo','{Betahistin|tablet}'),
    ('Nöroloji',3,'El ve ayaklarda uyuşma','B12 vitamini eksikliği','{B12 Vitamini|ampoule}'),
    ('Çocuk Sağlığı',1,'Ateş, burun akıntısı','Üst solunum yolu enfeksiyonu','{Parasetamol|syrup,İbuprofen|syrup}'),
    ('Çocuk Sağlığı',2,'Kulak ağrısı','Akut otitis media','{Amoksisilin|syrup,Parasetamol|syrup}'),
    ('Çocuk Sağlığı',3,'Rutin kontrol','D vitamini eksikliği','{D3 Vitamini|drops}'),
    ('Üroloji',1,'Sık idrara çıkma, yanma','İdrar yolu enfeksiyonu','{Fosfomisin|syrup}'),
    ('Üroloji',2,'Yan ağrısı','Böbrek taşı','{İbuprofen|tablet,Tamsulosin|capsule}'),
    ('Üroloji',3,'İdrar yaparken ağrı','Sistit','{Fosfomisin|syrup,Parasetamol|tablet}'),
    ('Fizik Tedavi',1,'Bel ağrısı','Mekanik bel ağrısı','{Tizanidin|tablet,İbuprofen|tablet,Diklofenak|cream}'),
    ('Fizik Tedavi',2,'Boyun ağrısı','Servikal strain','{Tizanidin|tablet,Diklofenak|cream}'),
    ('Fizik Tedavi',3,'Yaygın kas ağrısı','Fibromiyalji','{Parasetamol|tablet,Tizanidin|tablet}');

-- 20-minute slots on weekdays, 09:00-12:00 and 13:00-17:00.
-- The modular formula gives every doctor a different patient within the same slot.
INSERT INTO appointments (patient_id, doctor_id, created_by, start_at, end_at, status, cancel_reason, created_at)
SELECT p.patient_id, s.doctor_id, s.created_by, s.start_at, s.start_at + INTERVAL '20 minutes', s.status,
       CASE WHEN s.status = 'cancelled'
            THEN (ARRAY['Hasta talebi', 'Doktor izinli', 'Hastaya ulaşılamadı'])[1 + floor(s.r3 * 3)::int] END,
       least(now(), s.start_at - s.r3 * INTERVAL '14 days' - INTERVAL '1 hour')
FROM (
    SELECT g.*, d.doctor_id,
           (SELECT min(user_id) FROM app_users WHERE role = 'secretary') + floor(g.r2 * 3)::int AS created_by,
           CASE WHEN d.department = 'Çocuk Sağlığı' THEN 1 + (g.slot_idx * 7919 + d.n * 499) % 4000
                ELSE 4001 + (g.slot_idx * 7919 + d.n * 499) % 16000 END AS patient_n,
           CASE WHEN g.r4 < 0.08 THEN 'cancelled'
                WHEN g.start_at + INTERVAL '20 minutes' > now() THEN 'scheduled'
                WHEN g.r4 < 0.15 THEN 'no_show'
                ELSE 'completed' END AS status
    FROM (
        SELECT n, slot_idx, start_at, random() r1, random() r2, random() r3, random() r4
        FROM generate_series(1, 40) n,
             (SELECT (day - (CURRENT_DATE - 730)) * 21 + slot AS slot_idx,
                     (day + TIME '09:00' + (slot + CASE WHEN slot >= 9 THEN 3 ELSE 0 END) * INTERVAL '20 minutes')::timestamptz AS start_at
              FROM (SELECT CURRENT_DATE + o AS day FROM generate_series(-730, 30) o) days, generate_series(0, 20) slot
              WHERE extract(isodow FROM day) < 6) t
    ) g
    JOIN (SELECT s.n, s.department, d.doctor_id FROM seed_doctors s
          JOIN doctors d ON d.license_no = 'DR-' || lpad(s.n::text, 5, '0')) d ON d.n = g.n
    WHERE g.r1 < CASE WHEN g.start_at > now() THEN 0.25 ELSE 0.46 END
) s
JOIN (SELECT patient_id, row_number() OVER (ORDER BY patient_id) AS n FROM patients) p ON p.n = s.patient_n
ORDER BY s.start_at, s.doctor_id;

INSERT INTO examinations (appointment_id, complaint, diagnosis, examined_at)
SELECT a.appointment_id, c.complaint, c.diagnosis, a.start_at + INTERVAL '10 minutes'
FROM (SELECT *, 1 + floor(random() * 3)::int AS case_no FROM appointments WHERE status = 'completed') a
JOIN doctors d USING (doctor_id)
JOIN departments dep USING (department_id)
JOIN seed_cases c ON c.department = dep.name AND c.case_no = a.case_no
ORDER BY a.appointment_id;

INSERT INTO prescriptions (examination_id, prescription_no, issued_at)
SELECT examination_id, 'RX-' || lpad(row_number() OVER (ORDER BY examination_id)::text, 8, '0'), examined_at + INTERVAL '5 minutes'
FROM (SELECT *, random() r FROM examinations) e
WHERE r < 0.7
ORDER BY examination_id;

INSERT INTO prescription_items (prescription_id, medicine_id, dose, times_per_day, duration_days)
SELECT p.prescription_id, m.medicine_id,
       CASE m.form WHEN 'tablet' THEN '1 tablet' WHEN 'capsule' THEN '1 kapsül' WHEN 'syrup' THEN '1 ölçek'
                   WHEN 'ampoule' THEN '1 ampul' WHEN 'cream' THEN 'İnce tabaka' WHEN 'drops' THEN '1 damla' ELSE '1 puf' END,
       CASE WHEN m.form IN ('tablet', 'ampoule') THEN 1 ELSE 2 END,
       CASE WHEN m.form = 'tablet' THEN 30 ELSE 7 END
FROM prescriptions p
JOIN examinations e USING (examination_id)
JOIN appointments a USING (appointment_id)
JOIN doctors d USING (doctor_id)
JOIN departments dep USING (department_id)
JOIN seed_cases c ON c.department = dep.name AND c.diagnosis = e.diagnosis
CROSS JOIN LATERAL unnest(c.meds) AS med
JOIN medicines m ON m.name || '|' || m.form = med
ORDER BY p.prescription_id, m.medicine_id;

COMMIT;
ANALYZE;
