import os
from contextlib import asynccontextmanager
from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Annotated, Literal
from urllib.parse import urlencode

import psycopg
from fastapi import Depends, FastAPI, Form, HTTPException, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import RedirectResponse
from fastapi.staticfiles import StaticFiles
from fastapi.templating import Jinja2Templates
from psycopg.types.json import Jsonb
from starlette.exceptions import HTTPException as StarletteHTTPException
from starlette.middleware.sessions import SessionMiddleware

from .db import LoginRequired, authenticate, connect, pool

BASE = Path(__file__).parent
DAYS = ["Pazartesi", "Salı", "Çarşamba", "Perşembe", "Cuma", "Cumartesi", "Pazar"]
MONTHS = ["Ocak", "Şubat", "Mart", "Nisan", "Mayıs", "Haziran", "Temmuz", "Ağustos", "Eylül", "Ekim", "Kasım", "Aralık"]
STATUS = {"scheduled": "Planlandı", "completed": "Tamamlandı", "cancelled": "İptal", "no_show": "Gelmedi"}
FORMS = {"tablet": "tablet", "capsule": "kapsül", "syrup": "şurup", "ampoule": "ampul", "cream": "krem", "drops": "damla", "spray": "sprey"}
TABLES = {"patients": "Hasta", "appointments": "Randevu", "examinations": "Muayene", "prescriptions": "Reçete", "doctors": "Doktor"}
TITLES = ["Dr.", "Uzm. Dr.", "Doç. Dr.", "Prof. Dr."]
ROLE_NAMES = {"admin": "Yönetici", "doctor": "Doktor", "secretary": "Sekreter"}
OPERATIONS = {"INSERT": "Ekleme", "UPDATE": "Güncelleme", "DELETE": "Silme"}
HOME = {"admin": "/dashboard", "doctor": "/calendar", "secretary": "/appointments"}
SLOTS = [f"{m // 60:02d}:{m % 60:02d}" for m in range(9 * 60, 17 * 60, 20) if not 12 * 60 <= m < 13 * 60]
CONSTRAINT_MESSAGES = {
    "uq_patients_national_id": "Bu TC kimlik numarasıyla kayıtlı bir hasta zaten var.",
    "ck_patients_national_id": "TC kimlik numarası 11 haneli olmalı ve 0 ile başlamamalıdır.",
    "ck_patients_phone": "Telefon 05 ile başlamalı ve 11 haneli olmalıdır.",
    "ck_patients_birth_date": "Doğum tarihi geçerli değil.",
    "ck_patients_email": "E-posta adresi geçerli değil.",
    "pk_prescription_items": "Aynı ilaç reçeteye iki kez eklenemez.",
    "fk_appointments_patient": "Randevusu olan hasta silinemez.",
    "uq_departments_name": "Bu adda bir bölüm zaten var.",
    "ck_departments_floor": "Kat -2 ile 20 arasında olmalıdır.",
    "fk_doctors_department": "Doktoru olan bölüm silinemez.",
    "uq_doctors_license_no": "Bu diploma numarasıyla kayıtlı bir doktor zaten var.",
    "uq_app_users_username": "Bu kullanıcı adı alınmış.",
    "ck_app_users_username": "Kullanıcı adı 3-50 karakter olmalı; küçük harf, rakam, nokta ve alt çizgi içerebilir.",
    "uq_medicines_barcode": "Bu barkodla kayıtlı bir ilaç zaten var.",
    "uq_medicines_product": "Bu ilaç aynı form ve dozla zaten kayıtlı.",
    "ck_medicines_barcode": "Barkod 13 haneli olmalıdır.",
    "fk_prescription_items_medicine": "Reçetelerde kullanılan ilaç silinemez.",
}


@asynccontextmanager
async def lifespan(_):
    pool.open()
    yield
    pool.close()


