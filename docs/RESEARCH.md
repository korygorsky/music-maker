# Lumora research: easy to use, as capable as possible

2026-12-22. Four research passes (music theory, Logic Pro, other tools, production and mixing),
read against Lumora's code on `main` and the native work on `kory/mac-app-9be16c`.

How to read the confidence: claims with a URL were retrieved by a research agent, mostly as search
extracts. I did not re-open the sources myself. **(convention)** marks numbers that are common practice
with no source retrieved; tune those by ear. Anything about Logic Pro 13, macOS 27 and the 2026 AI tools
is newer than my own knowledge and rests entirely on the cited pages.

## 1. The answer in one page

Ease and capability stop competing when the song is a stack of layers, each with good automatic
defaults and each reachable by a plain sentence:

| Layer | What it holds | Who decides by default |
|---|---|---|
| 1. Key and mood | tonal centre, scale, brightness | rules, from the style |
| 2. Chord track | one progression, stored relative to the key | the user, or rules |
| 3. Parts | a role, a sound, and a few dials (busier, harder, fills, swing) | rules, from the style |
| 4. Sections | intro, verse, chorus: which parts play, how hard | rules, by subtraction from the loop |
| 5. Mix and master | level, pan, filtering, ducking, limiter | rules, from each part's role |
| 6. Notes | the actual notes of one part in one section | generated; editable on request |

A novice only ever speaks to layers 1 to 4 in everyday words. Layers 5 and 6 run themselves but stay
reachable ("the third hat is too loud"). That is the same shape Apple reached with Logic's Session
Players, Hookpad reached for harmony, and Ableton reached with Session then Arrangement.

Lumora has layers 1 to 3 and part of 6. It has no layer 4 or 5 and no way out (export). Those three
gaps are also the three ceilings beginners most often hit in simple tools.

## 2. What the music itself requires (rules to build in)

