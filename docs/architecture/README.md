# Arsitektur

Halaman ini menjelaskan bagian yang sudah ada di kode, dilihat pada 31 Desember 2026. Semuanya baru diuji dengan media buatan, belum dengan footage kamera asli.

## Bentuk

Mouse, menu, dan agent mengubah project lewat satu lapisan perintah. Perubahan itu lalu dibaca oleh preview, timeline, dan export.

```text
mouse, menu ----+
                +--> Editor (perintah, undo, autosave) --> Project --> preview, timeline, export
agent (MCP) ----+
```

## Stack

| Bagian | Teknologi | Status |
| --- | --- | --- |
| App | Swift, SwiftPM, macOS 26, tanpa library tambahan | Ada |
| Panel dan inspector | SwiftUI | Ada |
| Timeline | AppKit, satu `NSView` | Ada |
| Preview dan export | AVFoundation dengan compositor Core Image dan Metal | Ada |
| Kendali agent | Server MCP lokal di dalam app (`AgentServer`), dijalankan lewat Claude Code (`AgentSession`) | Ada |
| Cursor agent | Lapisan Core Animation di atas jendela (`AgentCursor`) | Ada |
| Pelacakan wajah | Vision (`FaceTrack`) | Ada |
| Mask orang (cutout) | Core Image `personSegmentation`, per frame | Ada |
| Transkrip dan caption | `whisper-cli` (`Transcriber`) | Ada |
| Warna | Kernel Metal 32-bit, konversi log kamera, LUT (`Color`) | Ada |
| Suara dan loudness | Audio tap, BS.1770 (`Loudness`) | Ada |
| Referensi | Analisis file atau jendela lewat ScreenCaptureKit (`Reference`, `ReferenceCapture`) | Ada |
| Indeks footage | SQLite dan EmbeddingGemma 2 lewat Core ML (`Footage*`) | Ada |
| File pendukung footage | File sendiri di `.kala`: satu baris teks dengan checksum, JSON, lalu vektor dan gambar kecil (`FootageSupport`) | Ada |
| Usulan tag | Vektor di indeks dan label Vision (`Suggestions`, `AIHome`) | Ada, belum diuji pada footage asli |
| Foto dan RAW | Core Image dengan `CIRAWFilter`, ImageIO untuk gambar kecil dan metadata (`Photo*`) | Ada |

Alasan pilihan ada di [keputusan](../decisions/README.md). Buktinya ada di `media_engine.md` dan `app_shell_ui_stack.md`, di folder `../research_notes/Video editor Mac ala itsdzee/`.

## Yang sudah ada

**Project** di `Sources/Kala/Model.swift` adalah seluruh dokumen sebagai satu nilai: media, track, rasio, dan magnet track utama. Fungsinya `place`, `move`, `trim`, `split`, `remove`, `setSpeed`, dan `update`. Fungsi itu tidak menyentuh layar atau file, jadi bisa diuji langsung.

**Editor** di `Sources/Kala/Editor.swift` adalah lapisan perintahnya:

