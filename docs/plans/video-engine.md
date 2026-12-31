# Video Engine epic

Prove that the preview stays smooth, then use the same renderer for export.

**Ticket title:** `[Video Engine] : Preview and export`

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| epic | high | in progress | 2026-12-31 | 2027-01-20 |

## Stories

### [Video Engine] : Timeline preview with one renderer

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | urgent | done | 2026-12-31 | 2027-01-05 |

- [x] Video, images, and text from several tracks show in the right order
- [x] Clips with camera rotation show upright
- [x] The color of the preview and of the export is the same at the same frame

### [Video Engine] : Proof of a smooth preview while clips change in quick succession

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | urgent | planned | 2027-01-05 | 2027-01-08 |

- [ ] A script sends 5 changes in time per second to a timeline of 50 clips while the video plays
- [ ] The number of black frames and pauses is recorded from a screen recording
- [ ] The result decides whether a second player or a player of our own is needed

### [Video Engine] : Export with progress and a cancel button

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2026-12-31 | 2027-01-12 |

- [x] The MP4 file is made with the right duration and sound
- [x] Export can be canceled without damaging an old file
- [x] Missing media is named before the export starts

### [Video Engine] : Safeguard for an export that hangs

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | medium | done | 2027-01-12 | 2027-01-14 |

- [x] An export without progress for two minutes is stopped with a clear message
- [x] Editing stays possible during export

### [Video Engine] : Project frame rate of 24 and 25 fps

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-01-14 | 2027-01-20 |

- [x] A project can use 24, 25, or 30 fps
- [x] Preview and export use the frame rate of the project
- [x] Old projects still open with 30 fps
