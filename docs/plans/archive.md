# Archive epic

A folder scan makes Kala support files, so that the AI can search footage without opening the videos again.

**Ticket title:** `[Archive] : Support files for AI search`

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| epic | high | in progress | 2027-03-15 | 2027-04-13 |

This epic continues the [Footage Library](footage-library.md), which already indexes folders into one database on the Mac. New are the support files in the `.kala` folder, inside the footage folder ([decision 12](../decisions/README.md#decisions)).

## Stories

### [Archive] : Format of the support files

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-03-15 | 2027-03-19 |

- [x] The contents are enough for search: moments, small pictures, speech, smiles and laughter, and tags
- [x] There is a format version and a marker of the footage, so that a stale file is noticed
- [x] A drive that cannot be written to is named, and the index on the Mac is still used

### [Archive] : Make support files when a folder is scanned

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-03-22 | 2027-04-02 |

- [x] Every video and sound gets a support file, and photos share one file per folder. Camera card folders are not written to
- [x] A scan that was interrupted can be continued, and only new or changed footage is scanned again
- [x] The contents of the original footage do not change

### [Archive] : Search uses the support files

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | in progress | 2027-04-05 | 2027-04-13 |

- [ ] "sedih di pantai" (sad at the beach) finds matching moments, tested on real footage
- [x] A folder that already has support files can be searched without a new scan
- [x] A damaged support file is skipped, named, and then made again

### [Archive] : Archive page and moment marks

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | medium | done | 2027-01-01 | 2027-01-01 |

- [x] The footage library has its own page without an open project
- [x] The state of every folder and drive is visible, including support files that are damaged or cannot be written
- [x] Moments can be marked Keep or Not This, and filtered

## Not tested yet

- A physical drive that is pulled out, a network drive, and a real second Mac
- The size of the small pictures and the model on real footage. When they change, the support files are written again