- `edit` menjalankan satu perubahan yang bisa di-undo. Perubahan slider dengan kunci yang sama selama satu tekanan mouse menjadi satu langkah undo. Dari keyboard, batasnya satu detik.
- Undo dan redo menyimpan salinan project. Nama langkahnya dihitung dari beda dua project (`Project.changeName`), dan clip yang kembali langsung terpilih. Giliran agent yang sudah selesai di-undo sekaligus. Yang diubah pengguna di tengah giliran itu tetap ada.
- Playhead ikut bergeser bersama gambarnya kalau edit menggeser track utama (`Project.playhead`). Kalau gambar itu terhapus, nomor framenya tetap.
- Posisi playhead dan zoom terakhir tiap project disimpan di UserDefaults, bukan di file project.
- Import membaca video, audio, dan gambar, lalu melaporkan file yang tidak bisa dibuka.
- Autosave berjalan setengah detik setelah perubahan pertama yang belum tersimpan, jadi edit beruntun tidak menundanya. Versi lama disimpan di `.versions`. File yang tidak terbaca disimpan dengan nama lain, tidak ditimpa. Project yang hanya dilihat tidak ditulis ulang. Kalau simpan gagal saat app ditutup, app bertanya dulu.
- Hanya satu salinan app yang bisa memakai satu folder project, lewat `ProjectStore.claim`.
- Terminal (`TerminalLink`) memakai alat dan aturan yang sama dengan agent di panel, lewat server kedua dengan alamat dan kunci tetap. Mati sebagai bawaan. Kuncinya ada di file yang hanya bisa dibaca pengguna, dan Claude Code membacanya lewat `headersHelper`, jadi kunci tidak masuk ke perintah atau riwayat shell. Hanya satu agent yang bekerja dalam satu waktu. Giliran dari Terminal selesai setelah 20 detik tanpa panggilan.
- Export (`Exporter`) berjalan di belakang dengan salinan project saat dimulai. Edit sesudahnya, atau menutup project, tidak mengubah hasilnya. Keluar dari app bertanya dulu. Hanya satu export dalam satu waktu.
- Sampul project memakai gambar yang cukup terang di 10%, 25%, 50%, 75%, atau awal video (`ProjectStore.refreshCover`).

**Alat potong**

- Transisi (`Transitions.swift`) disimpan di clip yang masuk. Letaknya setengah sebelum dan setengah sesudah cut, dan tidak menggeser clip. Dua gambar dipasang di dua track komposisi (`Track.lanes`). Kalau file habis, frame pertama atau terakhirnya ditahan. Dengan `Transition.sound` suaranya juga melebur, memakai suara di luar cut. Bawaannya mati, karena kata yang sudah dipotong bisa terdengar lagi.
- Freeze adalah clip video biasa dengan `frozen`. Ia menampilkan satu frame dan tidak bersuara.
- Reverse (`Reverse.swift`) menulis file baru yang diputar mundur ke folder `reversed`, karena macOS tidak bisa memutar mundur di dalam komposisi. Reverse lagi memakai file aslinya.
- Clean Voice (`VoiceCleaner.swift`, `Clip.cleanVoice`) memisahkan suara orang dari suara di sekitarnya dengan `AUSoundIsolation`. Hasilnya dua file di `Caches/Kala/voice`: suara orang, dan sisanya. Keduanya diputar bersama, dan kekuatannya hanya volume sisa itu, jadi slider tidak membuat file baru. Suara asli tidak dicampur dengan suara bersih, karena macOS meregangkan keduanya secara berbeda pada kecepatan lain dan suaranya jadi saling menghapus. Selalu seluruh file yang diproses, jadi trim dan split tidak mengulangnya. Selama belum siap, suara asli yang terdengar. Export menunggu, atau gagal dengan pesan. Ducking dan loudness memakai suara yang terdengar.
- File olahan (`Copies.swift`) dipakai Reverse dan Clean Voice. Nama filenya dihitung dari isi file asal, bagian yang dipakai, pengaturan, dan versi prosesnya, jadi hasil lama yang tidak cocok tidak pernah terpakai. Pekerjaan berjalan satu per satu, ditulis ke nama sementara dulu, dan bisa dibatalkan.
- Crop dihitung sebagai bagian dari gambar. Yang tersisa dipaskan lagi ke kanvas.
- Adjustment layer adalah clip tanpa gambar. Warna, filter, dan efeknya mengenai semua gambar di bawahnya, bukan teks.
- Keyframe (`Clip.keys`) menggantikan nilai clip dan `motion` selama ada. Waktunya dihitung dari awal clip dalam detik, dan ikut bergeser saat clip dipotong. Mengubah clip di player atau inspector menulis ke keyframe di playhead (`Clip.change`).
- Keyframe warna (`Clip.colorKeys`) terpisah dari keyframe posisi, jadi warna pada clip yang bergerak tetap berlaku untuk seluruh clip. LUT tidak bisa dicampur, jadi semua keyframe satu clip memakai LUT yang sama.
- Waktu kata caption (`Clip.wordTimes`) berasal dari Whisper: detik mulai tiap kata sejak awal clip, lalu akhir kata terakhir. Bentuknya sama dengan keyframe, jadi ikut bergeser saat trim dan split, dan berubah bersama kecepatan. Setelah teks diedit, `Project.settle` mempertahankan waktu kata yang tetap ada dan membagi sisanya untuk kata baru. Judul dan SRT impor tidak punya waktu kata, jadi dibagi rata.
- Warna kata yang sedang diucapkan (`TextStyle.highlight`) mati sebagai bawaan. Warnanya bertahan sampai kata berikutnya mulai, supaya jeda pendek tidak berkedip. Tiap keadaan digambar sekali dan disimpan di cache.
- Sudut membulat (`Clip.corners`) dihitung dari sisi pendek gambar setelah crop. Split screen hanya mengisi crop, ukuran, dan posisi, jadi hasilnya bisa diubah seperti clip biasa.
- Rekam suara (`VoiceRecorder.swift`) mulai dari playhead dan menyimpan ke folder `recordings`. Video dibisukan selama merekam.

