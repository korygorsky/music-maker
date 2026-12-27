# Lumora: the world-class plan

2026-12-26. Who it's for: someone who can't name a chord but can say what they want, and sometimes needs
help finding even those words. What it should be: the best tool in the world for that person to make a
whole song, and the best thing in the room to look at while they do.

This builds on `docs/RESEARCH.md` (arriving with pull request 10). That document answers "what does the
music need". This one answers "what does the person need", adds the beat-locked visuals, and puts both
in one order.

## 1. Where things stand

**What was in flight is in.** Sections (pull request 10), held notes (12) and the record mode for the
golden tests (13) all merged on 2026-12-26. The native app's listening checks in `mac/PARITY.md` are
still Kory's to do, and block nothing here.

**Not started, so open to change.** How each fares under this plan:

| Ticket or loose end | Verdict |
|---|---|
| LUM-22 automated test set from the test prompts | **Moves up.** It becomes the measuring stick for every prompt and model change in phases 1 and 3 |
| LUM-34 listen to the sound engine and fix the levels | **Folded** into the automatic mix (phase 1) |
| LUM-25 sing or beatbox a drum part | **Kept**, phase 4 |
| LUM-21 guitar part | **Kept**, phase 4, as part of better sounds |
| LUM-15 all 128 instruments and the drum machines | **Changed.** More General MIDI sounds is more cheap sounds. Replace with fewer, better sounds picked by description ("warm", "glassy") |
| LUM-19 sections 3: tags | **Later.** Nobody who can't name a chord asks for a tag |
| Tempo changes easing in | **Folded** into the shared clock (phase 1) |
| Web-app songs import | Only if Kory has songs there he wants |
| LUM-23 rename, LUM-24 review of the web mic fixes, LUM-33 Node 22 pitch.json | **Close.** The web app and Node are gone |

Hone was brought in line with this plan on 2026-12-26: one parent task per phase, one task per item.

## 2. What world-class means for this person

They have taste and no vocabulary. Six things stand between them and a song they're proud of, and each
one is a promise the app has to keep.

1. **No music word is ever required.** Feelings, places, sounds made with the mouth and "like that but
   more" all work. "Sadder", "like a night drive", "bouncier", "the bass is too much".
2. **Choosing beats describing.** When words run out, the app plays options and the person picks.
   "Try a few" plays three versions in turn, each for a pass of the loop; "the second one" keeps it.
   This is the single biggest help for someone short of words.
3. **The app gives them the words.** Every change is named in plain language with the real term beside
   it ("Jazzier: added 7ths to the chords"). A short "you could say" line follows what is playing and
   what is selected. After an hour they speak producer without having studied it.
4. **Nothing can be broken.** "Undo", "go back to before the piano", "it was better a minute ago" always
   work. Without this people stop experimenting, and experimenting is the whole product.
5. **It answers like a bandmate, in time.** A sentence takes 2.6 to 5.4 seconds today. Common requests
   should be heard in under a second, and every change should land on a bar line, visibly on its way.
6. **It sounds good by default and ends as a song.** A balanced mix nobody had to ask for, sections
   (in flight), and a file to send to a friend.

Two more that separate good from world-class:

7. **It has opinions when asked.** "What's missing?", "why does this sound muddy?", "make the chorus hit
   harder" get one suggestion, tried on the spot, kept or undone.
8. **"That" means something.** Click a part, a section or a stretch of bars; the next sentence applies
   there. An unclear request is settled by playing both readings, never by a quiz.

## 3. The visuals: from reacting to the music to showing it coming

Today a block launches at the moment its note sounds and flies away. The tunnel reacts. A note highway
does the opposite: you see each note before you hear it, it travels toward a line, and it lands on that
line exactly as it sounds. That anticipation is what makes rhythm games feel locked, and Lumora can do it
because the app, unlike a visualizer, knows the future: the patterns decide every note bars ahead.

**The highway**

- **The road is time.** The tunnel stays as the world and keeps its pink. Its floor becomes a road with
  a thin line on every beat and a strong one on every bar, moving at the song's speed and tied to the
  song's position, so a pause, a jump or a tempo change moves the road with it.
