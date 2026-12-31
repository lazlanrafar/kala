# Color check with DaVinci Resolve

Kala has not been compared directly with Resolve yet. With these steps you can check it yourself.

1. Make a chart with 8 gray patches:

```sh
ffmpeg -f lavfi -i "color=black:s=1920x1080:r=24:d=5,format=yuv422p10le,geq=lum='st(0,floor(X/240));64*eq(ld(0),0)+95*eq(ld(0),1)+285*eq(ld(0),2)+420*eq(ld(0),3)+502*eq(ld(0),4)+598*eq(ld(0),5)+700*eq(ld(0),6)+940*eq(ld(0),7)':cb=512:cr=512" -c:v prores_ks -profile:v 3 -color_primaries bt709 -color_trc bt709 -colorspace bt709 parity.mov
```

2. In Resolve, use DaVinci YRGB, a Rec.709 Gamma 2.4 timeline, and clip data levels on Auto.
3. Export from both apps in 10-bit, then read the 10-bit luma value of each patch from both files.

| Setting | 64 | 95 | 285 | 420 | 502 | 598 | 700 | 940 |
|---|---|---|---|---|---|---|---|---|
| No grade | 64 | 95 | 285 | 420 | 502 | 598 | 700 | 940 |
| Gain master 0.80 | 64 | 89 | 241 | 349 | 414 | 491 | 573 | 765 |
| Input S-Log3 / S-Gamut3.Cine in Kala | 64 | 64 | 282 | 486 | 671 | 853 | 911 | 940 |
| Color Space Transform to Rec.709 Gamma 2.4, tone mapping None (calculated from the formula) | 64 | 64 | 282 | 486 | 671 | 940 | 940 | 940 |

Above 671 the results do differ, because Kala softens highlights. For LUTs, load the same .cube file in both apps; the interpolation in Resolve must be Tetrahedral.

## Why the preview can look different

The exported file is tagged 1-1-1. The preview of Kala and QuickTime use the reading of macOS, about gamma 1.96. A reference monitor uses gamma 2.4, so shadows are darker there. Resolve offers "Rec.709-A" to match the display on a Mac. Kala does not change color values to hide this difference, so compare the numbers, not the look of the two windows.
