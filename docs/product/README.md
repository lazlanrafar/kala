# Kebutuhan produk

Kala direncanakan menjadi platform media kreatif di Mac. Yang ada sekarang adalah editor video yang tampil dan bekerja seperti CapCut, dengan agent yang ikut mengedit secara langsung.

## Modul

| Modul | Fungsi | Status pada 1 Januari 2027 | Rencana |
| --- | --- | --- | --- |
| KALA Studio | Edit video | Ada | [Video Engine](../plans/video-engine.md), [Timeline](../plans/timeline.md), [Editor UI](../plans/editor-ui.md), [Agent](../plans/agent.md), [Style Effects](../plans/style-effects.md) |
| KALA Photo | Edit foto dan proses RAW | Rilis pertama: pilih, develop, warna, crop, salin setelan, export | [Photo](../plans/photo.md) |
| KALA Archive | Pustaka media dan pengelolaan aset | Sebagian: pencarian, tag, koleksi, duplikat, dan file pendukung | [Footage Library](../plans/footage-library.md), [Archive](../plans/archive.md) |
| KALA AI | Pencarian pintar, tag, dan otomatisasi | Sebagian: pencarian kalimat, usulan tag setelah scan, dan agent editor | [AI](../plans/ai.md) |

Pindah modul lewat sidebar. Home menampilkan semua modul, dan daftar project video ada di Studio. Archive menampilkan library footage tanpa project terbuka.

## Masalah

- Video esai sinematik butuh banyak potongan pendek. Di channel acuan, rata-rata satu shot berlangsung sekitar 1,5 detik.
- Mencari momen yang tepat di footage mentah memakan waktu, apalagi kalau file tersebar di external storage.
- Agent yang mengedit tanpa terlihat sulit diawasi dan sulit dihentikan.

## Tujuan

1. Mengedit satu video lengkap dari import sampai export dengan cara kerja yang sudah dikenal dari CapCut.
2. Melihat agent bekerja: cursor-nya bergerak di timeline, dan hasilnya bisa dibatalkan.
3. Menghasilkan gaya seperti channel it's Dzee tanpa pindah app.
4. Menemukan footage dengan kalimat biasa, misalnya "senang di pantai".

## Pengguna

Satu orang, di satu Mac M4 24 GB dengan macOS 26.5. App ini belum disiapkan untuk orang lain.

## Kebutuhan

| ID | Kebutuhan | Prioritas |
| --- | --- | --- |
| REQ-1 | Tata letak seperti CapCut desktop: media, player, inspector, dan timeline | P0 |
| REQ-2 | Import video, audio, dan gambar, lalu taruh di timeline | P0 |
| REQ-3 | Potong, geser, trim, hapus, ubah kecepatan, undo, dan redo | P0 |
| REQ-4 | Preview mulus dan export yang hasilnya sama dengan preview | P0 |
| REQ-5 | Project tersimpan otomatis dan file rusak tidak ditimpa | P0 |
| REQ-6 | Agent mengedit timeline yang sama secara langsung | P0 |
| REQ-7 | Cursor agent terlihat dan tidak menggerakkan mouse pengguna | P0 |
| REQ-8 | Edit pengguna selalu menang, dan hasil satu giliran agent bisa dibatalkan | P0 |
| REQ-9 | Teks tulisan tangan, beberapa gaya warna, dan rasio lebar | P1 |
| REQ-10 | Coretan yang menutupi wajah dan mengikuti gerakannya, dengan koreksi manual | P1 |
| REQ-11 | Cutout subjek di atas latar hitam | P2 |
| REQ-12 | Mencari footage dengan kalimat bahasa Indonesia | P1 |
| REQ-13 | Pencarian tetap jalan saat external storage dilepas | P1 |
| REQ-14 | Merapikan footage lewat tag dan koleksi tanpa menyentuh file asli | P1 |
| REQ-15 | Memindahkan file asli hanya lewat rencana yang disetujui pengguna | P2 |
| REQ-16 | Scan folder membuat file pendukung Kala yang dipakai AI untuk mencari, misalnya "sedih di pantai" | P1 |
| REQ-17 | Tag diusulkan otomatis dari isi footage | P2 |
| REQ-18 | Edit foto dan proses RAW | P2 |

## Di luar cakupan

- Windows, Linux, App Store, dan notarization.
- Kolaborasi beberapa orang dan sinkronisasi cloud.
- Pustaka stiker, template, musik, dan efek milik CapCut. Logo dan aset CapCut tidak dipakai.
- Proxy otomatis dan cutout di atas kolase terang untuk rilis pertama.

## Belum terbukti

| Hal | Kenapa penting |
| --- | --- |
| Preview tanpa kedipan hitam saat agent memotong atau menggeser klip beruntun | Menentukan apakah player bawaan Apple bisa dipertahankan |
| Jeda dari perintah sampai cursor agent bergerak | Menentukan apakah jalur Claude Code terasa langsung |
| Pelacakan wajah yang gelap, menyamping, atau tertutup | Satu frame yang meleset memperlihatkan wajah |
| Pencarian emosi seperti "senang" | Tempat mudah dikenali, emosi lemah |
| Kecepatan efek dan indeks di Mac ini | Belum ada pengukuran di M4 milik pengguna |

Bukti dan angkanya ada di laporan riset, `../reports/Video editor Mac ala itsdzee.html` dari folder repo. Catatan mentahnya ada di `../research_notes/Video editor Mac ala itsdzee/`. Rincian gaya ada di catatan channel (`channel_itsdzee.md`).