**Ketukan musik** (`Beats.swift`) tampil sebagai garis kecil di clip suara setelah dinyalakan lewat menu clip atau inspector. Waktunya diukur `MediaAnalysis` di belakang dan disimpan di cache analisis. Project hanya menyimpan setelannya di `Clip.beats`: tampil atau tidak, tempo setengah atau dua kali, dan geseran dalam detik sumber. Karena itu garisnya tetap benar setelah trim, split, dan perubahan kecepatan. Saat zoom jauh, hanya tiap ketukan kedua, keempat, dan seterusnya yang digambar, dan clip hanya menempel ke ketukan yang digambar. Pada jarak yang sama, tepi clip, marker, dan playhead menang.

**Indeks footage** (`FootageStore.swift`) mencatat nama model pencarian di setiap file. Saat model berganti, momen, gambar kecil, ucapan, dan tag tetap ada, juga milik drive yang dilepas. File lama dibaca ulang setelah file baru. Sampai saat itu, file lama ditemukan lewat nama, tag, dan ucapan, tidak lewat isi gambarnya, karena vektor dari dua model tidak bisa dibandingkan. File yang gagal dibaca ulang tetap bisa dicari dengan cara yang sama.

**Pencarian footage** punya tiga tambahan:

- **Find Similar** memakai vektor momen yang dipilih sebagai pengganti kata. Momen itu sendiri, momen di sebelahnya, dan salinan filenya tidak ikut tampil. Pilihan ini tidak disimpan di koleksi.
- **Exclude** menurunkan momen yang gambarnya cocok dengan kata terlarang, dan membuang momen yang nama, tag, atau ucapannya memuat kata itu secara utuh. Bobotnya (`push`) masih tebakan, belum disetel dengan footage asli.
- **Copies** membaca hash, yaitu ukuran dan tiga bagian file. Hash yang sama adalah tanda kuat, bukan bukti. File tanpa hash, atau yang ukurannya sama dengan file belum terbaca di drive lain, dianggap belum diketahui.

**Usulan tag** (`Suggestions.swift`, halaman dan daftarnya di `AIHome.swift`) dibuat setelah semua file selesai dibaca, di pekerjaan latar yang sama dengan pembacaan. Jadi ia ikut menunggu saat export, playback, dan Low Power Mode, dan berhenti saat pembacaan dijeda. Bahannya hanya isi indeks, jadi drive tidak perlu tersambung.

