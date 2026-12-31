# Architecture

This page explains the parts that exist in the code, as of January 1, 2027. Nearly all of it has only been tested with generated media, not yet with footage from a real camera. Photo was also tested with public RAW files.

## Shape

The mouse, the menus, and the agent change the project through one command layer. The preview, the timeline, and the export then read that change.

```text
mouse, menu ----+
                +--> Editor (commands, undo, autosave) --> Project --> preview, timeline, export
agent (MCP) ----+
```

## Stack

| Part | Technology | Status |
| --- | --- | --- |
| App | Swift, SwiftPM, macOS 26, no extra libraries | Exists |
| Panels and inspector | SwiftUI | Exists |
| Timeline | AppKit, one `NSView` | Exists |
| Preview and export | AVFoundation with a Core Image and Metal compositor | Exists |
| Agent control | A local MCP server inside the app (`AgentServer`), run through Claude Code (`AgentSession`) | Exists |
| Agent cursor | A Core Animation layer over the window (`AgentCursor`) | Exists |
| Face tracking | Vision (`FaceTrack`) | Exists |
| Person mask (cutout) | Core Image `personSegmentation`, per frame | Exists |
| Transcript and captions | `whisper-cli` (`Transcriber`) | Exists |
| Color | 32-bit Metal kernels, camera log conversion, LUTs (`Color`) | Exists |
| Sound and loudness | Audio tap, BS.1770 (`Loudness`) | Exists |
| Reference | Analysis of a file, or of a window through ScreenCaptureKit (`Reference`, `ReferenceCapture`) | Exists |
| Footage index | SQLite and EmbeddingGemma 2 through Core ML (`Footage*`) | Exists |
| Footage support files | A format of our own in `.kala`: one line of text with a checksum, JSON, then vectors and small pictures (`FootageSupport`) | Exists |
| Tag suggestions | Vectors in the index and Vision labels (`Suggestions`, `AIHome`) | Exists, not tested on real footage yet |
| Photo and RAW | Core Image with `CIRAWFilter`, ImageIO for small pictures and metadata (`Photo*`) | Exists |
| Guide and search | SwiftUI, one list of features (`Features`, `FeatureDemo`, `GuideHome`, `SearchPanel`) | Exists |

The reasons for these choices are in the [decisions](../decisions/README.md). The evidence is in the research notes of the maintainer (not in this repository).

## What exists

**Project** in `Sources/Kala/Model.swift` is the whole document as one value: media, tracks, ratio, and the main track magnet. Its functions are `place`, `move`, `trim`, `split`, `remove`, `setSpeed`, and `update`. They do not touch the screen or files, so they can be tested directly.

**Editor** in `Sources/Kala/Editor.swift` is the command layer:

- `edit` runs one change that can be undone. Slider changes with the same key during one mouse press become one undo step. From the keyboard, the limit is one second.
- Undo and redo store copies of the project. The name of a step is calculated from the difference between two projects (`Project.changeName`), and clips that come back are selected right away. A finished agent turn is undone all at once. What the user changed in the middle of that turn stays.
- The playhead moves along with its picture when an edit shifts the main track (`Project.playhead`). When that picture is deleted, the frame number stays the same.
- The last playhead position and zoom of each project are stored in UserDefaults, not in the project file.
- Import reads video, audio, and images, then reports the files that cannot be opened.
- Autosave runs half a second after the first unsaved change, so a series of edits does not delay it. Old versions are stored in `.versions`. A file that cannot be read is kept under another name, not overwritten. A project that is only viewed is not written again. When saving fails while the app closes, the app asks first.
- Only one copy of the app can use a project folder, through `ProjectStore.claim`.
- Terminal (`TerminalLink`) uses the same tools and rules as the agent in the panel, through a second server with a fixed address and key. It is off by default. The key is in a file that only the user can read, and Claude Code reads it through `headersHelper`, so the key does not end up in the command or the shell history. Only one agent works at a time. A turn from Terminal ends after 20 seconds without a call.
- Export (`Exporter`) runs in the background with a copy of the project from the moment it starts. Later edits, or closing the project, do not change the result. Quitting the app asks first. There is only one export at a time.
- A project cover is a frame that is bright enough at 10%, 25%, 50% or 75% of the video, or at its start (`ProjectStore.refreshCover`). It is up to 960 pixels wide, enough for the large card on Home.

**Cutting tools**

