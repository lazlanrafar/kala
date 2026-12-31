# Cara edit yang rapi dan cepat

**Sebelum mulai**
1. Beri nama file yang jelas, misalnya `jalan_kota_001`.
2. Tandai footage terbaik. Yang ragu, simpan di folder lain.
3. Tulis satu kalimat: video ini tentang apa?

**Urutan kerja**
1. Suara dulu. Rapikan voice over atau bagian yang kamu ucapkan.
2. Susun gambar sampai ceritanya jelas. Jangan pasang efek dulu.
3. Tonton sampai habis. Buang yang mengulang atau tidak menambah cerita.
4. Rapikan potongan dan jeda.
5. Tambah musik, suara latar, dan efek suara.
6. Atur warna.
7. Pasang caption paling akhir.

**Merapikan file raw**
- Tambahkan folder di Media, Footage. Lalu klik kanan foldernya dan pilih Tidy Files.
- Periksa daftar lama ke baru, baru tekan Move. Undo Last Tidying mengembalikan semuanya.
- Agent bisa mengusulkan folder dan nama dari isi gambar, misalnya "rapikan footage Bali per lokasi".
- Kartu kamera (AVCHD, M4ROOT) tidak disentuh, karena hanya bekerja kalau utuh.

**Timeline**
- Satu track untuk satu jenis isi. Suara, efek, suara latar, dan musik dipisah.
- Biarkan tombol Linkage menyala: teks, overlay, dan suara pendek ikut bergeser saat track utama berubah. Voice over dan musik tetap di tempatnya, jadi cek lagi setelah memotong gambar.
- Untuk video esai dengan voice over di track audio, matikan magnet supaya gambar sesudahnya tidak ikut bergeser.
- Tombol Check timeline menunjukkan layar kosong, potongan sisa, dan caption yang terlalu cepat.
- Sebelum perubahan besar, duplikat project dan beri nomor: v2, v3.

**Gerakan di timeline**
- Klik clip memilihnya dan memindahkan playhead ke titik itu. ⌥ klik hanya memilih.
- Clip yang diseret menempel di pointer. Kotak putus-putus menunjukkan tempat jatuhnya. Esc membatalkan.
- ⌥ seret menggandakan clip. ⌥⌘ seret mengganti bagian rekaman yang tampil (slip). ⌘ seret di potongan menggeser potongannya (roll).
- Saat menarik ujung clip, player menunjukkan frame di ujung itu. Tahan ⌥ untuk melihat sisi lain potongan. Garis merah berarti rekamannya habis.
- Clip menempel di potongan, penanda, dan playhead. Tahan N saat menyeret untuk mematikannya sementara.
- Playhead berhenti sejenak di potongan, lalu menyusul pointer. Kalau digeser cepat, playhead lewat begitu saja. Tahan ⌘ untuk geser pelan tanpa menempel. Dayanya diatur di menu View.
- Saat video diputar, kamu bebas scroll ke tempat lain. Tampilan baru mengikuti playhead lagi setelah kamu menekan play.
- B memilih alat split, lalu klik di clip untuk memotong. A atau Esc kembali ke alat pilih.
- ⇧Z menampilkan seluruh project, dan sekali lagi untuk kembali. Z mendekat ke clip yang dipilih, X kembali.
- T membuat semua track setipis satu baris, dan sekali lagi untuk kembali. Track utama tetap menampilkan gambar.
- Panah di kiri nama track melipat semua track teks, video, atau audio jadi satu baris. ⇧T melipat atau membuka semuanya. Garis kecil di baris itu menunjukkan letak clipnya.
- Klik dua kali nama track untuk menggantinya. Nama kosong mengembalikan nama bawaannya.
- Garis putus-putus di antara dua clip berarti potongan itu tidak membuang apa pun. Klik kanan, lalu Join With Next Clip.

**Mengambil footage**
- Arahkan pointer ke kartu video untuk mengintip isinya. I dan O menandai bagiannya, E memasukkannya di playhead, X menghapus tanda.
- Garis berwarna di bawah kartu menunjukkan bagian yang sudah dipakai.
- Pilih beberapa file dengan ⌘ klik atau ⇧ klik, lalu seret sekaligus.
- Teks, efek, transisi, dan filter bisa diseret langsung ke clip atau potongan.

