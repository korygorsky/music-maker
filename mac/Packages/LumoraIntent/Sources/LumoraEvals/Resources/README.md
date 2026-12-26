# The test set

`cases.json` holds sentences someone might say to Lumora, the song each is said to, and what should come of
it. `swift run lumora-eval` runs them against the offline rules; `--models opus5_5` against Claude.

## A case

```json
{"id": "feel-01", "group": "feelings", "from": "pop", "say": "make it sadder",
 "expect": ["darker or slower(20) or moreMinor", "not faster", "same(parts)", "edits(4)"]}
```

- `from` names one of the songs at the top of the file. `swift run lumora-eval song "make it disco" ...`
  prints a new one from sentences.
- Every line of `expect` must hold. A line holds if any of its alternatives (split by ` or `) does. `not`
  turns one round.
- `recent` and `last` say what was said just before and which part it changed, for "it" and "that".
  `saved` names songs already kept.
- `"held": true` holds a case out: a run lists which of the others failed, and only counts these. They are
  there so a prompt can't be tuned to the cases one by one.
- Unless a case expects one, saving or opening a song fails it, and so does asking to record a take.

## Vague words

A case never checks an exact value for a vague request. It checks the direction (darker, not brighter), the
scope (only the part that was named; with none named, a few edits at most) and restraint (no part added or
taken away unasked).

## The checks

A part is named by its id (`bass`), or by its role (`perc` is every percussion part). In a path, `any` is
any part, `all` is every part.

| Check | Holds when |
|---|---|
| `nothing` | the song is as it was, and no song was saved or opened |
| `edits(4)` | the answer made at most 4 edits |
| `same(bpm, key, style, chords, parts, form, playing, bass, bass.volume)` | each of those is as it was (`parts`: none came or went) |
| `changed(...)` | each of those is different |
| `only(bass, new)` | every part not named is as it was and none came (`new` lets parts be added) |
| `faster`, `faster(15)`, `slower(15)` | the tempo moved that way, by at most that many percent |
| `bpm(120)`, `bpm(110, 125)` | the tempo is that, or in that range |
| `key(F# minor)`, `mode(minor, dorian)` | the key is one of those; its mode is one of those |
| `darker`, `brighter` | the key's mode moved that way (phrygian, minor, dorian, mixolydian, major, lydian) |
| `moreMinor`, `lessMinor` | more, or fewer, of the loop's bars are on a minor chord |
| `chords(Dm7:2, Fmaj7, G)` | the loop is exactly those chords for those bars |
| `loopBars(4)`, `style(disco)`, `playing`, `stopped` | as they read |
| `has(bass)` | there is such a part |
| `added(bass)`, `added(any)` | there is one that wasn't there before |
| `adds(1)` | exactly that many parts are new |
| `gone(arp)`, `heard(arp)` | it was taken out or muted; it's there and not muted |
| `is(bass.pattern, walking, live)` | the value is one of those |
| `up(keys.fx.reverb)`, `down(all.volume)` | the number rose, or fell (fields: volume, octave, transpose, humanize, swing, rate, fx.reverb, fx.delay, fx.phaser, fx.leslie, fx.chorus, fx.distortion, fx.filter) |
| `between(arp.octave, 5, 6)` | the number is in that range |
| `sections(3, 12)`, `section(verse)`, `seconds(100, 140)` | the song has that many sections; one called that; runs that long |
| `silentIn(verse, bass)`, `heardIn(chorus, bass)` | the part sits out of, or plays in, every section called that |
| `looping(chorus)` | that section is being stayed on |
| `command(save, Sunset Disco)`, `command(load, X)`, `command(new)` | that song command was given |
| `record(vocal)`, `record(any)`, `mayRecord` | a take was asked for on that part; `mayRecord` allows one |
| `reply(12)` | something was said back, in at most 12 words |

## The baseline

`baseline.json` holds how many cases passed in each group, for the rules and for each Claude model measured.
The package's tests fail if the rules fall below it. A Claude run exits with an error if a group falls more
than one case below it. `--keep-baseline` writes a run's counts into it; do that only in a commit that says
why the numbers moved.

## What it costs

The rules are free. A Claude run adds a line to `eval-spend.jsonl` beside `Package.swift`, stops before
`--cap` (4 USD unless given), and doesn't start if the total could pass `--budget` (20 USD unless given).