- Setiap kata di daftar punya satu vektor, dari tag dan padanan Inggrisnya sekaligus. Yang dihitung adalah seberapa jauh sebuah file menonjol dari file lain (minimal 2,7 simpangan baku), bukan kemiripan mentahnya. Label Vision pada gambar kecil adalah suara kedua: kalau setuju, syaratnya turun. Tag harus berlaku untuk sepertiga momen klip. Paling banyak lima per file.
- Tabel `look`, `suggestion`, dan `flaw` bisa dihitung ulang kapan saja dan tidak ikut ke file `.kala`. Keputusan pengguna ada di `tag` dan `declined`. Penolakan berlaku walau file dibaca ulang atau daftar kata berubah. Keputusan juga berlaku untuk salinan dengan hash yang sama. Tag yang dilepas dengan tangan tidak diusulkan lagi.
- Pencarian tidak membaca tabel usulan. Hasil dihitung ulang kalau file, model, atau daftar kata berubah. Daftar kata disimpan di tabel `setting`.
- Tanda hitam dan buram dihitung dari gambar kecil 288 piksel, jadi hanya buram berat yang ketahuan. Tanda kembar berasal dari `duplicates()`. Salinan di drive lain tidak ditandai, karena biasanya itu backup.

Versi model dicatat di `version.txt` di folder model. Folder tanpa catatan itu dianggap versi `embeddinggemma-2 v6.0.2 512`. Saat versi baru dipasang, folder lama digeser ke nama lain dan tidak dihapus.

**File pendukung** (`FootageSupport.swift`) membawa isi indeks ke Mac lain lewat drive. Letaknya di folder `.kala`, di dalam folder footage.

| File | Isi |
| --- | --- |
| `C0001.MP4.kala` | Semua yang ditemukan di satu video atau suara |
| `photos.kala` | Hal yang sama untuk semua foto di folder itu |
| `user-<id Mac>.kala` | Tag, tag yang ditolak, dan momen Keep atau Not This, dari satu Mac |

- Yang dicari tetap indeks di Mac. Scan mengisi indeks dari `.kala` kalau nama, ukuran, dan tanggalnya cocok, tanpa membuka footage. Kalau hanya ukurannya yang cocok, hash yang menentukan. Karena itu file yang berganti nama di folder yang sama tetap dikenali.
- File ditulis di latar belakang setelah footage dibaca, dan untuk isi indeks lama pada scan berikutnya. Penulisannya ke nama sementara dulu, lalu diganti nama, jadi drive yang dicabut meninggalkan file lama yang utuh.
- Perubahan tag dan tanda momen dicatat dengan waktunya di tabel `change`, lewat trigger SQLite. Saat digabung, perubahan terakhir yang berlaku, termasuk penghapusan. Kode yang menulis ke `tag`, `declined`, atau `mark` tidak perlu melakukan apa pun.
- File yang rusak dilewati, disebutkan, lalu ditulis ulang. Format yang lebih baru tidak disentuh. Naikkan `FootageSupport.reading` kalau model atau ukuran gambar kecil berubah, dan `format` hanya kalau versi lama akan salah membacanya.
- Tidak ditulis di folder kartu kamera, di drive yang hanya bisa dibaca, dan di folder yang setelannya dimatikan. Keadaannya tampil di bawah nama folder.
- Tidy memindahkan file pendukung bersama footage. Menghapus folder dari library tidak menghapus `.kala`.
- Diukur dengan data buatan: 1.800 momen (sekitar satu jam yang padat) 28 MB, 1.000 foto 16 MB. Semuanya ditulis di bawah 1 detik dan dibaca di Mac lain dalam 2 sampai 5 detik.

**Halaman Archive** (`ArchiveHome.swift`) adalah `FootagePanel` tanpa editor: tidak ada tombol ke timeline, daftar foldernya lebih lengkap, dan momen dibuka di tampilan besar.