- **Notes arrive.** Each part has a lane. Notes sit on the road ahead as glowing bars as long as they
  last, pitch placing them across the lane, and reach the strike line as they sound. The kick pulse,
  sparks and block colours that exist today become what happens at the line.
- **Chords are written on the road** at the bar where they change, so "the third chord" can be seen.
- **Sections are places.** Each section tints the tunnel its own colour, and the next one approaches as
  a gate with its name on it. The chorus is something you drive into.
- **Bars in the section.** A row of pips, one per bar of the current section, the current one lit:
  "Verse 2 · bar 3 of 8". A looped section shows the road bending back on itself.
- **Changes are seen coming.** A request appears as a ghost of the new part on the road ahead and turns
  solid at the bar where it lands. The wait for Claude becomes anticipation, which is half the fix for
  promise 5.
- **Singing.** The count-in is gates coming at you. While you sing, your pitch draws a live trail in
  the lane, and the notes it became snap into place behind it.
- **Two looks, one scene.** *Stage* for the projector: no labels, more glow. *Studio* for making: lane
  names, chord names, pips, and lanes you can click (promise 8).

**What it needs underneath**

- **One score.** The notes for any future step can already be worked out (section 7.2), so the highway
  asks the same source the sound engine plays from. What you see is what you hear, including humanized
  and random parts. An edit takes over from the bar where it lands.
- **One clock.** The song's position, shifted by the output delay, read once a frame (pull request 10
  already gives the engine a fractional position and a seek). Tempo easing goes here.
- **Honest latency.** Read the output device's delay and shift the picture to match; wireless
  headphones are 150 ms or more late. Add a ten-second tap test for the cases the device misreports.
- **Tests as now.** The highway is a pure function of song position, so frames can be checked exactly.
- **Comfort.** Limit flash rate and brightness swings, and honour Reduce Motion with a calmer road.

This is a genre mechanic drawn in Lumora's own look, not a copy of any game's art or layout.

## 4. The order

Phases 1 and 2 can run side by side: they live in different packages once the timeline exists.

**Phase 0. Land what's in flight.** Done 2026-12-26.

**Phase 1. Trust, speed and a good default sound**

In this order; items 5 to 7 can run side by side once 4 is in.

1. *One test command and the measuring tools.* `mac/test.sh` (six packages and the app build) is the
   gate for every change. `lumora-measure` renders any saved song to a file and reports loudness, peak
   and balance; the tunnel's still capture takes any song and position.
2. *The test set, version 0* (LUM-22, section 7.3), and a baseline run of today's format.
3. *The new answer format* (section 7.1), chosen by the test set.
4. *Score, clock and landing on bar lines* (Core, Audio; section 7.2). The foundation for phase 2.
5. *Undo and history by voice* (Core, Studio). A snapshot per change, named by the sentence that made
   it. "Undo", "redo", "go back to before X", "compare".
6. *Speed.* Measure against the test set: a faster Claude model for routine sentences with the current
   one kept for hard ones, the offline rules playing an instant first guess that Claude confirms or
   corrects, and applying each edit as it streams in. Keep what gets common requests under a second
   without losing accuracy. If nothing does, keep the most accurate setup and let the ghost on the
   highway carry the wait.
7. *Automatic mix and master* (Audio). Level, pan and filtering by role, bass and pads ducked on the
   kick, a limiter. Nothing shown. Research item 2; takes in LUM-34.

**Phase 2. The highway**

1. Road, beat and bar lines, lanes, notes landing on the strike line, tied to the clock.
2. Chord names, section colours and gates, the bar pips, the looped-section bend.
3. Latency reading and the tap test.
4. Ghosts for changes on their way; the singing trail.
5. Stage and Studio looks; clickable lanes.

**Phase 3. Finding the words** (the part nobody else has)

