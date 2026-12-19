# Sorgu performansı

206.126 randevu, 171.411 muayene ve 20.000 hasta üzerinde ölçüldü. Süreler 11 çalıştırmanın ortancasıdır
(`EXPLAIN ANALYZE`, veri önbellekteyken). Tekrarlamak için:

```
docker exec -i clinic-db psql -U postgres -d clinic < tests/benchmark.sql
```

| Sorgu | Önce (ms) | Sonra (ms) | Kullanılan yapı |
|---|---|---|---|
| Hasta geçmişi | 6,460 | 0,169 | `ix_appointments_patient_start` (bileşik) |
| Doktorun haftalık takvimi | 5,731 | 0,182 | `ix_appointments_start` |
| Bir günün tüm randevuları | 6,995 | 2,440 | `ix_appointments_start` |
| Muayenenin reçetesi | 2,432 | 0,076 | `ix_prescriptions_examination` (FK) |
| İsimle hasta arama | 13,688 | 0,136 | `ix_patients_search_name` (GIN, trigram) |
| Aylık istatistik | 214,215 | 0,007 | `mv_monthly_stats` (materialized view) |

Haftalık takvim doktor rolüyle, satır bazlı güvenlik açıkken 2,2 ms sürer ve `ix_appointments_doctor_start`
indeksini kullanır; bu indeks olmadan 6,7 ms sürer (9 çalıştırmanın ortancası).

## Kararlar
- PK, `UNIQUE` ve `EXCLUDE` kısıtları zaten indeks oluşturur; aynı sütunlara ikinci bir indeks eklenmedi.
- PostgreSQL yabancı anahtarları kendiliğinden indekslemez. Sık sorgulananlar indekslendi; `doctors.department_id` gibi
  küçük tablolardakiler indekslenmedi, çünkü 40 satırı baştan sona okumak zaten hızlıdır.
- Beş indeks yaklaşık 17 MB yer kaplar ve her `INSERT` işlemini biraz yavaşlatır.
- Materialized view anlık değildir; `CALL refresh_statistics()` ile yenilenir. `CONCURRENTLY` sayesinde yenileme sırasında okunabilir.