app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
app.add_middleware(SessionMiddleware, secret_key=os.environ["SESSION_SECRET"], max_age=8 * 3600, same_site="lax")
app.mount("/static", StaticFiles(directory=BASE / "static"), name="static")
templates = Jinja2Templates(directory=BASE / "templates")
templates.env.filters.update(
    day=lambda d: f"{d.day} {MONTHS[d.month - 1]} {d.year}",
    weekday=lambda d: DAYS[d.weekday()],
    month=lambda d: f"{MONTHS[d.month - 1]} {d.year}",
    time=lambda d: d.strftime("%H:%M"),
    num=lambda n: f"{n or 0:,}".replace(",", "."),
    dec=lambda n: "–" if n is None else str(n).replace(".", ","),
)
templates.env.globals.update(STATUS=STATUS, FORMS=FORMS, TABLES=TABLES, OPERATIONS=OPERATIONS, SLOTS=SLOTS, TITLES=TITLES, ROLE_NAMES=ROLE_NAMES)


def require(*roles):
    def dependency(request: Request):
        user = request.session.get("user")
        if not user:
            raise LoginRequired
        if user["role"] not in roles:
            raise HTTPException(403)
        return user

    return Depends(dependency)


def render(request, name, status_code=200, **context):
    context.update(user=request.session.get("user"), flash=request.session.pop("flash", None))
    return templates.TemplateResponse(request, name, context, status_code=status_code)


def redirect(request, url, message, kind="ok"):
    request.session["flash"] = {"kind": kind, "text": message}
    return RedirectResponse(url, 303)


def error_text(error):
    if isinstance(error, psycopg.errors.RaiseException):
        return error.diag.message_primary
    return CONSTRAINT_MESSAGES.get(error.diag.constraint_name, "Kayıt yapılamadı. Bilgileri kontrol edin.")


@app.exception_handler(LoginRequired)
def login_required(request, _):
    request.session.clear()
    return RedirectResponse("/login", 303)


@app.exception_handler(StarletteHTTPException)
def http_error(request, error):
    text = {403: "Bu sayfayı görme yetkiniz yok.", 404: "Aradığınız kayıt bulunamadı."}.get(error.status_code, "İstek işlenemedi.")
    return render(request, "error.html", error.status_code, code=error.status_code, text=text)


@app.exception_handler(RequestValidationError)
def validation_error(request, _):
    return render(request, "error.html", 400, code=400, text="Gönderilen bilgiler geçerli değil.")


@app.exception_handler(psycopg.errors.InsufficientPrivilege)
def privilege_error(request, _):
    return render(request, "error.html", 403, code=403, text="Veritabanı bu işlem için yetki vermedi.")


# --- Session ---------------------------------------------------------------

@app.get("/")
def home(user=require("admin", "doctor", "secretary")):
    return RedirectResponse(HOME[user["role"]], 303)


@app.get("/login")
def login_page(request: Request):
    if request.session.get("user"):
        return RedirectResponse("/", 303)
    return render(request, "login.html")


@app.post("/login")
def login(request: Request, username: Annotated[str, Form()], password: Annotated[str, Form()]):
    user = authenticate(username.strip(), password)
    if not user:
        return render(request, "login.html", 401, error="Kullanıcı adı veya şifre hatalı.", username=username)
    request.session.clear()
    request.session["user"] = user
    return RedirectResponse(HOME[user["role"]], 303)


@app.post("/logout")
def logout(request: Request):
    request.session.clear()
    return RedirectResponse("/login", 303)


# --- Appointments (secretary, admin) ---------------------------------------

def next_weekday(day, step=1):
    while day.weekday() > 4:
        day += timedelta(days=step)
    return day


