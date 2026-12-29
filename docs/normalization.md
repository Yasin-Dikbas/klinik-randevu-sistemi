# Normalizasyon

Klinikte tutulan bir reçete formundan başlayıp 3NF'e kadar adım adım gidiyoruz.

## 0. Başlangıç: tek tablo

| randevu | hasta_tc | hasta | bolum | kat | doktor_diploma | doktor | tani | recete_no | ilaclar |
|---|---|---|---|---|---|---|---|---|---|
| 1 | 100…14 | Onur Koç | Kardiyoloji | 2 | DR-00001 | Mehmet Yılmaz | Hipertansiyon | RX-1 | Ramipril 5 mg günde 1; Metoprolol 50 mg günde 1 |
| 2 | 100…14 | Onur Koç | Dahiliye | 1 | DR-00002 | Fatma Kaya | Reflü | RX-2 | Pantoprazol 40 mg günde 1 |

Sorunlar:

- **Ekleme:** Henüz randevusu olmayan hasta veya doktor kaydedilemez.
- **Güncelleme:** Onur Koç'un adı değişirse bütün satırlar tek tek düzeltilmelidir.
- **Silme:** 2. randevu silinirse Fatma Kaya ve Dahiliye bilgisi de kaybolur.

## 1NF: her hücrede tek değer

`ilaclar` sütununda birden çok değer var. Her ilaç ayrı satıra alınır, anahtar `(recete_no, ilac_barkod)` olur:

`(recete_no, ilac_barkod, ilac_adi, form, etken_doz, kullanim_dozu, gunde, gun, randevu, hasta_tc, hasta, …, doktor, bolum, kat, tani)`

## 2NF: anahtarın yalnızca bir parçasına bağlı sütun kalmaz

| Bağımlılık | Bağlı olduğu | Sonuç |
|---|---|---|
| `ilac_barkod → ilac_adi, form, etken_doz` | anahtarın yarısı | `medicines` |
| `recete_no → randevu, tani, hasta, doktor, …` | anahtarın diğer yarısı | `prescriptions` ve sonraki adım |
| `(recete_no, ilac_barkod) → kullanim_dozu, gunde, gun` | anahtarın tamamı | `prescription_items` |

`prescription_items`, reçete ile ilaç arasındaki çoka çok ilişkiyi kuran ara tablodur; birincil anahtarı iki sütunludur.

## 3NF: anahtar olmayan sütun başka bir anahtar olmayan sütuna bağlı kalmaz

Kalan reçete satırında zincirleme bağımlılıklar vardır:

```
recete_no → muayene → randevu → hasta_tc → hasta adı, telefon, doğum tarihi
                              → doktor   → ad, unvan, bölüm → kat
```

Her halka kendi tablosuna ayrılır:

| Tablo | Anahtar | Yalnızca kendi anahtarına bağlı olan bilgiler |
|---|---|---|
| `departments` | `department_id` | ad, kat |
| `doctors` | `doctor_id` | diploma no, unvan, ad, soyad, bölümü |
| `patients` | `patient_id` | TC, ad, soyad, doğum tarihi, telefon |
| `appointments` | `appointment_id` | hasta, doktor, başlangıç, bitiş, durum |
| `examinations` | `examination_id` | randevusu, şikâyet, tanı, notlar |
| `prescriptions` | `prescription_id` | muayenesi, reçete no, tarih |
| `prescription_items` | `(prescription_id, medicine_id)` | doz, günde kaç kez, kaç gün |
| `medicines` | `medicine_id` | barkod, ad, form, doz |

Giriş hesapları (`app_users`) ve işlem kaydı (`audit_log`) reçete formunun parçası değildir, ayrı ihtiyaçlardan doğmuştur.

## Bilinçli tasarım kararları

- **`examinations` tablosunda hasta ve doktor yok.** İkisine de randevu üzerinden ulaşılır. Tekrar yazılsaydı randevudaki
  doktorla muayenedeki doktor çelişebilirdi.
- **Yaş saklanmaz.** Doğum tarihinden `calculate_age` fonksiyonuyla hesaplanır, çünkü saklanan yaş her yıl eskir.
- **TC kimlik no birincil anahtar değil, `UNIQUE` sütundur.** Kişisel veri diğer tablolara ve adreslere kopyalanmaz.
- **`audit_log.old_data` ve `new_data` JSON tutar.** Bu bilinçli bir istisnadır: farklı tabloların eski hâlini tek yerde
  saklar ve üzerinde ilişki kurulmaz.
- **`mv_monthly_stats` tekrarlı veri içerir.** Kaynak tablolar 3NF kalır, bu yalnızca raporu hızlandıran bir kopyadır.
