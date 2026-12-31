# Keputusan dan pertanyaan terbuka

Halaman ini mencatat pilihan yang sudah diambil, alasannya, dan hal yang masih menunggu jawaban.

## Keputusan

| No | Keputusan | Alasan | Akibat |
| --- | --- | --- | --- |
| 1 | Bangun dari nol, bukan fork Palmier Pro | Pengguna meminta UI editor sendiri yang persis seperti CapCut | Semua fitur dasar dibuat sendiri. Kode Palmier berlisensi GPLv3 dan tidak disalin |
| 2 | Swift native dengan SwiftUI dan AppKit | Paling ringan di pengukuran yang ditemukan, dan frame video tidak perlu dikirim ke webview | Hanya untuk Mac |
| 3 | AVFoundation dengan satu compositor sendiri | Kode paling sedikit, dan satu renderer dipakai untuk preview serta export | Perubahan waktu saat playback harus dibuktikan lebih dulu |
| 4 | Satu lapisan perintah untuk mouse dan agent | Aturan, undo, dan validasi hanya ditulis sekali | UI tidak boleh mengubah project secara langsung |
| 5 | Cursor agent digambar oleh app | Mouse pengguna tetap bebas | Posisi cursor harus dihitung dari target perintah |
| 6 | Pencarian semantik, bukan RAG penuh | Yang dibutuhkan adalah momen video, bukan jawaban teks | Agent memakai pencarian ini sebagai alat |
| 7 | Tata letak mengikuti CapCut, tanpa logo dan asetnya | Cara kerja yang sudah dikenal, tanpa memakai merek orang lain | Ikon memakai SF Symbols |
| 8 | Rencana disimpan lokal dulu (diganti keputusan 11) | Pengguna meminta Boekti tidak di-init sekarang | Belum ada nomor tiket |
| 9 | Nama app diganti dari Goenting ke Kala | Pilihan pengguna, 2026-12-31 | Folder data, bundle ID, dan nama server MCP ikut berganti. `run.sh` memindahkan data lama sekali saja |
| 10 | Kala direncanakan menjadi platform media kreatif dengan empat modul | Pilihan pengguna, 2026-12-31 | Modulnya ada di [Kebutuhan produk](../product/README.md#modul). Editor video menjadi KALA Studio |
| 11 | Rencana dipindahkan ke Boekti dengan key `KALA` | Pilihan pengguna, 2026-12-31. Key tidak bisa diganti | Status pekerjaan dilihat di Boekti |
| 12 | File pendukung Archive disimpan di folder `.kala` di dalam folder footage | Ikut pindah bersama drive, jadi Mac lain tidak perlu scan ulang | Kala perlu izin tulis ke drive. Isi footage asli tetap tidak berubah |

Bukti untuk keputusan 1 sampai 6 ada di laporan riset (`../reports/Video editor Mac ala itsdzee.html`).

## Pertanyaan terbuka

| Pertanyaan | Saran |
| --- | --- |
| Apakah frame rate project perlu 24 dan 25 fps di rilis pertama? | Ya, karena gaya acuan memakainya |
| Apakah gambar kecil dari footage boleh dikirim ke Claude untuk menilai emosi? | Minta izin sekali per project, dengan pencarian lokal sebagai bawaan |
| Kamera apa yang dipakai? | Perlu daftar model supaya konversi log dan metadata tepat |