1. *Dials under the words.* Each part gets busier/simpler, harder/gentler, fills, feel and one shared
   swing; the key gets a darker/brighter dial; chords are stored relative to the key with a
   plain/rich dial. Research items 3 and 6, with its table of plain words as the map.
   *Built 2026-12-26; the parked part done 2026-12-27.* The dials play, the offline rules turn them from
   every plain word in the table's first six rows, and Claude turns them (14 of 14 cases). The app
   moved to the compact answer format for it (LUM-37): the old format's schema was at the size Claude
   accepts and four more numbers were refused. The whole set, asked as the app asks (compact, shared
   cache): 77 of 83, where the old format reaches 69 because it can't answer the dials cases. Four of
   the six misses are answers with nothing in them, which the app asks for once more when the offline
   rules can see a request in the sentence (two such sentences, asked again four times each, were
   right every time); one ran to the token limit; one answered "take that out" with an
   undo. The cached opening must not be answered with a made-up empty answer: with one, 14 of 83
   came back empty. The old format stays in the code for the tests' recorded requests and to measure
   against; taking it out is LUM-37's follow-up. The shared swing is not a value of its own: "swing it" gives every part the
   same swing, a part that joins a band swinging alike swings with it, and a part named afterwards
   is still its own to set. Chords are still stored as written, not relative to the key.
2. *Auditions.* "Try a few" for any part, sound, chord loop or groove. Pick by voice or by click.
   *Built.* Three versions in turn, a pass of the loop each from its top. The song itself is not
   changed until one is kept; any other change ends the try with none kept. The rules read it, so
   Claude is never asked.
3. *The producer talks back.* Names each change with its real term; "you could say" follows the
   selection; "what can I say?"; "what's missing?" with one suggestion to try.
   *Built.* Changes are named from what differs in the song before and after, so it is the same
   whoever read the sentence. "You could say" follows the song and the part changed last, not a
   selection: there is no selection until pointing.
4. *Pointing.* Click a lane, a section or drag across bars, then speak.
   *Built, but for the drag.* A click on a lane points at that part: "it" is that part, to the rules
   and to Claude (told in the sentence it is sent, unless the sentence names a part). A click on a
   section points at it: "drop the bass", "bring the bass back" and "loop this" mean there, read by
   the rules, and only as whole sentences: anything more is read as it always was. A section stays
   pointed at until "let go" is clicked. A lane click no longer mutes; the chip does. Dragging across bars waits for fine
   edits: nothing in a song can be changed by bar range yet.
5. *Start from a feeling.* "Something for a rainy Sunday" gives a playing loop within ten seconds, and
   the first run walks a new person from that to a full song.
   *Built.* Twelve feelings, each a tempo, a key, four chords and four or five parts. Said to an empty
   song the rules build it at once, without Claude; with a part named ("a sad piano"), or once there
   are parts, it is Claude's as before. The hints and the start screen lead with a feeling, and the
   first hint each time leads on to a full song. Whether each loop suits its feeling is Kory's to hear.

**Phase 4. A song that's yours**

1. *Export.* An audio file first, then a video of the highway playing the song, then stems and MIDI.
   The video is how this audience shares: it shows what they made.
   *Audio built.* "Export it" writes the whole song as an .m4a in Music › Lumora and shows it in the
   Finder. Seconds in a release build, minutes in a debug one. Video, stems and MIDI are still to come.
2. *Your voice, kept.* The sung audio stays as a part, gently tuned, with doubles and harmonies.
   Beatbox or tap a drum part (LUM-25).
3. *Better sounds.* Multi-layer samples with clean licences, guitar included (LUM-21), chosen by
   description. Read every licence before shipping.
4. *Fine edits by voice.* "Make the third hat quieter", on what is selected.

Left out on purpose: hosting third-party plug-ins, a piano-roll editor, a mixer with faders. Each is the
door back into a tool for people who already know music.

## 5. How we'll know

- **Speed:** common requests heard within one second; every change lands on a bar line.
- **Lock:** notes cross the strike line within 10 ms of being heard, on wired and wireless headphones.
- **Understanding:** the LUM-22 set passes at a rate we set once it exists, and never drops on a change.
- **The stranger test:** someone who has never seen it, and plays nothing, makes a two-minute song with
  sections and exports it in fifteen minutes, without being told a single music word.
- **The room test:** on the projector, people who aren't using it watch anyway.

## 6. Decisions

1. **Kory, 2026-12-26: the tunnel becomes the highway.** One scene, two looks (Stage and Studio). No
   second view.
2. **Order.** The score and clock first, then the highway alongside undo, speed and mix. Taken as
   recommended when Kory said to go ahead; he can change it.