@app.get("/appointments")
def appointments(request: Request, day: date | None = None, department: int | None = None, user=require("secretary", "admin")):
    day = day or next_weekday(date.today())
    with connect(user) as conn:
        departments = conn.execute("SELECT * FROM departments ORDER BY name").fetchall()
        department = department or departments[0]["department_id"]
        doctors = conn.execute(
            "SELECT * FROM doctors WHERE department_id = %s AND is_active ORDER BY last_name", (department,)).fetchall()
        booked = conn.execute(
            """SELECT a.appointment_id, a.doctor_id, a.start_at, a.status, a.start_at <= now() AS started,
                      p.first_name || ' ' || p.last_name AS patient_name, p.national_id, p.phone
               FROM appointments a JOIN v_patients_masked p USING (patient_id) JOIN doctors d USING (doctor_id)
               WHERE d.department_id = %s AND a.start_at >= %s::date AND a.start_at < %s::date + 1
                 AND a.status <> 'cancelled'""", (department, day, day)).fetchall()
        free = conn.execute(
            """SELECT d.doctor_id, s.slot_start FROM doctors d, available_slots(d.doctor_id, %s) s
               WHERE d.department_id = %s""", (day, department)).fetchall()
    return render(
        request, "appointments.html", day=day, department=department, departments=departments, doctors=doctors,
        booked={(a["doctor_id"], a["start_at"].strftime("%H:%M")): a for a in booked},
        free={(s["doctor_id"], s["slot_start"].strftime("%H:%M")) for s in free},
        free_count=len(free), booked_count=len(booked),
        previous=next_weekday(day - timedelta(days=1), -1), following=next_weekday(day + timedelta(days=1)))


def slot_page(request, user, doctor_id, start, patients=None, q="", status_code=200, error=None):
    with connect(user) as conn:
        doctor = conn.execute(
            """SELECT d.*, dep.name AS department FROM doctors d JOIN departments dep USING (department_id)
               WHERE doctor_id = %s""", (doctor_id,)).fetchone()
    if not doctor:
        raise HTTPException(404)
    return render(request, "appointment_new.html", status_code, doctor=doctor, start=start, patients=patients, q=q, error=error)


@app.get("/appointments/new")
def new_appointment(request: Request, doctor_id: int, start: datetime, patient_id: int | None = None,
                    user=require("secretary", "admin")):
    patients = None
    if patient_id:
        with connect(user) as conn:
            patients = conn.execute("SELECT * FROM v_patients_masked WHERE patient_id = %s", (patient_id,)).fetchall()
    return slot_page(request, user, doctor_id, start, patients)


# Searches use POST so that national IDs never end up in URLs, history or server logs.
@app.post("/appointments/new")
def new_appointment_search(request: Request, doctor_id: Annotated[int, Form()], start: Annotated[datetime, Form()],
                           q: Annotated[str, Form()] = "", user=require("secretary", "admin")):
    return slot_page(request, user, doctor_id, start, search_patients(user, q, masked=True), q)


@app.post("/appointments")
def create_appointment(request: Request, patient_id: Annotated[int, Form()], doctor_id: Annotated[int, Form()],
                       start: Annotated[datetime, Form()], user=require("secretary", "admin")):
    try:
        with connect(user) as conn:
            conn.execute("CALL create_appointment(%s, %s, %s::timestamptz, NULL)", (patient_id, doctor_id, start))
            department = conn.execute("SELECT department_id FROM doctors WHERE doctor_id = %s", (doctor_id,)).fetchone()
    except (psycopg.errors.RaiseException, psycopg.IntegrityError) as error:
        return slot_page(request, user, doctor_id, start, status_code=409, error=error_text(error))
    query = urlencode({"day": start.date(), "department": department["department_id"]})
    return redirect(request, f"/appointments?{query}", "Randevu oluşturuldu.")


@app.post("/appointments/{appointment_id}/cancel")
def cancel_appointment(request: Request, appointment_id: int, day: Annotated[date, Form()], department: Annotated[int, Form()],
                       reason: Annotated[str, Form()] = "", user=require("secretary", "admin")):
    url = "/appointments?" + urlencode({"day": day, "department": department})
    try:
        with connect(user) as conn:
            conn.execute("CALL cancel_appointment(%s, %s)", (appointment_id, reason[:200]))
    except psycopg.errors.RaiseException as error:
        return redirect(request, url, error_text(error), "error")
    return redirect(request, url, "Randevu iptal edildi, saat yeniden açıldı.")


