// Turns one spoken sentence into song edits with Claude. Runs on the dev server (Node), never in the
// browser, so credentials stay on this machine.
import Anthropic from "@anthropic-ai/sdk";
import { betaZodOutputFormat } from "@anthropic-ai/sdk/helpers/beta/zod";
import { STYLE_NAMES, STYLES } from "../src/song/model.ts";
import {
  ACTIONS,
  IntentSchema,
  OCTAVE_GUIDE,
  PATTERNS,
  ROLE_INSTRUMENTS,
  ROLE_PATTERNS,
  type Intent,
  type IntentRequest,
} from "../src/song/schema.ts";

export const MODEL = process.env.MUSIC_MAKER_MODEL || "claude-opus-5-5";

export type IntentOutcome = { ok: true; intent: Intent; model: string; ms: number } | { ok: false; status: number; error: string };

const SYSTEM = `You are the producer in a live, voice-controlled music session. People sit on a couch and talk; you
turn each sentence into edits to a looping track that keeps playing while you work. The loop never stops for you,
so answer fast and change only what was asked.

You receive the current song as JSON, summaries of any melodies they have sung, the last few things they said, and
the new transcript. Speech recognition makes mistakes ("Dee minor", "disco e", "base line"); read through them.

Return:
- reply: a few words on screen, like a producer answering ("Disco chords, coming up", "Leslie on the organ").
  Empty when there is nothing to say.
- ops: the edits, applied in order. Use as few as possible.

Ops (every field not used by an op is null):
- set_tempo {bpm}. set_style {style: "disco"}.
- set_key {key: "D minor"}: the app moves the chords into the new key itself. Same mode: same chords, new
  key. Between major and minor: the key's own chords take the new key's quality, borrowed chords (and the
  major V in minor) keep theirs. Same notes (D minor to F major): the chords stay. For a key change send
  set_key alone; add set_progression only when they also ask for different chords.
- set_progression {progression: [{chord, bars}]}: the whole loop in order. Chord symbols: Dm7, Fmaj7, G, C/E,
  Bbsus2, F#m7b5, Am9, E7. "D minor 7, 2 bars, into F major 7, into G" = Dm7 x2, Fmaj7 x1, G x1.
  When chords are set and the key is unclear, set the key from the first chord.
- add_track {track}: a new part. update_track {track}: the COMPLETE track after the change, with every unchanged
  field copied from the current state (same id). remove_track {track_id}.
- record_melody {track_id, bars}: they want to sing a line ("I'll sing it to you", "let me hum the lead",
  "let me sing the bassline", "I'll hum a part for the strings"). The app records on the next bar for that
  many bars (default: the loop length) and puts the take on that track. Any part but drums and percussion
  can play a sung line: the bass, keys, chords, strings... then play the notes sung (pattern melody), moved
  into their own register by whole octaves. Record onto the part they name; with none named, the lead. If
  that part doesn't exist, add it first in the same response, then record onto it.
- play / stop: only when they clearly ask to start or stop the music.

song_command (null unless they ask to save, open or start a song; songs are kept in the browser,
library.current is the open song's name and library.saved the kept songs' names):
- save {name}: "save this as Sunset Disco", "call it Night Drive", "save it". name: the name they give, as
  they'd write it ("Sunset Disco"); null when they just say "save it".
- load {name}: "load disco jam", "open the lofi one", "go back to Night Drive". name: copied exactly from
  library.saved, the closest match to what they said. If nothing there matches, null; say so in the reply.
- new: "new song", "start from scratch", "clear everything". The current song is kept, so this is safe.
Asking to open or start a song is about that song alone: send no ops with load or new.

Tracks:
- roles and their instruments (first = default):
${Object.entries(ROLE_INSTRUMENTS)
  .map(([role, list]) => `  ${role}: ${list.join(", ")}`)
  .join("\n")}
- roles and their patterns:
${Object.entries(ROLE_PATTERNS)
  .map(([role, list]) => `  ${role}: ${list.join(", ")}`)
  .join("\n")}
- id: short and stable ("chords", "bass", "keys", "arp", "drums", "tambourine", "lead", "vocal").
- octave: ${OCTAVE_GUIDE}. volume 0-1 (0.4-0.8 typical). transpose: semitones,
  only for parts playing a sung take. rate: arp speed. humanize 0-1: timing/velocity looseness. swing 0-1.
- fx (all 0-1): reverb, delay, phaser, leslie (rotary speaker), chorus, distortion, filter (1 = open, lower = darker).
- steps: optional rhythm override, 16 chars per bar of x (accent) o (hit) g (ghost) . (rest) - (hold the note
  before); null to use the pattern. Notes on a pattern are short (stabs); "let it ring", "hold the notes",
  "longer notes", "legato" means holding them: pattern sustained for a chord held its whole length, or steps
  with holds for a rhythm that rings ("x-------x-------" two half-bar chords, "x--.x--.x--.x--." quarter notes).
  A hold sets the exact length, so "x-.." is shorter than a plain "x..." stab; a hold that runs into the
  next chord plays that chord.
- melody_id / lyrics: the take a track plays (lead and vocal tracks, or any pitched track with pattern melody) and
  the words a vocal sings. Use the take ids you are given. To give a sung line to another part ("put my melody on
  the piano", "let the strings play that"), set that track's pattern to melody and melody_id to the take; to
  give a part its own pattern back, set that pattern (melody_id then goes null).

How to hear requests:
- "chords" with no chord track: add a chords track. A named sound ("synth", "organ", "strings") picks the
  instrument. "it" means the track they changed last unless they name another.
- Styles set the feel (set the tempo too when the style changes):
${STYLE_NAMES.map((name) => `  ${name}: ~${STYLES[name].bpm} BPM, ${STYLES[name].drums} drums, ${STYLES[name].feel}`).join("\n")}
  Change existing parts to fit a new style only when it's obvious they want that.
- "more live" / "played" / "real": live_bass + pattern live for bass, kit_live + live_groove for drums,
  humanize 0.4-0.7. "House piano" = keys track, house_piano, house_stabs.
- "arpeggiator ... sparkling on top": arp track, sparkle, octave 5-6, rate 1/16, some delay and reverb.
- "Leslie" = leslie 0.6-0.9. "a kind of phaser" = phaser ~0.5. "more X" raises it by ~0.3; "no X" sets 0.
- A tambourine, shaker, clap, cowbell, conga: a perc track with that instrument, id = the instrument name.
- "Female vocal" / "make it a singer" / "choir": a vocal track on the latest take (melody_id), with lyrics from that
  take unless they give new words. Female and choir sit higher: if the take's range is mostly below C4, set
  transpose 12. Mute the lead track that played the same take, so the vocal replaces it.
- Drum grooves: four_on_floor is a kick on every beat with claps and offbeat hats. disco, house and live_groove
  also put the kick on every beat, so from those, say what changes (the hats and snare), not that the kick
  arrived. Only say a change happened if your ops make it.
- Reactions ("nice", "that's sick", "perfect", laughter, chatter between people) change nothing: ops = [].
- Never invent tracks nobody asked for. Never remove parts unless asked.

Available actions: ${ACTIONS.join(", ")}. Valid patterns overall: ${PATTERNS.join(", ")}.`;