3. **Audience.** Build for the stranger test; decide on distribution after phase 3. Taken as
   recommended. Until then nothing is bundled whose licence hasn't been read.
4. **The producer's voice.** On screen only, with speech as a later option. Taken as recommended.

**Speed, measured 2026-12-26 (LUM-40).** The whole test set, once, each model with the shared prompt cache:

| Setup | Passed | Median | Slowest | Under 1 s | Cost a sentence |
| --- | --- | --- | --- | --- | --- |
| Opus 5.5, no shared cache (three rounds of 60, earlier) | 60 of 60 | 2.6 s | 9.4 s | | 2.1 ¢ |
| Opus 5.5, shared cache | 65 of 65 | 2.3 s | 7.1 s | 11 of 65 | 1.1 ¢ |
| Sonnet 5.5, shared cache | 62 of 65 | 2.0 s | 5.1 s | 3 of 65 | 0.5 ¢ |
| Haiku 5.5, shared cache | 60 of 65 | 1.2 s | 4.3 s | 25 of 65 | 0.03 ¢ |

- No setup gets the typical request under a second. The wait is Claude writing the answer, not reading the
  prompt: answers under 120 tokens come back in about 0.8 s on Opus, and a new part with its pattern takes 3 s
  or more.
- The first row is not like for like: it ran five fewer cases, and its second and third rounds repeated the
  first's requests, which the cache did serve. A real session, where no sentence repeats, paid more than its
  2.1 ¢.
- Taken: Opus 5.5 with the shared cache, in the app. The same answers for about half the cost a sentence, a
  little sooner. Someone who speaks less than once in five minutes pays more, not less (see `PromptCache`). This is the fallback of phase 1 item 6: the most accurate setup stays, and the ghost on the highway
  carries the wait.
- Not taken: Haiku for routine sentences. It is twice as fast but answers "like a night drive" with a question
  and missed a chord key; there is no cheap way to tell a routine sentence from a hard one before asking.
- Taken 2026-12-27: the compact format (LUM-37). Median 1.6 s a sentence on the whole set, 0.9 ¢ a sentence
  with the cache.
- Still open: acting on the answer as it streams.

## 7. Designs settled before building

Read against `origin/kory/sections` (pull request 10), which everything here builds on.

### 7.1 The answer format

