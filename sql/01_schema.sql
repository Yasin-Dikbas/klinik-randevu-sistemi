-- Lets EXCLUDE constraints combine "=" on integers with "&&" on ranges.
CREATE EXTENSION IF NOT EXISTS btree_gist;

CREATE SCHEMA clinic;
ALTER DATABASE clinic SET search_path = clinic, public;
ALTER DATABASE clinic SET timezone = 'Europe/Istanbul';
SET search_path = clinic, public;

CREATE TABLE app_users (
    user_id       integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    username      varchar(50)  NOT NULL,
    password_hash varchar(255) NOT NULL,
    role          varchar(20)  NOT NULL,
    is_active     boolean      NOT NULL DEFAULT true,
    created_at    timestamptz  NOT NULL DEFAULT now(),
    CONSTRAINT uq_app_users_username UNIQUE (username),
    CONSTRAINT ck_app_users_username CHECK (username ~ '^[a-z0-9._]{3,50}$'),
    CONSTRAINT ck_app_users_role     CHECK (role IN ('admin', 'doctor', 'secretary'))
);

CREATE TABLE departments (
    department_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name          varchar(100) NOT NULL,
    floor         smallint     NOT NULL,
    CONSTRAINT uq_departments_name  UNIQUE (name),
    CONSTRAINT ck_departments_floor CHECK (floor BETWEEN -2 AND 20)
);

CREATE TABLE doctors (
    doctor_id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id       integer,
    department_id integer     NOT NULL,
    license_no    varchar(20) NOT NULL,
    title         varchar(20) NOT NULL,
    first_name    varchar(50) NOT NULL,
    last_name     varchar(50) NOT NULL,
    is_active     boolean     NOT NULL DEFAULT true,
    CONSTRAINT uq_doctors_user       UNIQUE (user_id),
    CONSTRAINT uq_doctors_license_no UNIQUE (license_no),
    CONSTRAINT ck_doctors_title      CHECK (title IN ('Dr.', 'Uzm. Dr.', 'Doç. Dr.', 'Prof. Dr.')),
    CONSTRAINT fk_doctors_user       FOREIGN KEY (user_id)
        REFERENCES app_users (user_id) ON DELETE SET NULL,
    CONSTRAINT fk_doctors_department FOREIGN KEY (department_id)
        REFERENCES departments (department_id) ON DELETE RESTRICT
);

