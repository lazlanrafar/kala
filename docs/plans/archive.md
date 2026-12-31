# Epic Archive

Scan folder membuat file pendukung Kala, supaya AI bisa mencari footage tanpa membuka videonya lagi.

**Judul tiket:** `[Archive] : File pendukung untuk pencarian AI`

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| epic | high | in progress | 2027-03-15 | 2027-04-13 |

Epic ini melanjutkan [Footage Library](footage-library.md), yang sudah mengindeks folder ke satu database di Mac. Yang baru adalah file pendukung di folder `.kala`, di dalam folder footage ([keputusan 12](../decisions/README.md#keputusan)).

## Story

### [Archive] : Format file pendukung

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-03-15 | 2027-03-19 |

- [x] Isinya cukup untuk pencarian: momen, gambar kecil, ucapan, senyum dan tawa, serta tag
- [x] Ada versi format dan penanda footage, supaya file yang basi ketahuan
- [x] Drive yang tidak bisa ditulis disebutkan, dan indeks di Mac tetap dipakai

### [Archive] : Buat file pendukung saat folder discan

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-03-22 | 2027-04-02 |

- [x] Setiap video dan suara mendapat file pendukung, dan foto berbagi satu file per folder. Folder kartu kamera tidak ditulisi
- [x] Scan yang terputus bisa dilanjutkan, dan hanya footage baru atau berubah yang discan lagi
- [x] Isi footage asli tidak berubah

### [Archive] : Pencarian memakai file pendukung

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | in progress | 2027-04-05 | 2027-04-13 |

- [ ] "sedih di pantai" menemukan momen yang cocok, diuji pada footage asli
- [x] Folder yang sudah punya file pendukung bisa dicari tanpa scan ulang
- [x] File pendukung yang rusak dilewati, disebutkan, lalu dibuat ulang

### [Archive] : Halaman Archive dan tanda momen

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | medium | done | 2027-01-01 | 2027-01-01 |

- [x] Library footage punya halaman sendiri tanpa project terbuka
- [x] Keadaan setiap folder dan drive terlihat, termasuk file pendukung yang rusak atau tidak bisa ditulis
- [x] Momen bisa ditandai Keep atau Not This, dan disaring

## Belum diuji

- Drive fisik yang dicabut, drive jaringan, dan Mac kedua yang sebenarnya
- Ukuran gambar kecil dan model pada footage asli. Kalau berubah, file pendukung ditulis ulang
