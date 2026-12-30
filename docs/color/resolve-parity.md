# Cek warna dengan DaVinci Resolve

Goenting belum dibandingkan langsung dengan Resolve. Langkah ini untuk mengeceknya sendiri.

1. Buat chart 8 patch abu-abu:

```sh
ffmpeg -f lavfi -i "color=black:s=1920x1080:r=24:d=5,format=yuv422p10le,geq=lum='st(0,floor(X/240));64*eq(ld(0),0)+95*eq(ld(0),1)+285*eq(ld(0),2)+420*eq(ld(0),3)+502*eq(ld(0),4)+598*eq(ld(0),5)+700*eq(ld(0),6)+940*eq(ld(0),7)':cb=512:cr=512" -c:v prores_ks -profile:v 3 -color_primaries bt709 -color_trc bt709 -colorspace bt709 parity.mov
```

2. Di Resolve pakai DaVinci YRGB, timeline Rec.709 Gamma 2.4, dan data level clip Auto.
3. Ekspor dari kedua app dalam 10-bit, lalu baca nilai luma 10-bit tiap patch dari kedua file.

| Setelan | 64 | 95 | 285 | 420 | 502 | 598 | 700 | 940 |
|---|---|---|---|---|---|---|---|---|
| Tanpa grade | 64 | 95 | 285 | 420 | 502 | 598 | 700 | 940 |
| Gain master 0.80 | 64 | 89 | 241 | 349 | 414 | 491 | 573 | 765 |
| Input S-Log3 / S-Gamut3.Cine di Goenting | 64 | 64 | 282 | 486 | 671 | 853 | 911 | 940 |
| Color Space Transform ke Rec.709 Gamma 2.4, tone mapping None (dihitung dari rumus) | 64 | 64 | 282 | 486 | 671 | 940 | 940 | 940 |

Di atas 671 hasilnya memang berbeda, karena Goenting meredam highlight. Untuk LUT, pasang file .cube yang sama di kedua app; interpolasi di Resolve harus Tetrahedral.

## Kenapa preview bisa terlihat beda

File ekspor bertanda 1-1-1. Preview Goenting dan QuickTime memakai pembacaan macOS, sekitar gamma 1.96. Monitor referensi memakai gamma 2.4, jadi bayangan di sana lebih gelap. Resolve menawarkan "Rec.709-A" untuk menyesuaikan tampilan di Mac. Goenting tidak mengubah nilai warna untuk menutupi perbedaan ini, jadi bandingkan angkanya, bukan tampilan dua jendela.
