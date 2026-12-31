# Photo epic

Photo editing and RAW processing inside Kala.

**Ticket title:** `[Photo] : Photo editing and RAW processing`

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| epic | low | in progress | 2027-05-03 | 2027-05-07 |

Status: the first release was made on January 1, 2027, earlier than estimated. The user's camera is not known yet, so public RAW files were used.

## Stories

### [Photo] : First release of the photo and RAW editor

| Type | Priority | Status | Start | End (estimate) |
| --- | --- | --- | --- | --- |
| story | low | in progress | 2027-01-01 | 2027-05-07 |

- [x] A folder is opened with a button or by dragging it, including the contents of its subfolders. The last folder can be opened again
- [x] A grid of small pictures, a large view with a strip of photos, arrow keys, and full size
- [x] Pick, reject, and stars, with a filter
- [x] Exposure, contrast, highlights, shadows, white balance, sharpness, and noise, for RAW, JPEG, HEIC, PNG, and TIFF
- [x] Looks, wheels, and LUTs from Studio, and the color of a clip that was copied in Studio
- [x] Crop with ratios, and straighten
- [x] Before, copy and paste settings (white balance and crop are optional), undo, and autosave
- [x] Export of the selection to JPEG, HEIC, or TIFF with the longest side, the quality, and sRGB or Display P3 color
- [ ] Tested with 10 to 20 original files from the user's camera and phone

The keys: arrows change the photo, Enter or Space opens and closes a photo, P pick, X reject, U clear the mark, 1 to 5 stars, 0 clear the stars, B before, C crop, Z full size, and Esc back.

## Not in the first release

| Subject | Plan |
| --- | --- |
| Curves and HSL per color | Release 2, for photo and video together. The look of old projects must not change |
| Subject mask, gradient, and brush | Release 2 |
| A still from a video to Photo, presets, histogram | Release 2 |
| White balance picker from a point in the photo, rotate 90 degrees, lens correction | Not scheduled yet. Lens correction follows the default of macOS |
| RAW 9 | After the move to macOS 27 |
| An agent that edits photos, and suggestions for the best photos | After release 2 |
| Ratings to XMP, and edits in the `.kala` folder | The format is already one file per folder, so it can be moved later |
| Catalog, object removal, LibRaw, HDR export | Not planned |
