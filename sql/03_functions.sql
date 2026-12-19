SET search_path = clinic, public;

CREATE OR REPLACE FUNCTION calculate_age(p_birth_date date, p_on_date date DEFAULT CURRENT_DATE)
RETURNS integer LANGUAGE sql IMMUTABLE AS $$
    SELECT extract(year FROM age(p_on_date::timestamp, p_birth_date::timestamp))::integer
$$;

-- 12345678901 -> 123******01
CREATE OR REPLACE FUNCTION mask_national_id(p_national_id text)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT left(p_national_id, 3) || '******' || right(p_national_id, 2)
$$;

-- 05001234567 -> 0500*****67
CREATE OR REPLACE FUNCTION mask_phone(p_phone text)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT left(p_phone, 4) || '*****' || right(p_phone, 2)
$$;

-- Lets a search for "sahin" find "Şahin".
CREATE OR REPLACE FUNCTION normalize_name(p_name text)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT lower(translate(p_name, 'ÇĞİÖŞÜçğıöşü', 'CGIOSUcgiosu'))
$$;

-- The application sets clinic.user_id after login; NULL means a direct database session.
CREATE OR REPLACE FUNCTION current_app_user_id()
RETURNS integer LANGUAGE sql STABLE AS $$
    SELECT nullif(current_setting('clinic.user_id', true), '')::integer
$$;

-- Free 20-minute slots of a doctor: weekdays, 09:00-12:00 and 13:00-17:00, future only.
CREATE OR REPLACE FUNCTION available_slots(p_doctor_id integer, p_day date)
RETURNS TABLE (slot_start timestamptz, slot_end timestamptz) LANGUAGE sql STABLE AS $$
    SELECT s.slot_start, s.slot_start + INTERVAL '20 minutes'
    FROM (
        SELECT (p_day + TIME '09:00' + n * INTERVAL '20 minutes')::timestamptz AS slot_start
        FROM generate_series(0, 23) n
        WHERE n NOT BETWEEN 9 AND 11
    ) s
    WHERE extract(isodow FROM p_day) < 6
      AND s.slot_start > now()
      AND EXISTS (SELECT FROM doctors d WHERE d.doctor_id = p_doctor_id AND d.is_active)
      AND NOT EXISTS (
          SELECT FROM appointments a
          WHERE a.doctor_id = p_doctor_id
            AND a.status <> 'cancelled'
            AND tstzrange(a.start_at, a.end_at) && tstzrange(s.slot_start, s.slot_start + INTERVAL '20 minutes')
      )
    ORDER BY s.slot_start
$$;