@app.post("/appointments/{appointment_id}/no-show")
def mark_no_show(request: Request, appointment_id: int, day: Annotated[date, Form()], department: Annotated[int, Form()],
                 user=require("secretary", "admin")):
    url = "/appointments?" + urlencode({"day": day, "department": department})
    try:
        with connect(user) as conn:
            conn.execute("CALL mark_no_show(%s)", (appointment_id,))
    except psycopg.errors.RaiseException as error:
        return redirect(request, url, error_text(error), "error")
    return redirect(request, url, "Hasta gelmedi olarak işaretlendi.")


# --- Patients --------------------------------------------------------------

def search_patients(user, q, masked):
    q = q.strip()
    if len(q) < 2:
        return []
    with connect(user) as conn:
        if q.isdigit():
            if masked:
                return conn.execute("SELECT * FROM find_patient(%s)", (q,)).fetchall()
            where, value = "national_id = %s", q
        else:
            escaped = q.replace("\\", r"\\").replace("%", r"\%").replace("_", r"\_")
            value = f"%{escaped}%"
            where = ("search_name" if masked else "normalize_name(first_name || ' ' || last_name)") + " LIKE normalize_name(%s)"
        source = "v_patients_masked" if masked else "(SELECT *, calculate_age(birth_date) AS age FROM patients) p"
        return conn.execute(
            f"SELECT * FROM {source} WHERE {where} ORDER BY first_name, last_name, patient_id LIMIT 50", (value,)).fetchall()


@app.get("/patients")
def patients_page(request: Request, created: int | None = None, user=require("admin", "doctor", "secretary")):
    patients = None
    if created and user["role"] != "doctor":
        with connect(user) as conn:
            patients = conn.execute("SELECT * FROM v_patients_masked WHERE patient_id = %s", (created,)).fetchall()
    return render(request, "patients.html", patients=patients, q="")


@app.post("/patients/search")
def patients_search(request: Request, q: Annotated[str, Form()] = "", user=require("admin", "doctor", "secretary")):
    return render(request, "patients.html", patients=search_patients(user, q, masked=user["role"] == "secretary"), q=q)


@app.get("/patients/new")
def new_patient(request: Request, doctor_id: int | None = None, start: datetime | None = None, user=require("secretary", "admin")):
    return render(request, "patient_new.html", form={}, doctor_id=doctor_id, start=start)


def patient_form(
    national_id: Annotated[str, Form()], first_name: Annotated[str, Form()], last_name: Annotated[str, Form()],
    birth_date: Annotated[date, Form()], gender: Annotated[str, Form()], phone: Annotated[str, Form()],
    blood_type: Annotated[str, Form()] = "", email: Annotated[str, Form()] = "",
):
    return dict(national_id=national_id.strip(), first_name=first_name.strip(), last_name=last_name.strip(), birth_date=birth_date,
                gender=gender, blood_type=blood_type or None, phone=phone.replace(" ", ""), email=email.strip() or None)


PatientForm = Annotated[dict, Depends(patient_form)]


def save_patient(user, statement, form):
    """Returns (patient_id, None) or (None, error message)."""
    if not form["first_name"] or not form["last_name"]:
        return None, "Ad ve soyad zorunludur."
    try:
        with connect(user) as conn:
            row = conn.execute(statement, form).fetchone()
    except (psycopg.IntegrityError, psycopg.DataError) as error:
        return None, error_text(error)
    if not row:
        raise HTTPException(404)
    return row["patient_id"], None


