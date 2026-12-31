# Timeline epic

A multitrack timeline that works like CapCut.

**Ticket title:** `[Timeline] : Editing in the timeline`

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| epic | high | in progress | 2026-12-31 | 2027-01-15 |

## Stories

### [Timeline] : Display of tracks, thumbnails, and waveforms

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2026-12-31 | 2027-01-05 |

- [x] Video, text, and audio tracks show in different colors
- [x] Thumbnails and waveforms load without freezing the app
- [x] The playhead moves without redrawing all clips

### [Timeline] : Move, trim, and snap clips

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2026-12-31 | 2027-01-07 |

- [x] Clips can be moved between tracks and to a new track
- [x] Trim stops at the limits of the source and the neighboring clip
- [x] A snap line appears at clip edges and the playhead

### [Timeline] : Drag media from the library and Finder

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2026-12-31 | 2027-01-07 |

- [x] Files from the media panel and Finder land at the position you point to
- [x] Files that are not supported show a message

### [Timeline] : Test with 500 clips

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | medium | planned | 2027-01-11 | 2027-01-15 |

- [ ] Scroll and zoom are measured with Instruments on 500 clips
- [ ] The result and the machine used are recorded in docs/research

### [Timeline] : Movements that follow the hand

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2026-12-31 | 2026-12-31 |

The reasons and the first numbers are in the research notes of the maintainer (not in this repository).

- [x] A clip sticks to the pointer, its neighbors make room, and the main track does not move
- [x] The player shows the frame at the edge of the cut, also outside the part that is already used
- [x] The playhead stops briefly at a cut, and the view only moves when the user asks for it
- [ ] The snap distance and speed are tried on a trackpad and approved by the user
