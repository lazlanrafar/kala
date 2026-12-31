# Epic Video Engine

Membuktikan preview tetap mulus, lalu memakai renderer yang sama untuk export.

**Judul tiket:** `[Video Engine] : Preview dan export`

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| epic | high | in progress | 2026-12-31 | 2027-01-20 |

## Story

### [Video Engine] : Preview timeline dengan satu renderer

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | urgent | done | 2026-12-31 | 2027-01-05 |

- [x] Video, gambar, dan teks dari beberapa track tampil dalam urutan yang benar
- [x] Klip dengan rotasi kamera tampil tegak
- [x] Warna preview dan hasil export sama pada frame yang sama

### [Video Engine] : Bukti preview mulus saat klip diubah beruntun

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | urgent | planned | 2027-01-05 | 2027-01-08 |

- [ ] Skrip mengirim 5 perubahan waktu per detik pada timeline 50 klip saat video diputar
- [ ] Jumlah frame hitam dan jeda dicatat dari rekaman layar
- [ ] Hasilnya menentukan apakah player kedua atau player sendiri diperlukan

### [Video Engine] : Export dengan progres dan tombol batal

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | done | 2026-12-31 | 2027-01-12 |

- [x] File MP4 jadi dengan durasi dan suara yang benar
- [x] Export bisa dibatalkan tanpa merusak file lama
- [x] Media yang hilang disebutkan sebelum export dimulai

### [Video Engine] : Pengaman untuk export yang macet

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | medium | in progress | 2027-01-12 | 2027-01-14 |

- [x] Export tanpa kemajuan selama dua menit dihentikan dengan pesan jelas
- [ ] Editing tetap bisa dilakukan selama export

### [Video Engine] : Frame rate project 24 dan 25 fps

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-01-14 | 2027-01-20 |

- [x] Project bisa memakai 24, 25, atau 30 fps
- [x] Preview dan export memakai frame rate project
- [x] Project lama tetap terbuka dengan 30 fps