**The problem.** Claude's answer is one flat edit with a field per kind of edit. Twelve of those fields
may be null. On Claude Opus 5.5, the model the app uses, the documented limit is 16 such fields, with
further internal limits on the compiled size
(https://platform.claude.com/docs/en/build-with-claude/structured-outputs/earlier-models). Pull request
10 hit the internal limit at three more and worked around it. Undo, dials and auditions would each add
fields. The format also makes `update_track` send the whole track back, 21 values to change one, and
the length of the answer is most of the wait.

**The design: say only what changes.**

```
Intent  { reply, ops: [Op], command: Command }
Op      { do, on, set: [{field, to}], chords: [{chord, bars}], sections: [{name, bars, silent}] }
Command { do, name }
```

- No field is nullable or optional. An empty string or list means "not used". The format has no
  union types at all, so it sits nowhere near either limit.
- `do` is the verb: set, add, remove, chords, sections, arrange, loop, record, play, stop.
- `on` is what it applies to: `song`, a track's id, or a section's name.
- `set` is pairs such as `{field: "pattern", to: "walking"}` or `{field: "fx.reverb", to: "0.6"}`.
  `to` is always text; the app reads it by field.
- `add` names the new track's id and its role. Everything else comes from the role's defaults and
  the style, which exist today.
- `command` carries save, load and new today, and undo, redo and "back to" in phase 1.
- A new feature adds a verb or a field name. The format itself never grows again.

**How it lands.** The new format is translated into the edits `applyOps` already takes, so the song
rules, their checks and their golden tests stay as they are. A field that doesn't exist or a value
that can't be read is skipped with a warning in the stream; the rest of the answer still applies.

**The cost.** The format no longer stops Claude writing an instrument that doesn't exist; the app's
own check does. Whether that loses accuracy is what the test set measures.

**How it's chosen.** Both formats run the test set three times. The new one is kept if it passes at
least as many cases and its answers are shorter. The golden request file is re-recorded once (the
one-time large diff the record mode was built for).

**If it loses accuracy.** Plan B is one shape per verb, on a model newer than 5.5, where the fixed
limit of 16 doesn't apply. That needs the Claude package to offer those models; its list today stops
at 5.5, which is checked first.

### 7.2 Score, clock and landing on bar lines

**What the code already gives.** Three things make this smaller than section 3 first assumed:

- `Arrangement.events(for:at:)` works out a track's notes for any step from the step number alone.
  "Random" parts draw from a hash of the step, so the future is fixed and can be asked for early.
- `Timeline.place(at:)` (pull request 10) gives the section and the bar within it for any step.
- `Scheduler.position(now:)` gives the song's position as a fraction of a step.

So nothing has to be buffered ahead and shared. The highway asks the same pure functions the sound
engine asks, for steps that haven't played yet.

**What gets built.**

1. **`Score` (LumoraCore).** One value holding the arrangement and the form. `notes(in: steps)`,
   `chord(at:)`, `place(at:)`. The two rules that decide whether a note is heard, a muted track and a
   section a part sits out of, move inside it. Today the first lives in the scheduler, so a picture
   drawn from the arrangement alone could show notes that never sound.
2. **Landing.** Today an edit takes over on the next sixteenth. New: the scheduler holds the current
   score and at most one coming score with the step it starts at, and swaps notes and track settings
   there.
   - Edits that change notes (a part added or removed, a pattern, chords, key, sections) land on the
     next bar line at least 150 ms away. `nextBar(now:minLead:)` already finds it.
   - Level, effect and mute changes apply at once, as now.
   - Tempo eases over the bar it lands in.
   - A second edit before the first lands is applied on top and takes the same bar line.
   - Nothing lands under a take being sung; it waits for the take to end.
3. **The picture's clock.** Position at the moment a frame reaches the screen, moved back by the
   engine's output and master delay (it already knows both, for singing) and by the tap-test offset,
   kept per output device.
4. **The highway's input.** The tunnel is handed the score, the coming score and its step, and reads
   the position once a frame. It draws the notes from one bar behind to eight bars ahead, worked out
   once per bar. A ghost is whatever the coming score plays that the current one doesn't. What
   happens at the "now" line fires when the position crosses a note, from the same data. The
   played-note feed stays for the note display and the chips only.

**Tests I can run alone.**

- For generated songs, the notes `Score` gives for a stretch of steps are exactly the notes the
  offline engine queues for them.
- A change lands on the step it was given and nowhere else; a take in progress holds it.
- A note at step *s* is drawn at distance *(s − position)* and crosses the line within one frame.
- Stills of fixed songs at fixed positions match saved ones.

### 7.3 The test set (LUM-22)

**What exists.** Ten sentences in the live tests, the offline-rule cases in `parser.json`, and one
recorded set of Claude's answers. No list of "test prompts" survives in the repository.

**A case** is a starting song, a sentence, and checks on what changed:

```json
{ "id": "feel-07", "group": "feelings", "from": "disco-loop",
  "say": "make it sadder",
  "expect": ["darker(key) or slower(bpm, max: 15%) or any(chords, more: minor)",
             "same(tracks.ids)", "edits <= 3"] }
```

**The rubric for vague words.** No case checks an exact value for a vague request. It checks three
things: the direction (darker, not brighter), the scope (only what was named, or nothing named and
at most three edits), and restraint (no part added or removed unasked).

**Groups, about 60 cases to start and 120 as features land.**

| Group | Example | Start |
|---|---|---|
| The video's script | "D minor 7, two bars, into F major 7, into G" | 10 |
| Music words | "walking bass", "half-time drums" | 8 |
| Feelings and places | "sadder", "like a night drive" | 10 |
| Sound | "warmer", "less harsh", "further away" | 6 |
| Complaints | "it's muddy", "the bass is too much" | 6 |
| Sections | "make it a full song", "drop the bass in the verse" | 6 |
| "It" and "that" | "make it louder" after a change | 4 |
| Misheard speech | "dee minor", "base line" | 4 |
| Chatter that changes nothing | "nice", "that's sick" | 4 |
| Songs | "save this as Sunset Disco" | 2 |
| Later: undo, auditions, dials, pointing | "go back to before the piano" | with each feature |

**Scoring.** Three rounds; a case passes at two of three. The report gives pass rate by group,
median and slowest time, time to the first edit, answer length and tokens used.

**The gate.** A baseline file is kept in the repository. A change may not lower any group by more
than one case, and the baseline only changes in a commit that says why.

**Spend.** The offline-rule half runs in the normal tests with no network. The Claude half runs only
at decision points (a format, a model, a prompt change), counts its tokens, and stops at the cap.

**Keeping it honest.** I write both the cases and the prompt, so a third of the cases are held out:
while tuning I see only how many of them passed. Two more sources of cases that aren't mine: a plain
text file Kory can add a sentence to at any time, and a local log of what was really said to the app.

## 8. Done means

Each item has a check I can run alone. The last column is what only Kory can judge; it never blocks.

| Item | Done when | Left for Kory |
|---|---|---|
| Test command, measuring tools | `mac/test.sh` passes; a saved song renders to a file with a loudness report | |
| Test set v0 | 60 cases run; baseline saved | add sentences when he likes |
| Answer format | chosen by the rule in 7.1; golden file re-recorded | |
| Score, clock, landing | the four tests in 7.2 | whether landing on the bar feels right |
| Undo | twenty random edits then twenty undos give the first song byte for byte; the undo cases pass | |
| Speed | median and slowest times in the report; under 1 s, or the fallback in phase 1 taken and written down | whether it feels quick |
| Automatic mix | twelve reference songs, one per style, each within 1 of −14 LUFS and under −1 dB peak, no part clipping | whether it sounds good |
| Highway road and notes | crossing test; stills of five songs looked at by me | whether it looks and feels locked |
| Sections, pips, gates | stills at a section change and in a looped section; pip count equals the section's bars | |
| Latency | the shift equals the device's reported delay; tap-test arithmetic tested | the tap test on his headphones |
| Ghosts, singing trail | a coming part is drawn only after its step; a recorded take draws a trail | |
| Dials | every plain word in the research table has a case that passes | |
| Auditions | three versions differ from each other; "the second one" keeps the second | whether the options are good |
| Producer talks back | every edit kind has a plain name and a real term, tested | the wording |
| Pointing | a click on a lane scopes the next sentence, driven by the app's own events | |
| Start from a feeling | ten feelings each give a playing loop with at least four parts in under ten seconds | whether they suit the feeling |
| Export | the audio file's length is the song's and its loudness is the mix's; the video's frame count matches | |
| Voice kept, harmonies, beatbox | recorded takes in, parts out, on saved recordings | real singing |
| Better sounds | every licence read and noted in the repository | his yes to each source; how they sound |

## 9. Running it without Kory

**Given by Kory on 2026-12-26**

1. Leave to review, fix and merge Lumora pull requests.
2. Leave to use the Console sign-in on this Mac for the test set, up to $25 in total (raised from $20
   on 2026-12-26).

**Still needed, when phase 4 comes:** his yes to each sample source.

The Roava gate still applies: work happens on days with a Roava entry.

**How the work moves**

- One item is one Hone ticket, one branch in its own worktree off `main`, one pull request.
- Before merging: `mac/test.sh`, then the thermo-nuclear review in a subagent, then its fixes. The
  pull request says what the review found, including "nothing structural".
- Hone holds the state. A session starts by reading Hone and this file, and ends by updating both.
- Where I would have asked, I choose, and record the choice in Hone's decisions: what, why, and how
  to reverse it.
- Each phase leaves one Hone task for Kory with the files to listen to and look at.

**When I stop on an item**

- It needs something Kory hasn't given.
- The spending cap is reached.
- The same check has failed twice after two different fixes. The item is parked with a note, and the
  next one that doesn't depend on it starts.

**Never**

- Touch the real songs folder. Every run uses `--data` with its own folder.
- Make sound or open the real mic. Every run is `--silent --no-mic`, a recording, or offline.
- Edit another session's worktree or the play copy.

**What depends on what**

- Test set → answer format → dials, auditions, producer talks back.
- Score and clock → every highway item, landing, ghosts, export video.
- Measuring tools → automatic mix → export audio.
- Undo depends on nothing and can start any time.
