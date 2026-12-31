# Epic Agent

Agent memakai lapisan perintah yang sama, dan pekerjaannya terlihat.

**Judul tiket:** `[Agent] : Agent mengedit langsung`

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| epic | high | in progress | 2027-01-08 | 2027-02-10 |

## Story

### [Agent] : Bukti jeda cursor agent

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | urgent | in progress | 2027-01-08 | 2027-01-13 |

- [x] Dua alat tersedia: baca timeline dan potong klip
- [ ] Jeda dari prompt sampai cursor bergerak diukur dan dicatat
- [ ] Hasilnya menentukan apakah jalur Claude Code dipakai

### [Agent] : Server MCP lokal dengan perintah tervalidasi

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-01-14 | 2027-01-21 |

- [x] Server hanya menerima koneksi lokal dengan token per sesi
- [x] Angka, id, dan rentang yang salah ditolak tanpa crash
- [x] Setiap perintah mengembalikan keadaan terbaru, bukan hanya sukses

### [Agent] : Cursor agent yang terlihat

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-01-20 | 2027-01-26 |

- [x] Cursor bergerak ke klip atau tombol yang menjadi target
- [x] Mouse pengguna tidak bergerak dan klik tetap berfungsi
- [x] Posisi tetap benar saat timeline digeser atau di-zoom
- [x] Reduce Motion dihormati

### [Agent] : Undo satu giliran agent

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-01-25 | 2027-02-01 |

- [x] Satu giliran agent bisa dibatalkan dalam satu langkah
- [x] Edit pengguna setelah giliran itu tidak hilang
- [x] Klip yang sudah diubah pengguna dilewati dan disebutkan

### [Agent] : Konflik edit, jeda, dan stop

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-01-29 | 2027-02-04 |

- [x] Perintah agent pada klip yang sedang digeser pengguna ditolak
- [x] Stop menghentikan giliran dan menyimpan edit yang sudah selesai

### [Agent] : Panel chat di editor

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | medium | done | 2027-02-02 | 2027-02-10 |

- [x] Pengguna bisa menulis permintaan dan melihat langkah agent
- [x] Kesalahan login atau batas pemakaian ditampilkan jelas
