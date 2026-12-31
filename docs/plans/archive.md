# Epic Archive

Scan folder membuat file pendukung Kala, supaya AI bisa mencari footage tanpa membuka videonya lagi.

**Judul tiket:** `[Archive] : File pendukung untuk pencarian AI`

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| epic | high | planned | 2027-03-15 | 2027-04-13 |

Status: draft. Epic ini melanjutkan [Footage Library](footage-library.md), yang sudah mengindeks folder ke satu database di Mac. Yang baru adalah file pendukung di folder `.kala`, di dalam folder footage ([keputusan 12](../decisions/README.md#keputusan)).

## Story

### [Archive] : Format file pendukung

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | planned | 2027-03-15 | 2027-03-19 |

- [ ] Isinya cukup untuk pencarian: momen, gambar kecil, ucapan, senyum dan tawa, serta tag
- [ ] Ada versi format dan penanda footage, supaya file yang basi ketahuan
- [ ] Drive yang tidak bisa ditulis disebutkan, dan indeks di Mac tetap dipakai

### [Archive] : Buat file pendukung saat folder discan

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | planned | 2027-03-22 | 2027-04-02 |

- [ ] Setiap video, foto, dan suara di folder mendapat file pendukung
- [ ] Scan yang terputus bisa dilanjutkan, dan hanya footage baru atau berubah yang discan lagi
- [ ] Isi footage asli tidak berubah

### [Archive] : Pencarian memakai file pendukung

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | planned | 2027-04-05 | 2027-04-13 |

- [ ] "sedih di pantai" menemukan momen yang cocok, diuji pada footage asli
- [ ] Folder yang sudah punya file pendukung bisa dicari tanpa scan ulang
- [ ] File pendukung yang rusak dilewati, disebutkan, lalu dibuat ulang