@app.post("/patients")
def create_patient(request: Request, form: PatientForm, doctor_id: Annotated[int | None, Form()] = None,
                   start: Annotated[datetime | None, Form()] = None, user=require("secretary", "admin")):
    patient_id, error = save_patient(
        user, """INSERT INTO patients (national_id, first_name, last_name, birth_date, gender, blood_type, phone, email)
                 VALUES (%(national_id)s, %(first_name)s, %(last_name)s, %(birth_date)s, %(gender)s, %(blood_type)s, %(phone)s, %(email)s)
                 RETURNING patient_id""", form)
    if error:
        return render(request, "patient_new.html", 409, form=form, doctor_id=doctor_id, start=start, error=error)
    if doctor_id and start:
        query = urlencode({"doctor_id": doctor_id, "start": start.isoformat(), "patient_id": patient_id})
        return redirect(request, f"/appointments/new?{query}", "Hasta kaydedildi. Randevuyu tamamlayın.")
    return redirect(request, f"/patients?created={patient_id}", "Hasta kaydedildi.")


# Admin only: the form shows unmasked data.
@app.get("/patients/{patient_id}/edit")
def edit_patient(request: Request, patient_id: int, user=require("admin")):
    with connect(user) as conn:
        form = load_patient(conn, patient_id)
    return render(request, "patient_new.html", form=form, patient_id=patient_id)


@app.post("/patients/{patient_id}/edit")
def update_patient(request: Request, patient_id: int, form: PatientForm, user=require("admin")):
    _, error = save_patient(
        user, """UPDATE patients SET national_id = %(national_id)s, first_name = %(first_name)s, last_name = %(last_name)s,
                        birth_date = %(birth_date)s, gender = %(gender)s, blood_type = %(blood_type)s, phone = %(phone)s, email = %(email)s
                 WHERE patient_id = %(patient_id)s RETURNING patient_id""", {**form, "patient_id": patient_id})
    if error:
        return render(request, "patient_new.html", 409, form=form, patient_id=patient_id, error=error)
    return redirect(request, f"/patients?created={patient_id}", "Hasta bilgileri güncellendi.")


@app.post("/patients/{patient_id}/delete")
def delete_patient(request: Request, patient_id: int, user=require("admin")):
    try:
        with connect(user) as conn:
            conn.execute("DELETE FROM patients WHERE patient_id = %s", (patient_id,))
    except psycopg.IntegrityError as error:
        return redirect(request, f"/patients/{patient_id}/edit", error_text(error), "error")
    return redirect(request, "/patients", "Hasta silindi.")


# --- Doctor ----------------------------------------------------------------

def load_history(conn, patient_id):
    history = conn.execute("SELECT * FROM v_patient_history WHERE patient_id = %s ORDER BY examined_at DESC", (patient_id,)).fetchall()
    medicines = {}
    for item in conn.execute("SELECT * FROM v_prescription_details WHERE patient_id = %s ORDER BY medicine", (patient_id,)):
        medicines.setdefault(item["examination_id"], []).append(item)
    return [{**entry, "medicines": medicines.get(entry["examination_id"], [])} for entry in history]


def load_patient(conn, patient_id):
    patient = conn.execute("SELECT *, calculate_age(birth_date) AS age FROM patients WHERE patient_id = %s", (patient_id,)).fetchone()
    if not patient:
        raise HTTPException(404)
    return patient


@app.get("/calendar")
def calendar(request: Request, day: date | None = None, user=require("doctor")):
    day = day or next_weekday(date.today())
    monday = day - timedelta(days=day.weekday())
    with connect(user) as conn:
        rows = conn.execute(
            """SELECT * FROM v_doctor_appointments
               WHERE start_at >= %s::date AND start_at < %s::date + 5 AND status <> 'cancelled'""", (monday, monday)).fetchall()
    return render(request, "calendar.html", monday=monday, days=[monday + timedelta(days=i) for i in range(5)], count=len(rows),
                  today=date.today(), booked={(a["start_at"].date(), a["start_at"].strftime("%H:%M")): a for a in rows},
                  previous=monday - timedelta(days=7), following=monday + timedelta(days=7))


