# Style Effects epic

The typical effects of the reference channel, starting with a test on real footage.

**Ticket title:** `[Style Effects] : Handwritten vlog style`

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| epic | medium | in progress | 2027-01-13 | 2027-02-26 |

## Stories

### [Style Effects] : Proof of face tracking on real clips

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | planned | 2027-01-13 | 2027-01-15 |

- [ ] Five real clips are tested: dark, turned sideways, covered by a hand, two people, long hair
- [ ] The processing time on this Mac and the missed frames are recorded

### [Style Effects] : Handwritten text that appears word by word

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | in progress | 2027-01-18 | 2027-01-25 |

- [x] A font with the SIL Open Font License is included together with its license
- [x] Words appear one by one
- [ ] Left and right text can be added at the same time

### [Style Effects] : Log conversion and LUT per clip

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-01-25 | 2027-02-03 |

- [x] Each clip is marked as Rec.709 or a type of log
- [x] A .cube file can be loaded, a damaged file is refused with a message
- [x] Dark grades are processed in 10-bit

### [Style Effects] : Face scribble that follows the movement

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-02-01 | 2027-02-12 |

- [x] Three scribble drawings take turns about 5.5 times per second
- [x] The scribble follows the face in every frame
- [x] The position can be corrected with manual keyframes

### [Style Effects] : Rounded frame, split screen, and mask

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | medium | done | 2027-02-10 | 2027-02-17 |

- [x] A rounded frame, a screen split in two, and a round mask are available
- [x] Preview and export are the same

### [Style Effects] : Cutout of a person on black

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | medium | planned | 2027-02-16 | 2027-02-26 |

- [ ] The mask is calculated once per clip range and stored
- [ ] The result is judged as a video, not as a still picture