- A transition (`Transitions.swift`) is stored in the clip that comes in. It lies half before and half after the cut, and does not move clips. The two pictures are placed on two composition tracks (`Track.lanes`). When the file runs out, its first or last frame is held. With `Transition.sound` the sound blends too, using sound from outside the cut. This is off by default, because words that were cut can be heard again.
- Freeze is an ordinary video clip with `frozen`. It shows one frame and has no sound.
- Reverse (`Reverse.swift`) writes a new file that plays backward to the `reversed` folder, because macOS cannot play backward inside a composition. Reversing again uses the original file.
- Clean Voice (`VoiceCleaner.swift`, `Clip.cleanVoice`) separates voices from the sound around them with `AUSoundIsolation`. The result is two files in `Caches/Kala/voice`: the voices, and the rest. Both play together, and the strength is only the volume of the rest, so the slider does not make a new file. The original sound is not mixed with the clean sound, because macOS stretches the two differently at other speeds and the sounds would cancel each other out. The whole file is always processed, so trim and split do not repeat the work. Until it is ready, you hear the original sound. Export waits, or fails with a message. Ducking and loudness use the sound that is heard.
- Processed files (`Copies.swift`) are used by Reverse and Clean Voice. The file name is calculated from the contents of the source file, the part that is used, the settings, and the version of the process, so an old result that does not match is never used. Jobs run one by one, are written to a temporary name first, and can be canceled.
- Crop counts as part of the picture. What remains is fitted to the canvas again.
- An adjustment layer is a clip without a picture. Its color, filter, and effects apply to all pictures under it, not to text.
- Keyframes (`Clip.keys`) replace the values of the clip and `motion` as long as they exist. Their time is counted from the start of the clip in seconds, and shifts along when the clip is cut. Changing a clip in the player or the inspector writes to the keyframe at the playhead (`Clip.change`).
- Color keyframes (`Clip.colorKeys`) are separate from position keyframes, so the color of a moving clip still applies to the whole clip. LUTs cannot be blended, so all keyframes of one clip use the same LUT.
- The word times of a caption (`Clip.wordTimes`) come from Whisper: the second at which each word starts, counted from the start of the clip, then the end of the last word. They have the same form as keyframes, so they shift along with trim and split, and change with the speed. After the text is edited, `Project.settle` keeps the times of the words that remain and divides the rest over the new words. Titles and imported SRT files have no word times, so their time is divided evenly.
- The color of the word that is being spoken (`TextStyle.highlight`) is off by default. The color stays until the next word starts, so that a short pause does not flicker. Each state is drawn once and kept in a cache.
- Rounded corners (`Clip.corners`) are calculated from the short side of the picture after the crop. Split screen only fills in the crop, size, and position, so the result can be changed like any clip.
- Voice recording (`VoiceRecorder.swift`) starts at the playhead and saves to the `recordings` folder. The video is muted while it records.

**Themes.** Kala has a dark and a light theme. The choice (`Appearance` in `Sources/Kala/Theme.swift`) sets the appearance of the whole app, so windows, menus, alerts and file dialogs follow it. All colours of the interface live in `Theme`, each with a dark and a light value that changes with the appearance of the window. The timeline draws with AppKit and keeps its own set in `Paint` (`Timeline.swift`): it picks the dark or the light one once when the appearance changes, not while it draws. What stands on pictures and clips is the same in both themes: white text on a dark ground, the bright accent (`Theme.bright`), the colours of clips, and the ground of the player, crop view, scopes and colour wheels (`Theme.stage` or black), because colour is judged on them. Give system controls their tint with `accentTint()`, not with `.tint(Theme.accent)`: with a colour that changes by itself, an open pop-up button keeps the look of the old theme. `ThemeTests` checks the contrast of the colours that are used together: 4.5 to 1 for text, 3 to 1 for borders.

**Beats of the music** (`Beats.swift`) show as small lines in a sound clip after you turn them on in the clip menu or the inspector. `MediaAnalysis` measures their times in the background, and they are kept in the analysis cache. The project only stores the settings in `Clip.beats`: shown or not, half or double tempo, and an offset in seconds of the source. That is why the lines stay right after trim, split, and speed changes. When zoomed far out, only every second beat, every fourth beat, and so on is drawn, and clips only snap to the beats that are drawn. At the same distance, clip edges, markers, and the playhead win.

**The footage index** (`FootageStore.swift`) records the name of the search model for every file. When the model changes, moments, small pictures, speech, and tags stay, also those of a disconnected drive. Old files are read again after new files. Until then, old files are found by name, tag, and speech, not by what the picture shows, because vectors of two models cannot be compared. A file that fails to be read again can still be searched in the same way.

**Footage search** has three additions:

- **Find Similar** uses the vector of the selected moment in place of words. The moment itself, the moments next to it, and copies of its file do not show. This choice is not stored in collections.
- **Exclude** moves down moments whose picture matches the forbidden words, and removes moments whose name, tag, or speech contains that word as a whole. Its weight (`push`) is still a guess, not tuned with real footage yet.
- **Copies** reads a hash, which is the size and three parts of the file. The same hash is a strong sign, not proof. A file without a hash, or with the same size as an unread file on another drive, counts as not known yet.
- **Files that were not read yet** are found by name, tag, kind and date, also without the search model (`search(unread: true)`). Such a hit has the id of its file below zero (`FootageHit.unread`). In a search by meaning they come after everything that was read, at most 20 of them. A small picture and the facts are made when a card comes into sight (`Footage.picture`, `FootageIndexer.glance`), at most two at a time, and they wait during playback and export. They are kept in the table `glimpse` until the file is read. The file goes on waiting to be read. Keep and Find Similar need a file that was read. The agent does not get these files, as its tools work with moments.

**Tag suggestions** (`Suggestions.swift`, with the page and its list in `AIHome.swift`) are made after all files have been read, in the same background job as the reading. So they also wait during export, playback, and Low Power Mode, and stop when the reading is paused. They only use the contents of the index, so the drive does not have to be connected.

- Every word in the list has one vector, made from the tag and its English equivalent together. What counts is how far a file stands out from the other files (at least 2.7 standard deviations), not its raw similarity. The Vision label of the small picture is a second vote: when it agrees, the requirement drops. A tag must hold for a third of the moments of the clip. There are at most five per file.
- The tables `look`, `suggestion`, and `flaw` can be calculated again at any time and are not part of the `.kala` files. The user's decisions are in `tag` and `declined`. A refusal holds even when the file is read again or the word list changes. A decision also applies to copies with the same hash. A tag that was removed by hand is not suggested again.
- Search does not read the suggestion table. The results are calculated again when files, the model, or the word list change. The word list is stored in the `setting` table.
- The black and blur marks are calculated from the small picture of 288 pixels, so only heavy blur is noticed. The mark for near-duplicates comes from `duplicates()`. Copies on another drive are not marked, because those are usually backups.
- The AI page and the sheet over a project show eight files at a time (`Intake.shown`), so that Accept All only takes what is in sight. The next ones follow, and "Show All" lists every file.

The version of the model is recorded in `version.txt` in the model folder. A folder without that record counts as version `embeddinggemma-2 v6.0.2 512`. When a new version is installed, the old folder is moved to another name and is not deleted.

**Support files** (`FootageSupport.swift`) carry the contents of the index to another Mac on the drive. They are in the `.kala` folder, inside the footage folder.

| File | Contents |
| --- | --- |
| `C0001.MP4.kala` | Everything that was found in one video or sound |
| `photos.kala` | The same for all photos in that folder |
| `user-<Mac id>.kala` | Tags, declined tags, and Keep or Not This moments, from one Mac |

- What is searched is still the index on the Mac. A scan fills the index from `.kala` when name, size, and date match, without opening the footage. When only the size matches, the hash decides. That is why a file that is renamed in the same folder is still recognized.
- The files are written in the background after the footage is read, and for older index contents at the next scan. They are written to a temporary name first and then renamed, so a drive that is pulled out keeps its old file intact.
- Changes of tags and moment marks are recorded with their time in the `change` table, through SQLite triggers. When they are merged, the latest change counts, deletions included. Code that writes to `tag`, `declined`, or `mark` does not have to do anything.
- A damaged file is skipped, named, and then written again. A newer format is not touched. Raise `FootageSupport.reading` when the model or the size of the small pictures changes, and `format` only when an old version would read it wrongly.
- They are not written in camera card folders, on read-only drives, and in folders where the setting is off. The state shows under the folder name.
- Tidy moves support files along with the footage. Removing a folder from the library does not delete `.kala`.
- Measured with generated data: 1,800 moments (about one dense hour) 28 MB, 1,000 photos 16 MB. All of it is written in under 1 second and read on another Mac in 2 to 5 seconds.

**Home** (`HomePage.swift`, state in `Home` in `HomeView.swift`) shows one list of recent work from Studio, Photo and Archive (`Work` in `WorkList.swift`). It is read off the main thread, and only from small files and one index:

- Projects come from the project files. A file that did not change since the last read is not read again.
- Photo folders come from `photos/recent.json`. Photo writes the date, the counts and the paths of three photos there when a folder is opened, saved or closed. Small copies of those photos lie in `Caches/Kala/home`. Home never walks through a folder.
- Archive answers with a few queries (`FootageStore.glimpse`). Nothing is read from the footage, and the search model is not loaded. What a collection showed is noted when it is used, because finding it again would need the model.
- What was taken off Home is noted in `home.json` with the date of the work. It comes back when it is worked on again.
- Files on drives outside the Mac are never checked, because that could wake a sleeping drive. A drive that is not mounted shows as "Drive not connected". Only files on the drives of the Mac itself can show as missing (`Drives` in `ExportLog.swift`).

**Record of exports** (`ExportLog.swift`, file `exports.json`): each successful export of a video notes the project, the file, the start time and a fingerprint of the project. The fingerprint leaves out what does not change the video: the name, markers, unused files and the places of files. From it a card shows "Exported", "Changed since export" or "Not exported". Projects from before the record show no state, because nobody knows.

**Studio page** (`StudioHome.swift`) is the list of all projects, also the empty ones. Questions about projects (rename, delete, versions) are asked by `HomeView`, so that Home and Studio share them.

**The Archive page** (`ArchiveHome.swift`) and the Footage tab of the editor (`FootagePanel.swift`) are made of the same parts: `SearchField`, `FootageFilters`, `FootageNotice`, `MomentCard`, `MomentView`, `NothingFound`. The page has no project open, so a found moment goes into a project the user chooses, through `app.use`.

- `Footage.standing` says how it is with one folder, and the one step that helps. `Footage.front` picks the two folders that are shown at once. The others stand behind "n more".
- `Footage.tries` takes the searches to try from the tags and collections of the library. General examples appear only when there are none, the model is installed and something has been read.
- `Footage.nothing` says why nothing is shown and what to do about it.
- To open the page with a search, set `Footage.shared.filter`, or call `show(_:)` for a tag or a collection. `typing = true` puts the cursor in the field once. `read()` goes on with reading, also when it was paused.
- Collections, tags and filters are above the results. Duplicates, suggested tags, tidying and the reading settings are in the menu beside Add Folder. What concerns one folder is in the menu of that folder.

**Features and the ways into them.** `Feature.all` in `Features.swift` is the one list of what Kala can do: names, search words, steps, what a feature needs once, and its place (`Feature.Spot`). Home, the guide, the search and the hints in the inspector all read it, so change a step there when a tool changes its name or place. `FeatureDemo.swift` draws the picture of each feature. Its photos are in `Sources/Kala/Pictures`, all CC0 or public domain, and `run.sh` copies them into the app like the fonts.

- `AppActions` holds what a page may ask of the whole app. `lead` opens a feature in its place: a page, or the editor with a project. `Editor.show` then selects the first clip that fits and sets `Editor.place`. The view that owns that place (library, inspector, agent, versions) takes it over once and clears it. None of this changes the project.
- `AppLayers` puts the search, the card of a feature and the list of keys over both the pages and the editor. The search reads projects and photo folders again off the main thread each time it opens.

**Tidying raw files** (`Tidy.swift`) moves and renames original files, only after the user presses the button in the list of the plan. The agent can only suggest. Files are never copied, deleted, or overwritten. Every step is recorded in `footage/tidied.json` before it starts, so it can be undone, and other projects find their files again through Find Files.

**Processed pictures** (`PictureWork.swift`) replace the original picture of a clip, for example for noise reduction and smooth slow motion. Only the part that the clip uses is processed, rounded to full seconds, so a small trim and a split need no new processing. Every frame stays at the same time as in the original. The result is stored in `Caches/Kala/picture`. Until it is done, the original picture shows, and export waits. Every step is one `PictureStep`, and starts anew at every change of shot.

**Noise reduction** (`Denoise.swift`) uses the VideoToolbox temporal filter on the picture of the file, before color. Every frame is compared with one frame before it and two frames after it in the same shot. Low, Medium, and High are the strengths 0.1, 0.7, and 1. On a dark generated pattern, noise drops by about a third, more than half, and two thirds. Above Low, moving objects as faint as the noise leave a thin ghost. The filter only accepts compressed buffers, so frames are copied into them without tags. With a chroma position tag, `VTPixelTransferSession` shifts the color by half a pixel. The picture size must be between 160 x 64 and 16384 x 8192.

