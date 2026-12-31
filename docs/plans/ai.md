# Epic AI

Pencarian pintar, tag, dan otomatisasi yang dipakai semua modul.

**Judul tiket:** `[AI] : Pencarian, tag, dan otomatisasi`

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| epic | medium | in progress | 2027-04-14 | 2027-04-30 |

Status: dibuat, menunggu uji pada footage asli. Pencarian dengan kalimat sudah ada di [Footage Library](footage-library.md), dan agent editor ada di [Agent](agent.md). Epic ini hanya berisi yang belum ada.

## Story

### [AI] : Tag otomatis dari isi footage

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | medium | in progress | 2027-04-14 | 2027-04-23 |

- [x] Tempat, suasana, dan kegiatan diusulkan sebagai tag
- [x] Pengguna bisa menerima atau menolak usulan
- [x] Tidak ada gambar yang keluar dari Mac tanpa izin
- [ ] Minimal 8 dari 10 usulan diterima pada footage asli

Ukuran awal: 80 foto bebas dari internet yang tidak dipakai untuk menyetel. Hasilnya 82 usulan pada 55 foto, dan sekitar 74 benar menurut satu penilai (90%). Foto lepas lebih beragam daripada footage satu perjalanan, jadi angka ini belum membuktikan target di atas. Ulangi dengan `KALA_PHOTOS` di `SuggestionTests.swift`.

### [AI] : Tentukan otomatisasi pertama

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | low | in progress | 2027-04-26 | 2027-04-30 |

- [ ] Satu pekerjaan berulang dipilih bersama pengguna (diambil dari rekomendasi riset, menunggu persetujuan setelah dicoba)
- [x] Cakupan dan batasnya dicatat di halaman ini

Yang dipilih adalah **intake**: usulan tag dan tanda masalah setelah folder discan.

**Yang dilakukan**

- Mengusulkan paling banyak lima tag per file, dari 46 kata Indonesia yang bisa diubah di KALA AI, Words.
- Menandai file yang hitam, sangat buram, atau hampir sama dengan file lain.
- Mengumpulkan semuanya di satu daftar, di halaman KALA AI. Usulan tag juga bisa dibuka dari panel Footage. Menerima atau menolak bisa per tag, per file, atau untuk semua yang dipilih, dan bisa dibatalkan.
- Berjalan sendiri di latar belakang, hanya di Mac ini. Bisa dimatikan di Overview atau di menu panel Footage.

**Batasnya**

- Usulan bukan tag dan tidak dipakai pencarian sebelum diterima.
- Tidak ada file yang dihapus atau dipindah. Tanda hanya petunjuk, dan belum bisa disembunyikan satu per satu.
- Perasaan orang tidak diusulkan.
- Banyak file tidak mendapat usulan. Kalau semua footage mirip, hanya label Vision yang bisa memunculkan tag. Dengan kurang dari sekitar 10 file, begitu juga.
- Nama tempat tidak dikenali, hanya jenis tempat.
- Buram ringan dan goyangan tidak ditandai.
- Kalau yang diterima kurang dari 8 dari 10, naikkan ambang atau pendekkan daftar kata sebelum menambah fitur.
