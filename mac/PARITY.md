# Parity with the web app

The native app against the web app's `src/main.ts`, its panels and `index.html`, as of 2026-12-22. The web app
was removed from this repository that day, before the checks under "Needs Kory" were done; `03a3162` is the last
commit that has it, for anything that still needs comparing.

**How each was checked:** *test* is an automated test. *Run* is the built app on this Mac with its sound silenced and
the mic replaced by a recording or left closed, driven by key and mouse events it sent itself. Nobody has listened to
it, talked to it or used it by hand yet.

## Needs Kory

| | What's needed | What to check |
|---|---|---|
| **Ears** | Headphones, a few minutes | Every instrument, effect and the mix (the web app, to compare with, is at `03a3162`); the dip while singing; that blocks and flashes land on the beat you hear |
| **Output** | Headphones to plug in and out | Changing the output device while the music plays: it should carry on, or say it can't; a take being sung is dropped, and it says so |
| **Voice** | Say Yes to the mic and speech prompts | Commands from the real mic, hands-free and with Space held; whether the meter and the note display move smoothly (the mic may be delivering 100 ms at a time, as the output did when tapped); switching inputs; unplugging one |
| **Singing** | The same | That a sung line lands on the beat (the delay allowed for is measured, not tuned), and that its words are caught |

## Starting

| | State | Checked |
|---|---|---|
| Start screen, its examples and keys | done | run |
| Picks up the last song, says so, plays it on Start | done | test, run |
| "Start a new song instead" | done | test, run |
| "Test the Claude connection" | done | run ("Claude is ready", 3.1 s; and it says why when it can't) |
| Typing a request before Start starts it | done | test, run |
| The window opens when launched behind another app | done (web hybrid: no) | run |
| Asks for the mic and speech permission | done | **untested**: Kory |

## Making music

| | State | Checked |
|---|---|---|
| Typed sentences change the song, one at a time, in order | done | test, run |
| Spoken sentences do too; unfinished words show as the caption | done | test, run (recorded speech); **untested with a voice** |
| Claude reads sentences, with the model and time in the stream | done | test, run (five typed sentences, 2.6 to 5.4 s each); attests once, then uses its saved key |
| Offline rules when Claude can't, said once | done | test, run |
| A sentence meant for a song that was swapped out is skipped | done | test |
| Every edit reaches the sound without stopping the loop | done | test; **untested by ear** |
| Tempo changes ease in over 0.4 s | **different**: they land on the next step | |
| Recorded instruments download once, a synth plays until then | done | test (LumoraAudio) |
| "Save this as…", "load…", "new song", out loud | done | test |

## Singing a line

| | State | Checked |
|---|---|---|
| R, or asking for it: count-in, record, notes on the grid | done | test, run (a recorded tone); **untested with a voice** |
| Live note display: note, length, frequency, level, tuning | done | test, run |
| Music dips while singing | done | test (LumoraAudio); **untested by ear** |
| Sung words become the take's lyrics, and go to the take they were sung for however late they come | done (web: late words can go to the next take, or become a command) | test; **untested with a voice** |
| Escape, muting, switching songs or another output device drops the take, even while the mic is still opening (the web app: not then) | done | test, run (Escape, and a device change set off by hand) |
| Sung lines line up with the music heard | done | arithmetic tested; **untested for real** |

## On screen

| | State | Checked |
|---|---|---|
| The tunnel: a block for every note, rings and glow following the energy | done | test, run (120 fps at 1280 × 800) |
| JSON stream: same fields, colours, highlight, newest 18, fading at the top | done | test, run |
| Status pill, caption, answers that fade | done | test, run |
| Track chips: instrument, effects, click to mute, flash on notes | done | test, run |
| Tap button and T: average of the last 10, "· 3/10", logged | done | test, run |
| Play and pause, mute | done | test, run |
| Mic meter: live line, green for a voice, NO MIC, reason on hover | done | test, run |
| Input menu: pick one, keep the old one if it won't open | done | shown in the run; picking **untested**: needs a real mic |
| Songs panel: name, open, delete after asking, start new, drafts marked | done | test, run |
| Text grows with the window; below 1200 points wide the controls take their own row | done | run at 900 × 600, 1280 × 800 and full screen |

## Keys

| | State | Checked |
|---|---|---|
| `/` or Enter types, Escape leaves the box | done | test, run (`/`) |
| M hands-free or push-to-talk, hold Space | done | test, run |
| Shift+M mute, P play, T tap, S songs, R sing, H hide (the stage look), F full screen | done | test, run |
| Escape drops a take, closes Songs, or leaves full screen | done | test, run |
| Tab reaches the buttons and Space presses them (with Keyboard Navigation on in System Settings); Escape gives Space back to talking | done (web: Space never presses) | test, run |
| Space let go while another app is in front stops listening | done (the web can miss it) | untested |

## Keeping songs

| | State | Checked |
|---|---|---|
| Saved as you go, and on quitting or leaving the app | done | test, run (relaunched, same song) |
| A save that fails is tried again. Until it works the song stays open, and quitting asks first (the web app: only the next edit saves it) | done | test, run (quitting with the songs folder locked) |
| Songs that can't be read are never written over: a damaged list is moved aside, and the start screen says where | done (web: the next save replaces them) | test, run |
| Bringing over songs made in the web app | **missing**: LumoraCore can read them (`importWebSongs`), but the app has no way to ask for it yet. They are still in the browser's localStorage, under `music-maker.songs`, readable only by running the web app from `03a3162` | |

## Left out on purpose

- The page's console helper (`window.musicMaker`). `--report` does that job.
- "Use Chrome for speech recognition": the Mac does its own.
