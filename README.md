# Klinik Randevu Sistemi

PostgreSQL 17, FastAPI ve Jinja ile klinik randevu, muayene ve reçete yönetimi. Tüm veriler kurgusaldır.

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

## Dosyalar

- `sql/`: şema, örnek veri, fonksiyon, view, prosedür, trigger, yetki ve indeksler (sırayla çalışır)
- `docs/`: ER diyagramı ve performans ölçümleri
- `tests/`: veritabanı ve web testleri
- `app/`: web uygulaması
