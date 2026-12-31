# Product requirements

Kala is planned to become a creative media platform on the Mac. What exists now is a video editor that looks and works like CapCut, with an agent that edits along with you, live.

## Modules

| Module | Function | Status on January 1, 2027 | Plan |
| --- | --- | --- | --- |
| KALA Studio | Video editing | Exists | [Video Engine](../plans/video-engine.md), [Timeline](../plans/timeline.md), [Editor UI](../plans/editor-ui.md), [Agent](../plans/agent.md), [Style Effects](../plans/style-effects.md) |
| KALA Photo | Photo editing and RAW processing | First release: cull, develop, color, crop, copy settings, export | [Photo](../plans/photo.md) |
| KALA Archive | Media library and asset management | Partial: search, tags, collections, duplicates, and support files | [Footage Library](../plans/footage-library.md), [Archive](../plans/archive.md) |
| KALA AI | Smart search, tags, and automation | Partial: search by sentence, tag suggestions after a scan, and the editor agent | [AI](../plans/ai.md) |

You switch modules in the sidebar. Home shows recent work from all modules in one list, what waits for a decision, and ways to begin. Without any work, three large cards help to start. The more work there is, the smaller they get. Files can be dropped anywhere on Home: videos and sounds become a video, and for photos and folders Kala asks where they belong. All video projects are listed in Studio. Archive shows the footage library without an open project. Guide lists what Kala can do, by what one wants to do.

## Problems

- Cinematic video essays need many short cuts. In the reference channel, one shot lasts about 1.5 seconds on average.
- Finding the right moment in raw footage takes time, more so when the files are spread over external storage.
- An agent that edits out of sight is hard to supervise and hard to stop.

## Goals

1. Edit one complete video, from import to export, with a way of working already known from CapCut.
2. See the agent work: its cursor moves in the timeline, and its result can be undone.
3. Produce a handwritten vlog style, with scribbled text and warm color, without switching apps.
4. Find footage with an ordinary sentence, for example "senang di pantai" (happy at the beach).

## Users

People who film, edit and publish on their own. So far the app has been built for and tried on one M4 Mac with 24 GB and macOS 26.5. Others can build it from source; there is no ready-made download yet.

## Requirements

| ID | Requirement | Priority |
| --- | --- | --- |
| REQ-1 | A layout like CapCut desktop: media, player, inspector, and timeline | P0 |
| REQ-2 | Import video, audio, and images, then place them in the timeline | P0 |
| REQ-3 | Cut, move, trim, delete, change speed, undo, and redo | P0 |
| REQ-4 | Smooth preview, and an export that matches the preview | P0 |
| REQ-5 | Projects save automatically, and a damaged file is not overwritten | P0 |
| REQ-6 | The agent edits the same timeline live | P0 |
| REQ-7 | The agent cursor is visible and does not move the user's mouse | P0 |
| REQ-8 | The user's edit always wins, and the result of one agent turn can be undone | P0 |
| REQ-9 | Handwritten text, several color styles, and wide ratios | P1 |
| REQ-10 | A scribble that covers a face and follows its movement, with manual correction | P1 |
| REQ-11 | Subject cutout on a black background | P2 |
| REQ-12 | Find footage with sentences in Indonesian | P1 |
| REQ-13 | Search keeps working while external storage is disconnected | P1 |
| REQ-14 | Tidy footage with tags and collections without touching the original files | P1 |
| REQ-15 | Move original files only through a plan that the user approves | P2 |
| REQ-16 | A folder scan makes Kala support files that the AI uses to search, for example "sedih di pantai" (sad at the beach) | P1 |
| REQ-17 | Tags are suggested automatically from the contents of the footage | P2 |
| REQ-18 | Photo editing and RAW processing | P2 |

## Out of scope

- Windows, Linux, the App Store, and notarization.
- Collaboration between several people and cloud sync.
- CapCut's library of stickers, templates, music, and effects. The CapCut logo and assets are not used.
- Automatic proxies, and cutout over a bright collage, in the first release.

## Not proven yet

| Subject | Why it matters |
| --- | --- |
| Preview without black flicker while the agent cuts or moves clips in quick succession | Decides whether Apple's built-in player can stay |
| Delay from a command until the agent cursor moves | Decides whether the Claude Code route feels live |
| Tracking of faces that are dark, turned sideways, or covered | One missed frame reveals the face |
| Search for emotions such as "senang" (happy) | Places are easy to recognize, emotions are weak |
| Speed of effects and indexing on this Mac | There is no measurement yet on the user's M4 |

The evidence with its numbers, the raw notes, and the details of the style are in the research notes of the maintainer (not in this repository).