CREATE TABLE patients (
    patient_id  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    national_id char(11)    NOT NULL,
    first_name  varchar(50) NOT NULL,
    last_name   varchar(50) NOT NULL,
    birth_date  date        NOT NULL,
    gender      char(1)     NOT NULL,
    blood_type  varchar(3),
    phone       char(11)    NOT NULL,
    email       varchar(120),
    created_at  timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT uq_patients_national_id UNIQUE (national_id),
    CONSTRAINT ck_patients_national_id CHECK (national_id ~ '^[1-9][0-9]{10}$'),
    CONSTRAINT ck_patients_birth_date  CHECK (birth_date BETWEEN DATE '1900-01-01' AND CURRENT_DATE),
    CONSTRAINT ck_patients_gender      CHECK (gender IN ('F', 'M')),
    CONSTRAINT ck_patients_blood_type  CHECK (blood_type IN ('A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', '0+', '0-')),
    CONSTRAINT ck_patients_phone       CHECK (phone ~ '^05[0-9]{9}$'),
    CONSTRAINT ck_patients_email       CHECK (email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$')
);

CREATE TABLE appointments (
    appointment_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    patient_id     integer     NOT NULL,
    doctor_id      integer     NOT NULL,
    created_by     integer,
    start_at       timestamptz NOT NULL,
    end_at         timestamptz NOT NULL,
    status         varchar(20) NOT NULL DEFAULT 'scheduled',
    cancel_reason  varchar(200),
    created_at     timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT fk_appointments_patient FOREIGN KEY (patient_id)
        REFERENCES patients (patient_id) ON DELETE RESTRICT,
    CONSTRAINT fk_appointments_doctor FOREIGN KEY (doctor_id)
        REFERENCES doctors (doctor_id) ON DELETE RESTRICT,
    CONSTRAINT fk_appointments_created_by FOREIGN KEY (created_by)
        REFERENCES app_users (user_id) ON DELETE SET NULL,
    CONSTRAINT ck_appointments_status CHECK (status IN ('scheduled', 'completed', 'cancelled', 'no_show')),
    CONSTRAINT ck_appointments_duration
        CHECK (end_at - start_at BETWEEN INTERVAL '10 minutes' AND INTERVAL '2 hours'),
    CONSTRAINT ck_appointments_cancel_reason
        CHECK ((status = 'cancelled') = (cancel_reason IS NOT NULL)),
    -- Cancelled appointments free their slot.
    CONSTRAINT ex_appointments_doctor_overlap EXCLUDE USING gist
        (doctor_id WITH =, tstzrange(start_at, end_at) WITH &&) WHERE (status <> 'cancelled'),
    CONSTRAINT ex_appointments_patient_overlap EXCLUDE USING gist
        (patient_id WITH =, tstzrange(start_at, end_at) WITH &&) WHERE (status <> 'cancelled')
);

-- Patient and doctor are reached through the appointment (3NF).
CREATE TABLE examinations (
    examination_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    appointment_id integer      NOT NULL,
    complaint      text         NOT NULL,
    diagnosis      varchar(200) NOT NULL,
    notes          text,
    examined_at    timestamptz  NOT NULL DEFAULT now(),
    CONSTRAINT uq_examinations_appointment UNIQUE (appointment_id),
    CONSTRAINT fk_examinations_appointment FOREIGN KEY (appointment_id)
        REFERENCES appointments (appointment_id) ON DELETE RESTRICT
);

CREATE TABLE medicines (
    medicine_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    barcode     char(13)     NOT NULL,
    name        varchar(100) NOT NULL,
    form        varchar(20)  NOT NULL,
    strength    varchar(30)  NOT NULL,
    CONSTRAINT uq_medicines_barcode UNIQUE (barcode),
    CONSTRAINT uq_medicines_product UNIQUE (name, form, strength),
    CONSTRAINT ck_medicines_barcode CHECK (barcode ~ '^[0-9]{13}$'),
    CONSTRAINT ck_medicines_form    CHECK (form IN ('tablet', 'capsule', 'syrup', 'ampoule', 'cream', 'drops', 'spray'))
);

CREATE TABLE prescriptions (
    prescription_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    examination_id  integer     NOT NULL,
    prescription_no varchar(20) NOT NULL,
    issued_at       timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT uq_prescriptions_no UNIQUE (prescription_no),
    CONSTRAINT fk_prescriptions_examination FOREIGN KEY (examination_id)
        REFERENCES examinations (examination_id) ON DELETE RESTRICT
);

CREATE TABLE prescription_items (
    prescription_id integer     NOT NULL,
    medicine_id     integer     NOT NULL,
    dose            varchar(50) NOT NULL,
    times_per_day   smallint    NOT NULL,
    duration_days   smallint    NOT NULL,
    CONSTRAINT pk_prescription_items PRIMARY KEY (prescription_id, medicine_id),
    CONSTRAINT fk_prescription_items_prescription FOREIGN KEY (prescription_id)
        REFERENCES prescriptions (prescription_id) ON DELETE CASCADE,
    CONSTRAINT fk_prescription_items_medicine FOREIGN KEY (medicine_id)
        REFERENCES medicines (medicine_id) ON DELETE RESTRICT,
    CONSTRAINT ck_prescription_items_times    CHECK (times_per_day BETWEEN 1 AND 12),
    CONSTRAINT ck_prescription_items_duration CHECK (duration_days BETWEEN 1 AND 365)
);

-- record_id has no FK: it points to different tables and must outlive deleted rows.
CREATE TABLE audit_log (
    log_id     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id    integer,
    table_name varchar(63) NOT NULL,
    record_id  integer     NOT NULL,
    operation  varchar(6)  NOT NULL,
    old_data   jsonb,
    new_data   jsonb,
    changed_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT fk_audit_log_user FOREIGN KEY (user_id)
        REFERENCES app_users (user_id) ON DELETE SET NULL,
    CONSTRAINT ck_audit_log_operation CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE'))
);