**Merapikan file raw** (`Tidy.swift`) memindahkan dan mengganti nama file asli, hanya setelah pengguna menekan tombol di daftar rencananya. Agent hanya bisa mengusulkan. File tidak pernah disalin, dihapus, atau ditimpa. Setiap langkah dicatat di `footage/tidied.json` sebelum dimulai, jadi bisa dibatalkan, dan project lain menemukan filenya lagi lewat Find Files.

**Gambar yang diolah** (`PictureWork.swift`) menggantikan gambar asli sebuah clip, misalnya untuk peredam noise dan slow motion halus. Yang diolah hanya bagian yang dipakai clip, dibulatkan ke detik penuh, jadi trim kecil dan split tidak perlu diolah ulang. Setiap frame tetap di waktu yang sama dengan aslinya. Hasilnya disimpan di `Caches/Kala/picture`. Sampai selesai, gambar asli yang tampil, dan export menunggu. Setiap langkah adalah satu `PictureStep`, dan mulai baru di setiap pergantian shot.

**Peredam noise** (`Denoise.swift`) memakai filter temporal VideoToolbox pada gambar file, sebelum warna. Setiap frame dibandingkan dengan satu frame sebelum dan dua frame sesudahnya di shot yang sama. Low, Medium, dan High adalah kekuatan 0,1, 0,7, dan 1. Pada pola gelap buatan, noise turun sekitar sepertiga, lebih dari setengah, dan dua pertiga. Di atas Low, benda bergerak yang seredup noise meninggalkan bayangan tipis. Filter hanya menerima buffer terkompresi, jadi frame disalin ke sana tanpa tag. Dengan tag posisi chroma, `VTPixelTransferSession` menggeser warna setengah piksel. Ukuran gambar harus antara 160 x 64 dan 16384 x 8192.

**Slow motion halus** (`SlowMotion.swift`, `Clip.smooth`) membuat frame baru dengan `VTFrameProcessor` saat clip punya lebih sedikit frame asli daripada yang dibutuhkan project. Ini juga berlaku pada kecepatan normal, misalnya 24 fps di project 30. Frame baru hanya dibuat di waktu yang benar-benar tampil (`Moments`), paling banyak sekitar 11 per frame asli, supaya memori terbatas dan 4K tetap bisa diputar. Pada kecepatan seperti 0,3x atau 0,9x waktu itu bergantung pada awal clip, jadi trim di awal bisa meminta file baru. Tidak ada frame baru di pergantian shot, di antara dua frame yang sama, atau di jeda lebih dari 0,15 detik. Warna dikonversi dengan Metal sendiri, karena konversi VideoToolbox memotong nilai di atas putih dan menggeser warna di tepi. Untuk ukuran gambar baru, macOS menyiapkan modelnya dulu selama beberapa detik.

**KALA Photo** terpisah dari project video, tetapi memakai mesin warna, wheel, look, LUT, dan bingkai crop yang sama.

- `PhotoDesk` adalah lapisan perintahnya: folder, pilihan, rating, edit, undo, autosave, dan export. Mouse, tombol, dan menu Edit semuanya lewat sana. Undo hanya berlaku selama folder itu terbuka.
- `PhotoStore` menyimpan rating dan edit di `photos/sheets` di folder data app, satu file JSON berversi per folder foto. Foto asli hanya dibaca. File dikenali dari nama dan ukurannya. File yang pindah folder dikenali dari isinya (`FootageIndexer.hash`), jadi salinan foto juga membawa edit yang sama. Data yang rusak disimpan dengan nama lain, dan data dari versi Kala yang lebih baru tidak disentuh.
- `PhotoFile` memproses foto dalam cahaya linear. Exposure, white balance, ketajaman, dan noise RAW diatur pada data sensor. Highlight, shadow, kontras, dan warna bekerja pada nilai kode sRGB, sama seperti foto di timeline. Karena itu look yang sama pada gambar yang sama memberi angka yang sama di Photo dan Studio, tanpa konversi ke gamma 2.4.
- Versi mesin RAW disimpan bersama setiap edit, supaya update macOS tidak mengubah foto yang sudah selesai. Kalau versinya tidak ada lagi, foto itu diberi keterangan.
- `PhotoStage` hanya menggambar permintaan terakhir pada ukuran layar, dengan satu foto terbuka dalam satu waktu. Setiap foto memakai `CIContext` sendiri, karena context menahan memori file RAW besar walaupun cache-nya dikosongkan. Memori dilepas saat halaman ditutup.
- Export membawa tanggal, kamera, lensa, penulis, dan kata kunci. Lokasi hanya ikut kalau diminta. File yang sudah ada tidak pernah ditimpa.