**Smooth slow motion** (`SlowMotion.swift`, `Clip.smooth`) makes new frames with `VTFrameProcessor` when a clip has fewer original frames than the project needs. This also applies at normal speed, for example 24 fps in a project of 30. New frames are only made at the times that really show (`Moments`), at most about 11 per original frame, so that memory stays limited and 4K can still play. At speeds such as 0.3x or 0.9x those times depend on the start of the clip, so a trim at the start can ask for a new file. There are no new frames at a change of shot, between two identical frames, or in a gap of more than 0.15 seconds. Color is converted with Metal code of our own, because the VideoToolbox conversion cuts off values above white and shifts the color at edges. For a new picture size, macOS first prepares its model for a few seconds.

**KALA Photo** is separate from video projects, but uses the same color engine, wheels, looks, LUTs, and crop frame.

- `PhotoDesk` is its command layer: folder, selection, rating, edits, undo, autosave, and export. The mouse, the keys, and the Edit menu all go through it. Undo only works as long as the folder is open.
- `PhotoStore` keeps ratings and edits in `photos/sheets` in the app data folder, one versioned JSON file per photo folder. Original photos are only read. A file is recognized by its name and size. A file that moved to another folder is recognized by its contents (`FootageIndexer.hash`), so a copy of a photo carries the same edits too. Damaged data is kept under another name, and data from a newer version of Kala is not touched.
- `PhotoFile` processes photos in linear light. Exposure, white balance, sharpness, and noise of RAW files are set on the sensor data. Highlights, shadows, contrast, and color work on sRGB code values, just like photos in the timeline. That is why the same look on the same picture gives the same numbers in Photo and Studio, without a conversion to gamma 2.4.
- The version of the RAW engine is stored with every edit, so that a macOS update does not change photos that are finished. When that version no longer exists, the photo gets a note.
- `PhotoStage` only draws the latest request at screen size, with one photo open at a time. Every photo uses its own `CIContext`, because a context holds on to the memory of large RAW files even when its cache is cleared. The memory is released when the page closes.
- Export carries the date, camera, lens, author, and keywords. The location is only included on request. An existing file is never overwritten.
- The start page makes a card for each folder from its sheet (`PhotoFolderLook`): the edited photos first, then the picked ones, then the first files in the folder. It reads the disk off the main thread and never writes.

Reverse files that no project or version uses are moved to the Trash when the app opens, after 30 days, or sooner when the folder is over 10 GB (`ProjectStore.sweep`). Clean Voice results that were not used for 30 days, or the oldest above 10 GB, are deleted right away because they can be made again.

## Rules between the parts

1. No UI changes `Project` directly. Everything goes through `Editor`.
2. Clips on one track never overlap. A locked track does not change.
3. Visual changes do not rebuild the video composition. Changes in time rebuild it in the background.
4. Decoding, thumbnails, and indexing do not run on the main thread.
5. Reading the timeline must not stop playback.

## Agent

- The agent calls the same `Editor` functions as the mouse, through validated commands.
- Every command records its author and turn, so that the result of one turn can be undone without deleting the user's edits.
- The cursor stores its target, for example a clip and a time, not a pixel position.
- Pictures only leave the Mac through the results of agent tools, and all of them pass one check in `AgentTools.call`, from the panel as well as from Terminal. The permission is stored per project (`Project.agentPictures`): not asked yet, allowed, or not allowed. When it was not asked yet, the Agent panel asks and the tool waits for at most two minutes. Without permission, the agent only receives text. Pictures of a reference video follow the same permission. Undo and old versions do not change this permission.

The details are in the same research notes.

## Current limits

- The picture permission applies to the tools of Kala. Claude Code in Terminal has its own permission to read files, and that is set there. Pictures that were already sent stay in the current conversation after the permission is withdrawn.
- Support files have only been tested on APFS and an exFAT image, not yet with a physical drive that is pulled out, a network drive, or a second Mac. Network drives and pulled cables can behave differently.
- Support files of footage that was deleted stay in `.kala`. Footage that is moved to another folder outside Kala only brings its data along after a Mac that knows it has done a scan.
- Tidying files only moves them on the same drive. Folders that are empty afterward are not deleted.
- Color has not been compared with the real DaVinci Resolve yet.
- The strength of effects cannot have keyframes yet.
- Cutout only recognizes people, not objects.
- Beats are calculated as a fixed tempo for the whole file. Music that changes tempo will be off.
- Clean Voice has only been tested with generated sound, not yet with real wind and traffic. The agent cannot use it yet.
- Photo was tested with public RAW files from six cameras, not yet with the user's camera. LUTs limit colors outside sRGB, and the HDR gain map of the iPhone is not exported.
- Effects and flash start again from the beginning in the right part after a split. The movement of a clip does not.
