"""End-to-end checks of the web app. Writes data: run only against a throwaway database (DB_PORT, DB_CONTAINER)."""
import os
import subprocess
import sys
from datetime import date, timedelta
from pathlib import Path

assert os.environ.get("DB_PORT", "5433") != "5433", "Refusing to run against the main database; set DB_PORT."
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from fastapi.testclient import TestClient  # noqa: E402

from app.main import app  # noqa: E402


def sql(statement):
    return subprocess.run(["docker", "exec", "-i", os.environ["DB_CONTAINER"], "psql", "-U", "postgres", "-d", "clinic", "-qAt"],
                          input=statement, capture_output=True, text=True, encoding="utf-8", check=True).stdout.strip()


def login(username):
    client = TestClient(app)
    assert client.post("/login", data={"username": username, "password": "Demo1234!"}).status_code == 200
    return client


with TestClient(app) as anonymous:
    assert anonymous.get("/dashboard").url.path == "/login"
    assert anonymous.post("/login", data={"username": "admin", "password": "x"}).status_code == 401
    assert anonymous.get("/missing").status_code == 404

    day = date.today() + timedelta(days=42 - date.today().weekday())
    doctor_id, department, doctor_user = sql(
        "SELECT doctor_id, department_id, username FROM doctors JOIN app_users USING (user_id) ORDER BY 1 LIMIT 1").split("|")
    start = f"{day}T09:00"

    desk = login("sekreter1")
    assert desk.get("/dashboard").status_code == 403 and desk.get("/calendar").status_code == 403
    page = desk.get("/appointments", params={"day": day, "department": department}).text
    assert page.count('class="slot free"') == 84
    assert "hafta sonu" in desk.get("/appointments", params={"day": day + timedelta(days=5)}).text
    patient = dict(national_id="99999999901", first_name="Şule", last_name="<b>Test</b>", birth_date="1990-01-01", gender="F", phone="05000000001")
    page = desk.post("/patients", data={**patient, "doctor_id": doctor_id, "start": start})
    assert page.url.path == "/appointments/new" and "999******01" in page.text and "99999999901" not in page.text and "<b>Test" not in page.text
    assert "zaten var" in desk.post("/patients", data=patient).text
    assert "999******01" in desk.post("/patients/search", data={"q": "99999999901"}).text
    assert "999******01" in desk.post("/patients/search", data={"q": "sule"}).text
    assert "Eşleşen hasta yok" in desk.post("/patients/search", data={"q": "%%"}).text
    patient_id = sql("SELECT patient_id FROM patients WHERE national_id = '99999999901'")
    booking = dict(patient_id=patient_id, doctor_id=doctor_id, start=start)
    assert "Randevu oluşturuldu" in desk.post("/appointments", data=booking).text
    assert desk.post("/appointments", data=booking).status_code == 409
    appointment_id = sql(f"SELECT max(appointment_id) FROM appointments WHERE patient_id = {patient_id}")
    page = desk.post(f"/appointments/{appointment_id}/cancel", data={"day": day, "department": department, "reason": "Hasta talebi"}).text
    assert "iptal edildi" in page and page.count('class="slot free"') == 84

    missed = sql(f"""INSERT INTO appointments (patient_id, doctor_id, start_at, end_at)
                     VALUES ({patient_id}, {doctor_id}, '2020-01-06 09:00', '2020-01-06 09:20') RETURNING appointment_id""")
    place = {"day": "2020-01-06", "department": department}
    assert "data-started" in desk.get("/appointments", params=place).text
    page = desk.post(f"/appointments/{missed}/no-show", data=place).text
    assert "gelmedi olarak işaretlendi" in page and "<small>Gelmedi</small>" in page
    assert "Yalnızca saati gelmiş" in desk.post(f"/appointments/{missed}/no-show", data=place).text

    visit = sql(f"""INSERT INTO appointments (patient_id, doctor_id, start_at, end_at)
                    VALUES ({patient_id}, {doctor_id}, CURRENT_DATE + TIME '00:10', CURRENT_DATE + TIME '00:30') RETURNING appointment_id""")
    foreign = sql(f"SELECT min(appointment_id) FROM appointments WHERE doctor_id <> {doctor_id}")
    doctor = login(doctor_user)
    assert doctor.get("/appointments").status_code == 403
    assert doctor.post(f"/appointments/{missed}/no-show", data=place).status_code == 403
    assert doctor.get("/calendar").status_code == 200
    assert doctor.get(f"/visits/{foreign}").status_code == 404
    assert "99999999901" in doctor.get(f"/visits/{visit}").text
    exam = dict(complaint="Baş ağrısı", diagnosis="Migren", notes="")
    item = dict(dose=["1 tablet"] * 2, times_per_day=["2"] * 2, duration_days=["7"] * 2)
    page = doctor.post(f"/visits/{visit}", data={**exam, **item, "medicine_id": ["1", "1"]})
    assert page.status_code == 409 and "iki kez" in page.text and "Baş ağrısı" in page.text
    assert sql(f"SELECT status FROM appointments WHERE appointment_id = {visit}") == "scheduled", "failed prescription must undo the examination"
    page = doctor.post(f"/visits/{visit}", data={**exam, **item, "medicine_id": ["1", "2"]}).text
    assert "Muayene kaydedildi" in page and "Migren" in page and "günde 2 kez" in page
    assert "99999999901" in doctor.post("/patients/search", data={"q": "sule"}).text
    assert doctor.get(f"/patients/{patient_id}").status_code == 200

    admin = login("admin")
    page = admin.get("/dashboard").text
    assert "20.001" in page and page.count('class="bar ') >= 24
    assert "güncellendi" in admin.post("/dashboard/refresh").text
    page = admin.get("/audit").text
    assert "sekreter1" in page and "Migren" not in page and "99999999901" not in page
    assert "99999999901" in admin.post("/patients/search", data={"q": "99999999901"}).text
    assert admin.get(f"/visits/{visit}").status_code == 403

    # Patient editing
    assert desk.get(f"/patients/{patient_id}/edit").status_code == 403
    assert "99999999901" in admin.get(f"/patients/{patient_id}/edit").text
    page = admin.post(f"/patients/{patient_id}/edit", data={**patient, "phone": "05000000009"}).text
    assert "güncellendi" in page and "0500*****09" in page
    assert "Telefon 05 ile" in admin.post(f"/patients/{patient_id}/edit", data={**patient, "phone": "123"}).text
    assert "Randevusu olan hasta silinemez" in admin.post(f"/patients/{patient_id}/delete").text
    assert admin.get("/patients/0/edit").status_code == 404
    page = admin.post("/patients", data={**patient, "national_id": "99999999902"})
    assert "Hasta silindi" in admin.post(f"/patients/{page.url.params['created']}/delete").text

    # Management
    assert desk.get("/management/doctors").status_code == 403 and doctor.get("/management/users").status_code == 403
    assert desk.post("/management/users", data=dict(username="x.y", password="Demo1234!", role="admin")).status_code == 403
    assert admin.get("/management/x").status_code == 404
    assert "Bölüm eklendi" in admin.post("/management/departments", data={"name": "Test Bölümü", "floor": 5}).text
    assert "zaten var" in admin.post("/management/departments", data={"name": "Test Bölümü", "floor": 5}).text
    new_department = sql("SELECT department_id FROM departments WHERE name = 'Test Bölümü'")
    new_doctor = dict(department_id=new_department, license_no="DR-T1", title="Dr.", first_name="Yeni", last_name="Doktor",
                      username="yeni.doktor", password="Demo1234!")
    assert "en az 8" in admin.post("/management/doctors", data={**new_doctor, "password": "kısa"}).text
    assert "Doktor eklendi" in admin.post("/management/doctors", data=new_doctor).text
    assert "Doktoru olan bölüm silinemez" in admin.post(f"/management/departments/{new_department}/delete").text
    assert "Dr. Yeni Doktor" in desk.get("/appointments", params={"day": day, "department": new_department}).text
    new_login = login("yeni.doktor")
    assert new_login.get("/calendar").url.path == "/calendar"
    new_id = sql("SELECT doctor_id FROM doctors WHERE license_no = 'DR-T1'")
    assert "yaklaşan randevuları var" in admin.post(f"/management/doctors/{doctor_id}/active", data={"active": "false"}).text
    assert "pasif yapıldı" in admin.post(f"/management/doctors/{new_id}/active", data={"active": "false"}).text
    assert new_login.get("/calendar").url.path == "/login", "deactivation must end the open session"
    assert "yeniden etkin" in admin.post(f"/management/doctors/{new_id}/active", data={"active": "true"}).text
    medicine = dict(barcode="8699999999999", name="Test İlacı", form="tablet", strength="1 mg")
    assert "İlaç eklendi" in admin.post("/management/medicines", data=medicine).text
    assert "Barkod 13 haneli" in admin.post("/management/medicines", data={**medicine, "barcode": "1", "name": "B"}).text
    medicine_id = sql("SELECT medicine_id FROM medicines WHERE barcode = '8699999999999'")
    assert "İlaç silindi" in admin.post(f"/management/medicines/{medicine_id}/delete").text
    assert "Reçetelerde kullanılan ilaç silinemez" in admin.post("/management/medicines/1/delete").text
    assert "Tüm alanları doldurun" in admin.post("/management/medicines", data={**medicine, "name": " "}).text
    assert "Kullanıcı eklendi" in admin.post("/management/users", data=dict(username="sekreter9", password="Demo1234!", role="secretary")).text
    assert login("sekreter9").get("/appointments").url.path == "/appointments"
    own_id = sql("SELECT user_id FROM app_users WHERE username = 'admin'")
    assert "Kendi hesabınızı" in admin.post(f"/management/users/{own_id}/active", data={"active": "false"}).text
    assert "Demo1234!" not in admin.get("/audit").text and "Doktor #" in admin.get("/audit").text
    assert admin.post("/logout").url.path == "/login" and admin.get("/audit").url.path == "/login"
print("PASS  web app")