File hasil Reverse yang tidak dipakai project atau versi mana pun dipindah ke Trash saat app dibuka, setelah 30 hari atau lebih cepat kalau foldernya di atas 10 GB (`ProjectStore.sweep`). Hasil Clean Voice yang 30 hari tidak dipakai, atau yang tertua di atas 10 GB, langsung dihapus karena bisa dibuat lagi.

## Aturan antar bagian

1. Tidak ada UI yang mengubah `Project` secara langsung. Semua lewat `Editor`.
2. Klip di satu track tidak pernah bertumpuk. Track yang dikunci tidak berubah.
3. Perubahan visual tidak menyusun ulang komposisi video. Perubahan waktu menyusunnya ulang di latar belakang.
4. Decode, thumbnail, dan indeks tidak berjalan di main thread.
5. Membaca timeline tidak boleh menghentikan playback.

## Agent

- Agent memanggil fungsi `Editor` yang sama dengan mouse, lewat perintah yang divalidasi.
- Setiap perintah mencatat pembuat dan giliran, supaya hasil satu giliran bisa dibatalkan tanpa menghapus edit pengguna.
- Cursor menyimpan targetnya, misalnya klip dan waktu, bukan posisi piksel.
- Gambar hanya keluar dari Mac lewat hasil alat agent, dan semuanya melewati satu pemeriksaan di `AgentTools.call`, dari panel maupun Terminal. Izinnya disimpan per project (`Project.agentPictures`): belum ditanya, boleh, atau tidak. Saat belum ditanya, panel Agent bertanya dan alat menunggu paling lama dua menit. Tanpa izin, agent hanya menerima teks. Gambar video referensi mengikuti izin yang sama. Undo dan versi lama tidak mengubah izin ini.

Rinciannya ada di `agentic_editing.md` di folder riset yang sama.

## Batas saat ini

- Izin gambar berlaku untuk alat Kala. Claude Code di Terminal punya izin baca file sendiri, dan itu diatur di sana. Gambar yang sudah terkirim tetap ada di percakapan yang sedang berjalan setelah izin dicabut.
- File pendukung baru diuji di APFS dan image exFAT, belum dengan drive fisik yang dicabut, drive jaringan, atau Mac kedua. Drive jaringan dan pencabutan kabel bisa berperilaku lain.
- File pendukung dari footage yang sudah dihapus tetap ada di `.kala`. Footage yang dipindah ke folder lain di luar Kala baru membawa datanya setelah Mac yang mengenalnya melakukan scan.
- Merapikan file hanya memindahkan di drive yang sama. Folder yang kosong setelahnya tidak dihapus.
- Warna belum dibandingkan dengan DaVinci Resolve asli.
- Kekuatan efek belum bisa diberi keyframe.
- Cutout hanya mengenali orang, bukan benda.
- Ketukan dihitung sebagai tempo tetap untuk seluruh file. Musik yang temponya berubah akan meleset.
- Clean Voice baru diuji dengan suara buatan, belum dengan angin dan lalu lintas asli. Agent belum bisa memakainya.
- Photo diuji dengan file RAW publik dari enam kamera, belum dengan kamera pengguna. LUT membatasi warna di luar sRGB, dan gain map HDR dari iPhone tidak ikut diexport.
- Efek dan flash mulai lagi dari awal di potongan kanan setelah split. Gerakan clip tidak.
