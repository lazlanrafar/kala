# Footage Library epic

Find footage with an ordinary sentence and tidy it safely.

**Ticket title:** `[Footage Library] : Search and tidy footage`

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| epic | medium | in progress | 2027-01-18 | 2027-03-12 |

## Stories

### [Footage Library] : Proof of search on real footage

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | planned | 2027-01-18 | 2027-01-25 |

- [ ] 40 to 50 sentences in Indonesian are tested on about 5 hours of footage
- [ ] EmbeddingGemma 2 and SigLIP 2 are compared on the same sentences
- [ ] The results for "senang di pantai" (happy at the beach) are recorded separately for place and emotion

### [Footage Library] : Local folder index

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-01-26 | 2027-02-05 |

- [x] Folders are indexed in the background and can continue after a stop
- [x] The index and thumbnails are stored on the Mac
- [x] Original files do not change

### [Footage Library] : Search box and search tool for the agent

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | done | 2027-02-04 | 2027-02-12 |

- [x] Results point to a time range and can be dragged to the timeline
- [x] The agent uses the same search

### [Footage Library] : Recognition of external storage

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | high | in progress | 2027-02-10 | 2027-02-18 |

- [x] Search works while a drive is disconnected and names the drive that is needed
- [ ] A drive is recognized again after a rename, tested on exFAT and APFS

### [Footage Library] : Second rating of results by emotion

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | medium | planned | 2027-02-17 | 2027-02-24 |

- [ ] The top 12 to 24 results are rated again
- [ ] No picture leaves the Mac without permission

### [Footage Library] : Tags and smart collections

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | medium | done | 2027-02-22 | 2027-03-01 |

- [x] Footage can be grouped without moving files
- [x] A camera card folder is treated as one package

### [Footage Library] : Moving files through an approved plan

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | low | in progress | 2027-03-01 | 2027-03-12 |

- [x] The plan shows every change before it runs
- [ ] Between drives: copy, check the checksum, then ask permission before the old file goes to the Trash
- [x] A move that was interrupted can be continued or undone
- [ ] There is a warning that projects in other editors can lose their files
