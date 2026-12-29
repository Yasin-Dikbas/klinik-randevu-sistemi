SET search_path = clinic, public;

-- SECURITY DEFINER: application roles need no write access to audit_log.
-- The trigger argument is the primary key column of the audited table.
CREATE OR REPLACE FUNCTION write_audit_log() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = clinic, pg_temp AS $$
DECLARE
    v_old jsonb := CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END;
    v_new jsonb := CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END;
    v_record_id integer := (coalesce(v_new, v_old) ->> TG_ARGV[0])::integer;
BEGIN
    IF v_old = v_new THEN
        RETURN NULL;
    END IF;
    IF TG_TABLE_NAME = 'patients' THEN
        v_old := v_old || jsonb_build_object('national_id', mask_national_id(v_old ->> 'national_id'), 'phone', mask_phone(v_old ->> 'phone'));
        v_new := v_new || jsonb_build_object('national_id', mask_national_id(v_new ->> 'national_id'), 'phone', mask_phone(v_new ->> 'phone'));
    ELSIF TG_TABLE_NAME = 'examinations' THEN
        -- Admins read the log but must not see medical data.
        v_old := v_old - ARRAY['complaint', 'diagnosis', 'notes'];
        v_new := v_new - ARRAY['complaint', 'diagnosis', 'notes'];
    END IF;
    INSERT INTO audit_log (user_id, table_name, record_id, operation, old_data, new_data)
    VALUES (current_app_user_id(), TG_TABLE_NAME, v_record_id, TG_OP, v_old, v_new);
    RETURN NULL;
END $$;

CREATE OR REPLACE TRIGGER trg_patients_audit AFTER INSERT OR UPDATE OR DELETE ON patients
    FOR EACH ROW EXECUTE FUNCTION write_audit_log('patient_id');
CREATE OR REPLACE TRIGGER trg_appointments_audit AFTER INSERT OR UPDATE OR DELETE ON appointments
    FOR EACH ROW EXECUTE FUNCTION write_audit_log('appointment_id');
CREATE OR REPLACE TRIGGER trg_examinations_audit AFTER INSERT OR UPDATE OR DELETE ON examinations
    FOR EACH ROW EXECUTE FUNCTION write_audit_log('examination_id');
CREATE OR REPLACE TRIGGER trg_prescriptions_audit AFTER INSERT OR UPDATE OR DELETE ON prescriptions
    FOR EACH ROW EXECUTE FUNCTION write_audit_log('prescription_id');
CREATE OR REPLACE TRIGGER trg_doctors_audit AFTER INSERT OR UPDATE OR DELETE ON doctors
    FOR EACH ROW EXECUTE FUNCTION write_audit_log('doctor_id');

-- Rules that span two tables, which a CHECK constraint cannot express. They report a constraint name like one.
-- SECURITY DEFINER: the rule must hold even when the caller cannot read the other table.
CREATE OR REPLACE FUNCTION check_examination_appointment() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = clinic, pg_temp AS $$
BEGIN
    IF EXISTS (SELECT FROM examinations e JOIN appointments a USING (appointment_id)
               WHERE a.appointment_id = NEW.appointment_id AND a.status <> 'completed') THEN
        RAISE EXCEPTION 'Muayene yalnızca tamamlanmış bir randevuya bağlı olabilir.'
            USING ERRCODE = 'check_violation', CONSTRAINT = 'tg_examinations_completed';
    END IF;
    RETURN NULL;
END $$;

CREATE OR REPLACE TRIGGER trg_examinations_completed AFTER INSERT OR UPDATE OF appointment_id ON examinations
    FOR EACH ROW EXECUTE FUNCTION check_examination_appointment();
CREATE OR REPLACE TRIGGER trg_appointments_completed AFTER UPDATE OF status ON appointments
    FOR EACH ROW EXECUTE FUNCTION check_examination_appointment();

CREATE OR REPLACE FUNCTION check_prescription_items() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = clinic, pg_temp AS $$
DECLARE v_id integer := CASE TG_OP WHEN 'INSERT' THEN NEW.prescription_id ELSE OLD.prescription_id END;
BEGIN
    IF EXISTS (SELECT FROM prescriptions WHERE prescription_id = v_id)
       AND NOT EXISTS (SELECT FROM prescription_items WHERE prescription_id = v_id) THEN
        RAISE EXCEPTION 'Reçetede en az bir ilaç olmalıdır.'
            USING ERRCODE = 'check_violation', CONSTRAINT = 'tg_prescriptions_items';
    END IF;
    RETURN NULL;
END $$;

-- Deferred to COMMIT: the prescription row has to exist before its items can be added.
DROP TRIGGER IF EXISTS trg_prescriptions_items ON prescriptions;
CREATE CONSTRAINT TRIGGER trg_prescriptions_items AFTER INSERT ON prescriptions
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION check_prescription_items();
DROP TRIGGER IF EXISTS trg_prescription_items_last ON prescription_items;
CREATE CONSTRAINT TRIGGER trg_prescription_items_last AFTER DELETE ON prescription_items
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION check_prescription_items();