**Mengedit lewat Terminal**
- Buka panel Agent, tekan Terminal, lalu nyalakan Edit from Terminal. Tekan Copy Command, tempel di Terminal, dan jalankan sekali saja.
- Setelah itu buka project di Kala, jalankan `claude` di Terminal, lalu tulis permintaanmu. Perubahannya terlihat langsung di timeline dan player.
- Timeline dan player mengikuti bagian yang sedang diedit, kecuali kamu sedang memakai app-nya. Bisa dimatikan lewat Follow the Agent di menu View.
- Tombol Stop di panel Agent menghentikannya. ⌘Z membatalkan satu permintaan sekaligus setelah agent diam sekitar 20 detik. Sebelum itu, ⌘Z membatalkan langkah satu per satu.
- Agent bertanya sekali per project sebelum melihat gambar, karena gambarnya dikirim ke Anthropic. Ubah pilihannya dengan tombol mata di panel Agent.
- New Key memutus semua yang tersambung. Perintahnya tidak perlu diulang, cukup jalankan ulang `claude`.
- Untuk melepasnya dari Claude Code: `claude mcp remove -s user kala`.

**Memotong**
- Setiap potongan harus punya alasan: info baru, reaksi, gerakan, atau lucu.
- Jangan memotong di tengah kata.
- Setelah kalimat penting, beri napas sekitar 1 detik.
- Jangan pindah gambar sebelum punchline selesai.
- Tidak semua potongan harus pas di beat. Pilih ketukan yang kuat saja.

**Transisi dan alat potong**
- Cut biasa adalah pilihan utama. Pakai transisi hanya saat pindah tempat, waktu, atau babak: 0,3 sampai 0,8 detik.
- Transisi masuk ke cut terdekat dari playhead, atau ke awal clip yang dipilih.
- Freeze menahan frame di playhead selama 3 detik. Tarik ujungnya untuk mengubah lama.
- Adjustment layer cocok untuk satu warna di banyak clip sekaligus.
- Keyframe: tekan tanda belah ketupat di Transform, geser playhead, lalu ubah posisi atau ukuran. Untuk warna, pakai belah ketupat di tab Color.
- Titik keyframe bisa ditarik di timeline saat clipnya dipilih. Putih untuk gerakan, oranye untuk warna. Klik kanan untuk menghapus.
- Split screen: pilih 2 sampai 4 clip yang tampil bersamaan di track berbeda, klik kanan, lalu Split Screen.
- Corners di tab Video membulatkan bingkai. Tombol lingkaran di sebelahnya membuat gambar bulat.
- Cross over the sound too di Transitions meleburkan suara dua clip. Dengarkan hasilnya, karena kata yang sudah dipotong bisa muncul lagi.
- Cut Out Person di Effects menaruh orang di atas gambar lain. Letakkan clipnya di track atas.
- Rekam suara dengan tombol mic. Video tidak bersuara selama merekam.

**Video esai**
- Rata-rata 1 sampai 3 detik per gambar.
- Dalam setiap menit, tahan satu gambar minimal 4 detik.
- Satu babak, satu suasana warna.

**Vlog, Shorts, TikTok, Reels**
- Tunjukkan bagian terbaik atau janji video di 3 detik pertama.
- Potong jeda lebih dari setengah detik, tetapi sisakan jeda untuk lucu.
- Zoom sedikit saja, sekitar 1,2 kali, pada kata yang penting.
- Meme cukup 1 sampai 2 detik. Suara yang sama paling banyak 2 kali.

**Caption**
- Klik baris di tab Captions untuk pergi ke caption itu, klik sekali lagi untuk mengubah teksnya. Return menyimpan, Escape membatalkan.
- Maksimal 2 baris. Pecah per frasa, bukan asal per jumlah kata.
- Cek ejaan: "di rumah" dipisah, "dilihat" disambung.
- Di video vertikal, jangan taruh teks di sepertiga bawah. Tombol aplikasi akan menutupinya.

**Sebelum export**
- [ ] Tonton sekali tanpa berhenti.
- [ ] Dengar sekali lewat speaker HP. Suara orang harus paling jelas.
- [ ] Tidak ada layar hitam atau gambar yang berkedip sekejap.
- [ ] Caption cocok dengan suara dan tidak menutupi wajah.
- [ ] Warna dan huruf konsisten.
