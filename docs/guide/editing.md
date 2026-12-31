# How to edit neatly and fast

**Before you start**
1. Give files clear names, for example `jalan_kota_001` (city street).
2. Mark the best footage. Keep what you doubt in another folder.
3. Write one sentence: what is this video about?

**Order of work**
1. Sound first. Clean up the voice over or the parts where you speak.
2. Arrange the pictures until the story is clear. Do not add effects yet.
3. Watch to the end. Remove what repeats or adds nothing to the story.
4. Tidy the cuts and pauses.
5. Add music, background sound, and sound effects.
6. Set the color.
7. Add captions last of all.

**Tidying raw files**
- Add a folder in Media, Footage. Then right-click the folder and choose Tidy Files.
- Check the list from old to new, and only then press Move. Undo Last Tidying puts everything back.
- The agent can suggest folders and names from what the pictures show, for example "rapikan footage Bali per lokasi" (tidy the Bali footage by location).
- Camera cards (AVCHD, M4ROOT) are not touched, because they only work when they are complete.

**Timeline**
- One track for one kind of content. Keep voice, effects, background sound, and music apart.
- Leave the Linkage button on: text, overlays, and short sounds move along when the main track changes. Voice over and music stay in place, so check them again after you cut pictures.
- For a video essay with the voice over on an audio track, turn off the magnet so that later pictures do not move along.
- The Check timeline button shows empty screens, leftover pieces, and captions that are too fast.
- Before a big change, duplicate the project and number it: v2, v3.

**Movements in the timeline**
- A click on a clip selects it and moves the playhead to that point. ⌥ click only selects.
- A dragged clip sticks to the pointer. The dashed box shows where it will land. Esc cancels.
- ⌥ drag duplicates a clip. ⌥⌘ drag changes which part of the recording shows (slip). ⌘ drag on a cut moves the cut (roll).
- While you drag the edge of a clip, the player shows the frame at that edge. Hold ⌥ to see the other side of the cut. A red line means that the recording has run out.
- Clips snap to cuts, markers, and the playhead. Hold N while you drag to turn that off for the moment.
- The playhead stops briefly at a cut, then catches up with the pointer. When you move it fast, it passes straight through. Hold ⌘ to move slowly without sticking. Its strength is set in the View menu.
- While the video plays, you are free to scroll elsewhere. The view follows the playhead again only after you press play.
- B picks the split tool; then click a clip to cut it. A or Esc goes back to the select tool.
- ⇧Z shows the whole project, and once more goes back. Z zooms in on the selected clip, X goes back.
- T makes all tracks as thin as one row, and once more goes back. The main track keeps showing pictures.
- The arrow to the left of a track name folds all text, video, or audio tracks into one row. ⇧T folds or unfolds everything. The small lines in that row show where the clips are.
- Double-click a track name to change it. An empty name brings back the default name.
- A dashed line between two clips means that the cut removes nothing. Right-click, then Join With Next Clip.

**Picking footage**
- Move the pointer over a video card to peek at its contents. I and O mark the part, E inserts it at the playhead, X clears the marks.
- The colored line under a card shows the part that is already used.
- Select several files with ⌘ click or ⇧ click, then drag them together.
- Text, effects, transitions, and filters can be dragged straight onto a clip or a cut.

**Editing from Terminal**
- Open the Agent panel, press Terminal, then turn on Edit from Terminal. Press Copy Command, paste it in Terminal, and run it only once.
- After that, open a project in Kala, run `claude` in Terminal, and write what you want. The changes show live in the timeline and the player.
- The timeline and the player follow the part that is being edited, unless you are using the app. You can turn this off with Follow the Agent in the View menu.
- The Stop button in the Agent panel stops it. ⌘Z undoes one whole request at once after the agent has been quiet for about 20 seconds. Before that, ⌘Z undoes the steps one by one.
- The agent asks once per project before it sees pictures, because the pictures are sent to Anthropic. Change your choice with the eye button in the Agent panel.
- New Key disconnects everything that is connected. You do not have to repeat the command, just start `claude` again.
- To remove it from Claude Code: `claude mcp remove -s user kala`.

**Cutting**
- Every cut needs a reason: new information, a reaction, a movement, or a joke.
- Do not cut in the middle of a word.
- After an important sentence, leave about 1 second to breathe.
- Do not change the picture before the punchline is over.
- Not every cut has to land on the beat. Pick only the strong beats.

**Transitions and cutting tools**
- A plain cut is the first choice. Use a transition only for a change of place, time, or chapter: 0.3 to 0.8 seconds.
- A transition goes to the cut nearest to the playhead, or to the start of the selected clip.
- Freeze holds the frame at the playhead for 3 seconds. Drag its edge to change the duration.
- An adjustment layer is good for one color on many clips at once.
- Keyframes: press the diamond in Transform, move the playhead, then change the position or size. For color, use the diamond in the Color tab.
- Keyframe points can be dragged in the timeline while their clip is selected. White is for movement, orange for color. Right-click to delete.
- Split screen: select 2 to 4 clips that show at the same time on different tracks, right-click, then Split Screen.
- Corners in the Video tab rounds the frame. The circle button beside it makes the picture round.
- Cross over the sound too in Transitions blends the sound of two clips. Listen to the result, because words that were cut can come back.
- Cut Out Person in Effects puts a person over another picture. Place the clip on a track above.
- Record your voice with the mic button. The video is silent while you record.

**Video essay**
- 1 to 3 seconds per picture on average.
- In every minute, hold one picture for at least 4 seconds.
- One chapter, one color mood.

**Vlog, Shorts, TikTok, Reels**
- Show the best part or the promise of the video in the first 3 seconds.
- Cut pauses longer than half a second, but leave pauses for humor.
- Zoom only a little, about 1.2 times, on the word that matters.
- 1 to 2 seconds is enough for a meme. Use the same sound at most 2 times.

**Captions**
- Click a line in the Captions tab to go to that caption, and click once more to change its text. Return saves, Escape cancels.
- At most 2 lines. Break by phrase, not simply by number of words.
- Check the spelling. In Indonesian, "di rumah" (at home) is two words and "dilihat" (seen) is one.
- In a vertical video, do not put text in the bottom third. The buttons of the viewing app will cover it.

**Before export**
- [ ] Watch once without stopping.
- [ ] Listen once through a phone speaker. Voices must be the clearest.
- [ ] No black screen, and no picture that flashes by.
- [ ] Captions match the sound and do not cover faces.
- [ ] Colors and fonts are consistent.