**Low notes need space.** Two notes inside one critical band sound rough, and bands are wide in the
bass (Plomp and Levelt, https://pubmed.ncbi.nlm.nih.gov/5831012/). Rule: below about C3 allow only
roots, octaves and fifths; one bass note at a time; voicings widen toward the bottom. The exact
low-interval-limit table was not seen directly, so treat its values as approximate.

**One scale, one centre.** Seven or fewer unequal steps is close to a universal
(https://hraf.yale.edu/hypotheses/3627). The pentatonic subset has no semitones, so every note fits
every in-key chord: use it as the snap target for leads and sung lines. Modes order by brightness
(Lydian, major, Mixolydian, Dorian, minor, Phrygian), so "darker" and "brighter" are one step on a dial.

**Chords.** In 1,300 Billboard songs, I, IV, V and vi dominate and I-V-vi-IV is the commonest loop
(https://www.hooktheory.com/blog/i-analyzed-the-chords-of-1300-popular-songs-for-patterns-this-is-what-i-found/).
How rich the chords are is a genre setting: triads for pop and rock, 7ths for house and disco, 9ths and
up for lofi, neo soul and jazz **(convention)**.

**Voice leading.** Keep shared notes, move every voice to the nearest chord tone, don't cross voices,
drop the 5th before the 3rd or 7th. Lumora's `voiceChord` already does minimal movement.

**Melody.** Most intervals are smaller than a fourth across cultures
(https://pmc.ncbi.nlm.nih.gov/articles/PMC3103533). Untrained singers are mostly within a semitone but
only 38% hold ±50 cents (Pfordresher and Brown 2007). So for a sung take: remove the singer's overall
offset first, then keep rhythm, then contour, then exact pitch, and keep the audio so it can be undone.

**Groove.** Medium syncopation gives the most urge to move (Witek 2014,
https://www.ncbi.nlm.nih.gov/pmc/articles/PMC3989225/). Swing runs 50% (straight) to 66% (triplet), and
54 to 62% is the useful range (Roger Linn,
https://www.attackmagazine.com/features/interview/roger-linn-swing-groove-magic-mpc-timing/).
**Random timing jitter does not improve groove**: quantized versions rated highest in several studies
(https://www.frontiersin.org/journals/psychology/articles/10.3389/fpsyg.2016.01487/pdf), and Linn says
velocity matters most. "More live" should mean velocity variation, ghost notes, fills and a consistent
push or drag per instrument, with the kick left on the grid.

**Form.** Sections come in multiples of 4 bars; the densest section is the full loop; everything else is
that loop with parts removed (DeSantis, https://makingmusic.ableton.com/arranging-as-a-subtractive-process).
A dance template of 96 bars is about 3 minutes. Section boundaries get a fill, a riser or a dropout.

**Texture.** Fewer parts in the same register beats any EQ. One part per role, each role in its own
register, one focal element at a time.

## 3. What the tools teach

**Logic Pro.** The Session Player controls are Apple's answer to "direct a player without notation":

- Every player: Complexity, Intensity, Fill Amount, Fill Complexity, Swing (8th or 16th), Feel
  (ahead or behind), Dynamics, Humanize, half-time or double-time, Regenerate, and locks.
  https://support.apple.com/guide/logicpro/lgcp74b34026/mac
- Rhythm is a one-bar, 16-dot accent pattern with main and "probable" accents that Complexity fills in.
- Harmony is never per part: every pitched player follows one global Chord track, stored as roman
  numerals. https://support.apple.com/guide/logicpro/lgcp70dd5af3/mac
- Instrument idioms are short lists and probabilities: bass Melody, Octaves, Phrasing, Slides, Dead
  Notes; keyboard left-hand and right-hand voicing types, Movement, Grace Notes.
- Parts can follow the rhythm of another part.
- Arrangement markers are sections; a new player fills every section automatically.
- Mastering Assistant is one character choice, two amounts and a toggle, landing near -14 LUFS with a
  -1 dB true-peak ceiling. https://support.apple.com/guide/logicpro/lgcpa4b810ba/mac

Logic Pro 13 (November 2026) reportedly added a natural-language Assistant that edits tracks, players,
chords and arrangement: beta, English only, subscription-gated, metered
(https://support.apple.com/en-us/109503). It validates the idea and gives a command list to benchmark
against. Lumora's difference is singing as input, a far smaller model, and non-musicians first.

**Other tools.**

- Ableton: loops first, then song order as a second light layer; scale pushed into every tool.
- Hookpad, Scaler, Captain Chords: one key-relative chord track; explore by auditioning alternatives.
- Grooveboxes (Circuit, Move, KO II): a small fixed vocabulary is fast; the ceiling arrives when one
  element must differ from its neighbours. Voice removes that trade: "make step 7 of the hats quieter".
- Bitwig and Elektron: variation as a per-note property (chance, repeats, every 4th pass).
- AI generators: prompt-only tools are a "black box", and Udio disabling downloads caused a backlash
  (https://www.digitalmusicnews.com/2025/10/31/udio-downloads-disabled-umg-deal/). Suno, FL Studio and
  Splice all added note-level agents in 2026. Editable notes are the durable position.
- Cococo (CHI 2020): scoping AI changes to chosen parts and time spans raised novices' control, trust
  and ownership. https://youralien.github.io/files/cococo_chi2020_copy.pdf
- Voice's weak spots are "what can I say?" and "that bit" (Shneiderman). The usual fix: point to pick
  the object, speak the action, and show what can be said about the selected thing.

Ceilings beginners hit, most cited first (the agent's judgment, not a count): can't turn a loop into a
song; can't edit one note or one step; can't export; too few parts; cheap sounds; output feels generic.

## 4. Where Lumora stands

| Area | Today | Gap |
|---|---|---|
| Key and modes | six modes; chords move with the key | no brightness dial for "darker" |
| Chords | one progression as absolute symbols, voice-led | not key-relative; no low-register rule; no alternatives to audition |
| Part dials | `humanize`, per-track `swing`, named patterns | no complexity, intensity or fills; swing isn't shared; humanize loosens timing |
| Rhythm | fixed 16-step strings per pattern | no accent probabilities, no variation every 4 or 8 bars, one fixed fill |
| Sections | none: one loop | the biggest ceiling |
| Mix | volume and seven effects | no pan, filtering by role, ducking or master limiter |
| Sounds | General MIDI soundfont, a few sampled kits, own synths | one or two velocity layers; the main "sounds cheap" risk |
| Sung input | pitch to notes, quantized to the grid | audio not kept as a part; no offset removal or contour-first snapping |
| Export | none | no MIDI, stems or audio file |
| Fine edits | `steps` string per track | no per-step or per-note edits by voice, no undo of one change |

## 5. Recommended order

1. **Sections by subtraction.** The song becomes a list of sections, each a multiple of 4 bars with an
   energy level; the loop is the chorus; other sections mute roles. Automatic fill, crash and dropout at
   boundaries. "Make it a full song, about 3 minutes" is one command.
2. **Automatic mix and master.** Level, pan, high-pass and send amounts set by role; bass and pad ducked
   by a volume shape locked to the kick pattern (simpler than a compressor, since the app knows where
   the kicks are); reverb and delay returns filtered; a limiter at -1 dB true peak. Nothing shown.
3. **Part dials in Apple's vocabulary.** Complexity, intensity, fills, feel, one shared swing. Redefine
   "more live" as dynamics, ghost notes and fills. Patterns become accent maps with probable accents.
4. **Export.** Offline render to WAV and AAC, stems per role, and a format 1 MIDI file with track
   names, tempo, section markers and a block-chord guide track. Chords don't travel in MIDI files, so
   the guide track is what Logic's Chord ID would read. Needs a hands-on test in Logic.
5. **Better sounds.** A multi-layer sample player with freely licensed libraries. See the licence note
   below before choosing.
6. **Chords relative to the key, with alternatives.** Store degrees, offer three or four options to
   audition, and map "sadder", "jazzier", "more tension" onto a small search.
7. **Sung input kept as audio too.** Latency-compensated recording, gentle in-key tuning, doubling and
   harmonies, contour-first snapping for the note version.
8. **Fine edits and pointing.** Per-step and per-note changes by voice, one-step undo, and selecting a
   part or section by click so "that" has a meaning.

The four agents agree on items 1, 2 and 4. They split on one point: the Logic pass suggested hosting
third-party Audio Unit instruments, the production pass said leave it out for a novice app. I side with
leaving it out for now; it adds a plug-in browser and stability risk for little novice benefit.

## 6. Plain words to map

| The user says | Layer and change |
|---|---|
| darker, brighter, sadder, happier | key: step along the mode brightness order |
| jazzier, richer, simpler | chords: extension depth |
| busier, simpler, more fills | part: complexity, fill amount |
| harder, gentler, more energy | part: intensity |
| more bounce, laid back, pushing | swing; feel behind or ahead |
| more live, stiff, robotic | dynamics, ghost notes, fills |
| build it up, strip it back, break it down, bigger chorus | sections: energy and which roles play |
| muddy, clearer, the bass and drums are fighting | mix: filtering, ducking, register |
| bigger, wider, closer, further away | mix: octave layers, width, level plus reverb |
| brighter sound, punchier, warmer, grittier, wobbly | sound: filter, attack, saturation, drive, LFO |
| louder overall, more punch | master |

## 7. Things to check before building on them

- **Sample and engine licences.** Reported: sfizz BSD-2, STK MIT-style, AudioKit MIT; Surge XT, Vital
  and Dexed GPL-3 (would force the app open source); Salamander piano CC-BY; VCSL CC0; Spitfire LABS
  and Logic's own library not bundleable. Read each licence file directly before shipping anything.
- **macOS 27 Music Understanding** reportedly gives key, beats, structure and loudness on device, but
  no chords or melody, and its accuracy on a bare hum is unknown
  (https://developer.apple.com/videos/play/wwdc2026/253/).
- **Per-role numbers** (dB offsets, high-pass points, ducking depth, strum times) are convention.
- **Voice-leading rules** come from summaries of Huron and Tymoczko, not the originals.
- **MIDI import into Logic** (key signature, markers, drag versus Open) is inferred from the guide.
- **Singing synthesis** that sings given words on a given melody: no clean embeddable option was found.