@app.get("/patients/{patient_id}")
def patient_file(request: Request, patient_id: int, user=require("doctor")):
    with connect(user) as conn:
        patient, history = load_patient(conn, patient_id), load_history(conn, patient_id)
    return render(request, "patient_file.html", patient=patient, history=history)


def visit_page(request, user, appointment_id, status_code=200, form=None, items=None, error=None):
    with connect(user) as conn:
        visit = conn.execute("SELECT * FROM v_doctor_appointments WHERE appointment_id = %s", (appointment_id,)).fetchone()
        if not visit:
            raise HTTPException(404)
        patient = load_patient(conn, visit["patient_id"])
        history = load_history(conn, visit["patient_id"])
        medicines = conn.execute("SELECT * FROM medicines ORDER BY name, form").fetchall()
        examined = conn.execute("SELECT examination_id FROM examinations WHERE appointment_id = %s", (appointment_id,)).fetchone()
    can_examine = visit["status"] == "scheduled" and visit["start_at"].date() <= date.today()
    return render(request, "visit.html", status_code, visit=visit, patient=patient, history=history, medicines=medicines,
                  can_examine=can_examine, examination_id=examined and examined["examination_id"],
                  form=form or {}, items=items or [{}], error=error)


@app.get("/visits/{appointment_id}")
def visit(request: Request, appointment_id: int, user=require("doctor")):
    return visit_page(request, user, appointment_id)


@app.post("/visits/{appointment_id}")
def complete_visit(
    request: Request, appointment_id: int, complaint: Annotated[str, Form()], diagnosis: Annotated[str, Form(max_length=200)],
    notes: Annotated[str, Form()] = "", medicine_id: Annotated[list[str], Form()] = [], dose: Annotated[list[str], Form()] = [],
    times_per_day: Annotated[list[str], Form()] = [], duration_days: Annotated[list[str], Form()] = [], user=require("doctor"),
):
    form = {"complaint": complaint.strip(), "diagnosis": diagnosis.strip(), "notes": notes.strip()}
    items = [{"medicine_id": m, "dose": d.strip(), "times_per_day": t, "duration_days": n}
             for m, d, t, n in zip(medicine_id, dose, times_per_day, duration_days) if m]
    error = None
    if not form["complaint"] or not form["diagnosis"]:
        error = "Şikâyet ve tanı zorunludur."
    elif any(not all(item.values()) for item in items):
        error = "Seçilen her ilaç için doz, günlük kullanım ve süre girin."
    else:
        try:
            # Same transaction: a failed prescription also undoes the examination.
            with connect(user) as conn:
                examination = conn.execute(
                    "CALL complete_examination(%s, %s, %s, %s, NULL)",
                    (appointment_id, form["complaint"], form["diagnosis"], form["notes"] or None)).fetchone()
                if items:
                    conn.execute("CALL create_prescription(%s, %s, NULL)", (examination["p_examination_id"], Jsonb(items)))
        except (psycopg.errors.RaiseException, psycopg.IntegrityError, psycopg.DataError) as exc:
            error = error_text(exc)
    if error:
        return visit_page(request, user, appointment_id, 409, form, items, error)
    return redirect(request, f"/visits/{appointment_id}", "Muayene kaydedildi.")


# --- Admin -----------------------------------------------------------------

