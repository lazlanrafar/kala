# AI epic

Smart search, tags, and automation that all modules use.

**Ticket title:** `[AI] : Search, tags, and automation`

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| epic | medium | in progress | 2027-04-14 | 2027-04-30 |

Status: made, waiting for a test on real footage. Search by sentence already exists in the [Footage Library](footage-library.md), and the editor agent is in [Agent](agent.md). This epic only has what does not exist yet.

## Stories

### [AI] : Automatic tags from the contents of footage

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | medium | in progress | 2027-04-14 | 2027-04-23 |

- [x] Places, moods, and activities are suggested as tags
- [x] The user can accept or decline suggestions
- [x] No picture leaves the Mac without permission
- [ ] At least 8 out of 10 suggestions are accepted on real footage

First measurement: 80 free photos from the internet that were not used for tuning. The result was 82 suggestions on 55 photos, and about 74 were right according to one judge (90%). Loose photos are more varied than footage of one trip, so this number does not prove the target above yet. Repeat it with `KALA_PHOTOS` in `SuggestionTests.swift`.

### [AI] : Choose the first automation

| Type | Priority | Status | Start (estimate) | End (estimate) |
| --- | --- | --- | --- | --- |
| story | low | in progress | 2027-04-26 | 2027-04-30 |

- [ ] One repeating job is chosen together with the user (taken from the recommendation of the research, waiting for approval after it is tried)
- [x] Its scope and limits are recorded on this page

The choice is **intake**: tag suggestions and problem marks after a folder is scanned.

**What it does**

- Suggests at most five tags per file, from 46 Indonesian words that can be changed in KALA AI, Words.
- Marks files that are black, very blurred, or almost the same as another file.
- Collects everything in one list, on the KALA AI page. Tag suggestions can also be opened from the Footage panel. You can accept or decline per tag, per file, or for everything selected, and you can undo it.
- Runs by itself in the background, only on this Mac. It can be turned off in Overview or in the menu of the Footage panel.

**Its limits**

- A suggestion is not a tag, and search does not use it before it is accepted.
- No file is deleted or moved. A mark is only a hint, and cannot be hidden one by one yet.
- Feelings of people are not suggested.
- Many files get no suggestion. When all footage is alike, only the Vision labels can bring up a tag. The same goes for fewer than about 10 files.
- Names of places are not recognized, only kinds of places.
- Light blur and shake are not marked.
- When fewer than 8 out of 10 are accepted, raise the threshold or shorten the word list before adding features.
