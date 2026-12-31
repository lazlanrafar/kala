# Decisions and open questions

This page records the choices that were made, the reasons for them, and what still waits for an answer.

## Decisions

| No | Decision | Reason | Consequence |
| --- | --- | --- | --- |
| 1 | Build from scratch, not a fork of Palmier Pro | Requested by the maintainer: an editor UI of our own that is exactly like CapCut | All basic features are made here. The Palmier code has a GPLv3 license and is not copied |
| 2 | Native Swift with SwiftUI and AppKit | The lightest in the measurements that were found, and video frames do not have to be sent to a webview | Mac only |
| 3 | AVFoundation with one compositor of our own | The least code, and one renderer serves both preview and export | Changes in time during playback have to be proven first |
| 4 | One command layer for mouse and agent | Rules, undo, and validation are written only once | The UI must not change the project directly |
| 5 | The app draws the agent cursor | The user's mouse stays free | The cursor position has to be calculated from the target of the command |
| 6 | Semantic search, not full RAG | What is needed is a moment in a video, not an answer in text | The agent uses this search as a tool |
| 7 | The layout follows CapCut, without its logo and assets | A known way of working, without using someone else's brand | Icons use SF Symbols |
| 8 | Keep the plan local for now (replaced by decision 11) | Requested by the maintainer: Boekti is not initialized now | There are no ticket numbers yet |
| 9 | The app name changes from Goenting to Kala | Chosen by the maintainer, 2026-12-31 | The data folder, the bundle ID, and the MCP server name change too. `run.sh` moves the old data only once |
| 10 | Kala is planned to become a creative media platform with four modules | Chosen by the maintainer, 2026-12-31 | The modules are in [Product requirements](../product/README.md#modules). The video editor becomes KALA Studio |
| 11 | The plan moves to Boekti with the key `KALA` | Chosen by the maintainer, 2026-12-31. The key cannot be changed | The status of the work is seen in Boekti |
| 12 | The support files of Archive are stored in a `.kala` folder inside the footage folder | They move along with the drive, so another Mac does not have to scan again | Kala needs write permission for the drive. The contents of the original footage stay unchanged |
| 13 | Pictures for the agent are off from the start, and permission is asked once per project | Requested by the maintainer on 2027-01-01, following this suggestion. Pictures that the agent sees are sent to Anthropic | Without permission the agent works with text and numbers only, also for a reference video. The permission is stored in the project and can be changed in the Agent panel |
| 14 | Every folder that directly contains footage has its own `.kala`. Machine data and user data are separate, and each Mac only writes its own user file | Copying one subfolder still brings its data along. Tags cannot be made again, and two Macs never overwrite the same file | All user files are merged per tag and per moment, and the latest one counts. Camera card folders are not written to |
| 15 | Keep and Not This apply to every search. Not This moves a moment down to the end; it does not remove it | A moment that is wrong for one search can be right for another | There is no separate judgment per sentence. The Marked filter shows both |
| 16 | Exports are recorded on this Mac, outside the project file | A card can say whether a video is finished, and an export does not count as an edit | Projects from before the record and exports from another Mac have no state. A damaged record starts again |
| 17 | Closing a project goes back to the page it was opened from | Whoever continues from Home wants to be on Home again, not in Studio | The button in the editor carries the name of that page |
| 18 | Kala has three themes: Dark, Light and Match System. Dark is the default | Pictures and colour are easier to judge on a dark ground, and the app always was dark. A light one is easier to read in a bright room | Every new colour needs a value for both themes. The player, scopes and crop view stay dark in both |

The evidence for decisions 1 to 6 is in the research notes of the maintainer (not in this repository).

## Open questions

| Question | Suggestion |
| --- | --- |
| Which cameras are used? | A list of models is needed, so that log conversion and metadata are right |