@app.get("/dashboard")
def dashboard(request: Request, user=require("admin")):
    with connect(user) as conn:
        today = conn.execute(
            """SELECT count(*) FILTER (WHERE status <> 'cancelled') AS total, count(*) FILTER (WHERE status = 'completed') AS completed
               FROM v_daily_appointments""").fetchone()
        patients = conn.execute("SELECT count(*) AS n FROM patients").fetchone()["n"]
        departments = conn.execute("SELECT * FROM v_department_stats ORDER BY appointment_count DESC").fetchall()
        doctors = conn.execute("SELECT * FROM v_doctor_workload ORDER BY completed_last_30_days DESC, doctor_name").fetchall()
        # The first month holds only part of its data.
        months = conn.execute(
            """SELECT month, sum(completed)::int AS completed, sum(cancelled)::int AS cancelled, sum(no_show)::int AS no_show
               FROM mv_monthly_stats WHERE month <= CURRENT_DATE AND month > (SELECT min(month) FROM mv_monthly_stats)
               GROUP BY month ORDER BY month""").fetchall()
    completed = sum(d["completed_last_30_days"] for d in doctors)
    missed = sum(d["no_show_last_30_days"] for d in doctors)
    top = max((m["completed"] for m in months), default=0)
    scale = max(-(-top // 2000) * 2000, 1)
    return render(request, "dashboard.html", today=today, patients=patients, departments=departments, doctors=doctors, months=months,
                  scale=scale, top=top, upcoming=sum(d["upcoming"] for d in doctors), current_month=date.today().replace(day=1),
                  completed=completed, no_show_rate=round(100 * missed / (completed + missed), 1) if completed + missed else None)


@app.post("/dashboard/refresh")
def refresh_statistics(request: Request, user=require("admin")):
    with connect(user) as conn:
        conn.execute("CALL refresh_statistics()")
    return redirect(request, "/dashboard", "Aylık istatistikler güncellendi.")


@app.get("/audit")
def audit(request: Request, table: str = "", user=require("admin")):
    with connect(user) as conn:
        logs = conn.execute(
            """SELECT l.*, u.username FROM audit_log l LEFT JOIN app_users u USING (user_id)
               WHERE %(table)s::text = '' OR l.table_name = %(table)s::text ORDER BY l.log_id DESC LIMIT 100""", {"table": table}).fetchall()
    for log in logs:
        old, new = log["old_data"] or {}, log["new_data"] or {}
        log["changes"] = [(k, old.get(k), new.get(k)) for k in new if old.get(k) != new.get(k)] if log["operation"] == "UPDATE" else []
    return render(request, "audit.html", logs=logs, table=table)


# --- Management (admin) ----------------------------------------------------

SECTIONS = {
    "doctors": """SELECT d.doctor_id, d.title || ' ' || d.first_name || ' ' || d.last_name AS name, dep.name AS department,
                         d.license_no, u.username, d.is_active
                  FROM doctors d JOIN departments dep USING (department_id) LEFT JOIN app_users u USING (user_id)
                  ORDER BY d.doctor_id DESC""",
    "departments": """SELECT dep.*, count(d.doctor_id) AS doctor_count
                      FROM departments dep LEFT JOIN doctors d USING (department_id) GROUP BY dep.department_id ORDER BY dep.name""",
    "medicines": "SELECT * FROM medicines ORDER BY name, form, strength",
    "users": """SELECT user_id, username, role, is_active, created_at FROM app_users
                WHERE role <> 'doctor' ORDER BY role, username""",
}


def management_page(request, user, section, status_code=200, form=None, error=None):
    if section not in SECTIONS:
        raise HTTPException(404)
    with connect(user) as conn:
        rows = conn.execute(SECTIONS[section]).fetchall()
        departments = conn.execute("SELECT * FROM departments ORDER BY name").fetchall()
    return render(request, "management.html", status_code, section=section, rows=rows, departments=departments, form=form or {}, error=error)


def manage(request, user, section, message, statement, values):
    values = {key: value.strip() if isinstance(value, str) and key != "password" else value for key, value in values.items()}
    if "" in values.values():
        return management_page(request, user, section, 409, values, "Tüm alanları doldurun.")
    try:
        with connect(user) as conn:
            conn.execute(statement, values)
    except (psycopg.errors.RaiseException, psycopg.IntegrityError, psycopg.DataError) as error:
        if "id" in values:
            return redirect(request, f"/management/{section}", error_text(error), "error")
        return management_page(request, user, section, 409, values, error_text(error))
    return redirect(request, f"/management/{section}", message)


@app.get("/management")
def management(user=require("admin")):
    return RedirectResponse("/management/doctors", 303)


@app.get("/management/{section}")
def management_section(request: Request, section: str, user=require("admin")):
    return management_page(request, user, section)


@app.post("/management/doctors")
def add_doctor(
    request: Request, department_id: Annotated[int, Form()], license_no: Annotated[str, Form()], title: Annotated[str, Form()],
    first_name: Annotated[str, Form()], last_name: Annotated[str, Form()], username: Annotated[str, Form()],
    password: Annotated[str, Form()], user=require("admin"),
):
    return manage(
        request, user, "doctors", "Doktor eklendi.",
        """CALL create_doctor(%(department_id)s, %(license_no)s, %(title)s, %(first_name)s, %(last_name)s,
                              %(username)s, %(password)s, NULL)""",
        dict(department_id=department_id, license_no=license_no, title=title, first_name=first_name, last_name=last_name,
             username=username, password=password))


@app.post("/management/doctors/{doctor_id}/active")
def toggle_doctor(request: Request, doctor_id: int, active: Annotated[bool, Form()], user=require("admin")):
    return manage(request, user, "doctors", "Doktor yeniden etkin." if active else "Doktor pasif yapıldı.",
                  "CALL set_doctor_active(%(id)s, %(active)s)", {"id": doctor_id, "active": active})


@app.post("/management/departments")
def add_department(request: Request, name: Annotated[str, Form()], floor: Annotated[int, Form()], user=require("admin")):
    return manage(request, user, "departments", "Bölüm eklendi.",
                  "INSERT INTO departments (name, floor) VALUES (%(name)s, %(floor)s)", {"name": name, "floor": floor})


@app.post("/management/departments/{department_id}/delete")
def delete_department(request: Request, department_id: int, user=require("admin")):
    return manage(request, user, "departments", "Bölüm silindi.",
                  "DELETE FROM departments WHERE department_id = %(id)s", {"id": department_id})


@app.post("/management/medicines")
def add_medicine(request: Request, barcode: Annotated[str, Form()], name: Annotated[str, Form()], form: Annotated[str, Form()],
                 strength: Annotated[str, Form()], user=require("admin")):
    return manage(request, user, "medicines", "İlaç eklendi.",
                  "INSERT INTO medicines (barcode, name, form, strength) VALUES (%(barcode)s, %(name)s, %(form)s, %(strength)s)",
                  {"barcode": barcode, "name": name, "form": form, "strength": strength})


@app.post("/management/medicines/{medicine_id}/delete")
def delete_medicine(request: Request, medicine_id: int, user=require("admin")):
    return manage(request, user, "medicines", "İlaç silindi.",
                  "DELETE FROM medicines WHERE medicine_id = %(id)s", {"id": medicine_id})


# Doctors get their account through create_doctor, so only the other two roles are offered here.
@app.post("/management/users")
def add_user(request: Request, username: Annotated[str, Form()], password: Annotated[str, Form()],
             role: Annotated[Literal["admin", "secretary"], Form()], user=require("admin")):
    return manage(request, user, "users", "Kullanıcı eklendi.", "CALL create_user(%(username)s, %(password)s, %(role)s, NULL)",
                  {"username": username, "password": password, "role": role})


@app.post("/management/users/{user_id}/active")
def toggle_user(request: Request, user_id: int, active: Annotated[bool, Form()], user=require("admin")):
    return manage(request, user, "users", "Kullanıcı yeniden etkin." if active else "Kullanıcı pasif yapıldı.",
                  "CALL set_user_active(%(id)s, %(active)s)", {"id": user_id, "active": active})
