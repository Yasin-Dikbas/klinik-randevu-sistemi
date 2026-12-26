# Klinik Randevu Sistemi

PostgreSQL 17, FastAPI ve Jinja ile klinik randevu, muayene ve reçete yönetimi. Tüm veriler kurgusaldır.
YZM 3107 - Veritabanı Yönetim Sistemleri dersi projesidir. İşler [Trello panosunda](https://trello.com/b/93u9TIJY/klinik-randevu-sistemi) takip edildi.

![Yönetici ekranı](docs/screenshots/dashboard.png)

| Sekreter: günlük randevular | Doktor: haftalık takvim |
|---|---|
| ![Günlük randevular](docs/screenshots/appointments.png) | ![Haftalık takvim](docs/screenshots/calendar.png) |

## Özellikler

- 10 tablo, 3NF; PK, FK, UNIQUE, CHECK, EXCLUDE ve NOT NULL kısıtları
- Çakışan randevuları veritabanında engelleyen `EXCLUDE` kısıtı
- 7 view, 1 materialized view, 6 stored procedure, kullanıcı tanımlı fonksiyonlar ve işlem kaydı trigger'ları
- 3 rol, satır bazlı güvenlik (RLS), TC ve telefon maskeleme
- Ölçülmüş [indeks ve performans çalışması](docs/performance.md)

## Varlık ilişki modeli

```mermaid
erDiagram
    departments ||--o{ doctors : "has"
    app_users |o--o| doctors : "logs in as"
    app_users |o--o{ appointments : "creates"
    app_users |o--o{ audit_log : "performs"
    patients ||--o{ appointments : "books"
    doctors ||--o{ appointments : "attends"
    appointments ||--o| examinations : "results in"
    examinations ||--o{ prescriptions : "produces"
    prescriptions ||--o{ prescription_items : "contains"
    medicines ||--o{ prescription_items : "listed in"
```

Sütunlarıyla birlikte: [docs/er-diagram.mmd](docs/er-diagram.mmd)

## Kurulum

1. `.env.example` dosyasını `.env` adıyla kopyalayıp değerleri değiştirin.
2. Veritabanını başlatın (ilk açılışta tablolar ve örnek veriler yüklenir, yaklaşık 1 dakika sürer):
   `docker compose up -d --wait`
3. Uygulamayı kurup başlatın (Windows):
   ```
   python -m venv .venv
   .venv\Scripts\python -m pip install -r requirements.txt
   .venv\Scripts\python -m uvicorn app.main:app --port 8000
   ```
4. http://127.0.0.1:8000 adresini açın. Demo şifresi: `Demo1234!`

| Rol | Kullanıcı adı |
|---|---|
| Yönetici | `admin` |
| Sekreter | `sekreter1` |
| Doktor | `mehmet.yilmaz` |

Örnek randevular kurulum gününe göre üretilir ve sonraki 30 günü kapsar. Verileri bugüne göre yenilemek için
(elle eklenen kayıtlar silinir):

```
docker compose down -v
docker compose up -d --wait
```

## Testler

Veritabanı testleri (Git Bash veya Linux/macOS kabuğunda):

```
for t in constraints routines security seed; do
  docker exec -i clinic-db psql -U postgres -d clinic < tests/${t}_test.sql
done
```

`tests/web_test.py` veri yazdığı için ana veritabanında çalışmaz; ayrı bir geçici veritabanı ister. O veritabanının
portu `DB_PORT`, konteyner adı `DB_CONTAINER` ortam değişkeniyle verilir. Test ayrıca `httpx` paketini gerektirir.

## Dosyalar

- `sql/`: şema, örnek veri, fonksiyon, view, prosedür, trigger, yetki ve indeksler (sırayla çalışır)
- `docs/`: ER diyagramı ve performans ölçümleri
- `tests/`: veritabanı ve web testleri
- `app/`: web uygulaması
