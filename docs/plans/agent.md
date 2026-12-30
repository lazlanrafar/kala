# Epic Agent

Agent memakai lapisan perintah yang sama, dan pekerjaannya terlihat.

**Judul tiket:** `[Agent] : Agent mengedit langsung`

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| epic | high | planned | 2027-01-08 | 2027-02-10 |

## Story

### [Agent] : Bukti jeda cursor agent

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | urgent | planned | 2027-01-08 | 2027-01-13 |

- [ ] Dua alat tersedia: baca timeline dan potong klip
- [ ] Jeda dari prompt sampai cursor bergerak diukur dan dicatat
- [ ] Hasilnya menentukan apakah jalur Claude Code dipakai

### [Agent] : Server MCP lokal dengan perintah tervalidasi

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | planned | 2027-01-14 | 2027-01-21 |

- [ ] Server hanya menerima koneksi lokal dengan token per sesi
- [ ] Angka, id, dan rentang yang salah ditolak tanpa crash
- [ ] Setiap perintah mengembalikan keadaan terbaru, bukan hanya sukses

### [Agent] : Cursor agent yang terlihat

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | planned | 2027-01-20 | 2027-01-26 |

- [ ] Cursor bergerak ke klip atau tombol yang menjadi target
- [ ] Mouse pengguna tidak bergerak dan klik tetap berfungsi
- [ ] Posisi tetap benar saat timeline digeser atau di-zoom
- [ ] Reduce Motion dihormati

### [Agent] : Undo satu giliran agent

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | planned | 2027-01-25 | 2027-02-01 |

- [ ] Satu giliran agent bisa dibatalkan dalam satu langkah
- [ ] Edit pengguna setelah giliran itu tidak hilang
- [ ] Klip yang sudah diubah pengguna dilewati dan disebutkan

### [Agent] : Konflik edit, jeda, dan stop

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | high | planned | 2027-01-29 | 2027-02-04 |

- [ ] Perintah agent pada klip yang sedang digeser pengguna ditolak
- [ ] Stop menghentikan giliran dan menyimpan edit yang sudah selesai

### [Agent] : Panel chat di editor

| Jenis | Prioritas | Status | Mulai (estimasi) | Selesai (estimasi) |
| --- | --- | --- | --- | --- |
| story | medium | planned | 2027-02-02 | 2027-02-10 |

- [ ] Pengguna bisa menulis permintaan dan melihat langkah agent
- [ ] Kesalahan login atau batas pemakaian ditampilkan jelas