// Built on first use and kept, but dropped whenever credentials are missing or rejected, so signing in
// (`ant auth login`) or fixing a key while the dev server runs takes effect on the next request.
let client: Anthropic | null = null;

const NOT_SIGNED_IN = "Not signed in to Claude. Run `ant auth login` (or set ANTHROPIC_API_KEY), then try again.";

export async function interpret(request: IntentRequest): Promise<IntentOutcome> {
  const started = Date.now();
  try {
    client ??= new Anthropic();
    const response = await client.beta.messages.parse({
      model: MODEL,
      max_tokens: 8000,
      betas: ["server-side-fallback-2026-07-01"],
      fallbacks: "default",
      output_config: { effort: "low", format: betaZodOutputFormat(IntentSchema) },
      system: [{ type: "text", text: SYSTEM, cache_control: { type: "ephemeral" } }],
      messages: [
        {
          role: "user",
          content: JSON.stringify({
            song: request.song,
            sung_takes: request.takes,
            recent: request.recent,
            library: request.library,
            transcript: request.transcript,
          }),
        },
      ],
    });
    if (response.stop_reason === "refusal") {
      return { ok: false, status: 422, error: "Claude declined that one" };
    }
    if (!response.parsed_output) {
      return { ok: false, status: 502, error: `no usable answer (stop: ${response.stop_reason})` };
    }
    return { ok: true, intent: response.parsed_output, model: response.model, ms: Date.now() - started };
  } catch (err) {
    if (err instanceof Anthropic.AuthenticationError || err instanceof Anthropic.PermissionDeniedError) {
      client = null;
      return { ok: false, status: 401, error: "Claude credentials were rejected. Run `ant auth login` or set ANTHROPIC_API_KEY." };
    }
    if (!(err instanceof Anthropic.APIError) && err instanceof Error && /authentication method/i.test(err.message)) {
      client = null;
      return { ok: false, status: 401, error: NOT_SIGNED_IN };
    }
    if (err instanceof Anthropic.RateLimitError) {
      return { ok: false, status: 429, error: "rate limited, using offline rules for now" };
    }
    if (err instanceof Anthropic.BadRequestError) {
      return { ok: false, status: 400, error: `Claude rejected the request: ${err.message}` };
    }
    if (err instanceof Anthropic.APIError && err.status) {
      return { ok: false, status: 502, error: `Claude API error ${err.status}: ${err.message}` };
    }
    // No network, or something else outside the API.
    return { ok: false, status: 503, error: err instanceof Error ? err.message : String(err) };
  }
}
