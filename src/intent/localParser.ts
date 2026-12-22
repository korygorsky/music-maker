// Offline fallback for when Claude isn't reachable: keyword rules that cover the common requests
// (chords, styles, adding/swapping instruments, effects, tempo, recording). Claude handles everything
// else, and handles these better, but the app should never go deaf because the network did.
import { loopBars, STYLE_NAMES, STYLES, type StyleName } from "../song/model";
import { makeTrack, uniqueId } from "../song/ops";
import {
  isRhythmic,
  takeRole,
  makeOp as op,
  ROLE_INSTRUMENTS,
  type ChordSlot,
  type Intent,
  type LibraryView,
  type MelodyTake,
  type Op,
  type Role,
  type RoleInstrument,
  type RolePattern,
  type Song,
  type SongCommand,
  type Track,
  songName,
} from "../song/schema";
import { parseChord } from "../song/theory";

const ROLE_WORDS: [RegExp, Role][] = [
  [/\bbass(?: ?line)?\b/, "bass"],
  [/\b(piano|keys|rhodes)\b/, "keys"],
  [/\barp\w*/, "arp"],
  [/\b(pad|strings?)\b/, "pad"],
  [/\b(?:drum\w*|beat|kit)\b/, "drums"], // drums, drumbeat, drumkit, drumline
  [/\b(tambourine|shaker|cowbell|conga|clap|rimshot|percussion|perc)\b/, "perc"],
  [/\b(lead|melody|top ?line)\b/, "lead"],
  [/\b(vocal|vocals|voice|singer)\b/, "vocal"],
  [/\b(chord|chords|harmony|synth|organ)\b/, "chords"],
];

const isStyle = (s: string): s is StyleName => s in STYLES;

/** Grooves asked for by name ("four on the floor", which speech recognition sometimes hears as "flour"). */
const DRUM_WORDS: [RegExp, RolePattern<"drums">][] = [
  [/\b(four|4) (on|to) the (floor|flour)\b/, "four_on_floor"],
  [/\bbreak ?beat/, "breakbeat"],
  [/\bhalf ?time\b/, "halftime"],
  [/\bhouse (beat|drums|groove)\b/, "house"],
  [/\bdisco (beat|drums|groove)\b/, "disco"],
  [/\blive groove\b/, "live_groove"],
];

const NUMBER_WORDS: Record<string, string> = { one: "1", two: "2", three: "3", four: "4", five: "5", six: "6", eight: "8" };

export interface LocalContext {
  takes: readonly MelodyTake[];
  lastTrackId: string | null;
  library: LibraryView;
}

export function parseLocally(transcript: string, song: Song, ctx: LocalContext): Intent {
  // Saving and loading come first and alone: "save this as disco jam" isn't a request for disco.
  const songCommand = parseSongCommand(transcript, ctx.library);
  if (songCommand) return { reply: songReply(songCommand), ops: [], song_command: songCommand };
  // A request to sing claims the part it names, so the rules below don't also read "hum a line for the
  // strings" as asking for strings. The rest of the request ("faster, and let me sing") still applies.
  const { sing, text } = claimSinging(transcript.toLowerCase().replace(/[’']/g, "'"));
  const ops: Op[] = [];
  const said: string[] = [];
  // Work on a scratch copy so later rules see tracks added by earlier ones.
  const tracks = new Map(song.tracks.map((t) => [t.id, structuredClone(t)]));
  const touched = new Set<string>();
  const added = new Set<string>();

  const byRole = (role: Role) => [...tracks.values()].find((t) => t.role === role);
  const add = (role: Role, overrides: Partial<Track> = {}): Track => {
    const id = overrides.id ?? uniqueId({ ...song, tracks: [...tracks.values()] }, role);
    const track = makeTrack(role, { ...overrides, id });
    tracks.set(id, track);
    added.add(id);
    touched.add(id);
    return track;
  };
  const edit = (track: Track, change: (t: Track) => void) => {
    change(track);
    touched.add(track.id);
  };

  // --- tempo, key, style ---------------------------------------------------------------
  const bpm = /(\d{2,3})\s*(bpm|beats per minute)/.exec(text);
  let newBpm: number | null = bpm ? Number(bpm[1]) : null;
  if (!newBpm && /\b(faster|speed (it )?up)\b/.test(text)) newBpm = song.bpm + 6;
  if (!newBpm && /\b(slower|slow (it )?down)\b/.test(text)) newBpm = song.bpm - 6;

  // "house piano" is an instrument, not a request to switch the style to house.
  const styleText = text.replace(/lo-?fi/, "lofi").replace(/hip[ -]hop/, "hiphop").replace(/\bhouse?y? (kind of )?piano/g, "piano");
  const style = STYLE_NAMES.find((s) => new RegExp(`\\b${s}`).test(styleText));
  if (style) {
    ops.push(op({ action: "set_style", style }));
    if (!newBpm && song.style !== style) newBpm = STYLES[style].bpm;
    said.push(`${style} it is`);
  }
  if (newBpm) {
    ops.push(op({ action: "set_tempo", bpm: newBpm }));
    said.push(`${Math.round(newBpm)} BPM`);
  }

  // "in E minor", "change the key to E minor", "switch to A minor", "key of G" (keeping the mode it's in).
  // "C major to A minor to F" is chords, so a bare "to E minor" is a key only when no chords were named.
  const progression = extractProgression(transcript);
  const key =
    /\b(?:in|key(?: of| to| in)?) ([a-g])( sharp| flat|#|b)? ?(major|minor)\b/.exec(text) ??
    (progression ? null : /\bto ([a-g])( sharp| flat|#|b)? ?(major|minor)\b/.exec(text)) ??
    /\bkey(?: of| to| in)? ([a-g])( sharp| flat|#|b)?\b(?! ?(?:major|minor))/.exec(text);
  if (key) {
    const mode = key[3] ?? (/\bmajor\b/.test(song.key.toLowerCase()) ? "major" : "minor");
    const name = `${key[1].toUpperCase()}${accidental(key[2])} ${mode}`;
    ops.push(op({ action: "set_key", key: name }));
    said.push(`now in ${name}`);
  }

  if (progression) {
    ops.push(op({ action: "set_progression", progression }));
    const first = parseChord(progression[0].chord);
    // The key of the first chord, named the way it was said: "Eb major 7 into..." is in Eb, not D#.
    if (!key && first) ops.push(op({ action: "set_key", key: `${first.rootName} ${first.intervals.includes(3) ? "minor" : "major"}` }));
    said.push(progression.map((s) => s.chord).join(" → "));
  }

  // --- tracks ---------------------------------------------------------------------------
  const mentioned = ROLE_WORDS.find(([re]) => re.test(text))?.[1] ?? null;
  const fallbackTarget = () =>
    (ctx.lastTrackId ? tracks.get(ctx.lastTrackId) : undefined) ?? byRole("chords") ?? byRole("keys") ?? [...tracks.values()].at(-1);

  if (/\bchords?\b|\bharmony\b/.test(text) || progression) {
    if (!byRole("chords")) add("chords", { pattern: style === "disco" ? "pulse" : "sustained" });
  }

  const instrumentSwaps: [RegExp, RoleInstrument<"chords">][] = [
    [/\borgan\b/, "organ"],
    [/\bhouse piano|\bpiano\b/, "house_piano"],
    [/\belectric piano|rhodes\b/, "electric_piano"],
    [/\bstrings\b/, "strings"],
    [/\bbrass|horns?\b/, "brass"],
    [/\bpluck/, "pluck"],
    [/\bsynth\b/, "synth"],
  ];
  const swap = instrumentSwaps.find(([re]) => re.test(text))?.[1];

  if (/\bbass/.test(text)) {
    const live = /\b(live|funky|groov\w*|real|played)\b/.test(text);
    const kind: RoleInstrument<"bass"> | null = /\bacid\b/.test(text) ? "acid_bass" : /\bsub\b/.test(text) ? "sub_bass" : /\bslap\b/.test(text) ? "slap_bass" : null;
    let bass = byRole("bass");
    if (!bass) bass = add("bass", { pattern: (style ?? song.style) === "disco" ? "disco_octaves" : "root" });
    edit(bass, (t) => {
      if (live) Object.assign(t, { instrument: "live_bass", pattern: "live", humanize: 0.55 });
      if (kind) t.instrument = kind;
    });
    said.push(live ? "bass loosened up" : added.has(bass.id) ? "bass in" : "bass updated");
  }

  if (/\bpiano|keys|rhodes\b/.test(text) && !/\borgan\b/.test(text)) {
    let keys = byRole("keys");
    const instrument = /electric piano|rhodes/.test(text) ? "electric_piano" : "house_piano";
    if (!keys) keys = add("keys", { instrument, pattern: "house_stabs" });
    else edit(keys, (t) => (t.instrument = instrument));
    said.push(instrument === "house_piano" ? "house piano" : "electric piano");
  } else if (swap && !/\bbass/.test(text)) {
    const target = mentioned && mentioned !== "chords" ? byRole(mentioned) : (byRole("chords") ?? fallbackTarget());
    if (target && !isRhythmic(target.role) && target.role !== "bass") {
      edit(target, (t) => (t.instrument = swap));
      said.push(`${target.id} → ${swap.replace("_", " ")}`);
    } else if (!target) {
      add("chords", { instrument: swap });
    }
  }

  if (/\barp|arpeggi|sparkl/.test(text)) {
    const arp = byRole("arp") ?? add("arp", { instrument: "sparkle", octave: 5, rate: "1/16" });
    if (/\bbell/.test(text)) edit(arp, (t) => (t.instrument = "bell"));
    said.push("arp on top");
  }

  if (/\b(pad|strings)\b/.test(text) && !byRole("pad") && !swap) add("pad", { instrument: /strings/.test(text) ? "strings" : "pad" });

  const groove = DRUM_WORDS.find(([re]) => re.test(text))?.[1];
  if (/\bdrums?\b|\bbeat\b|\bkick\b/.test(text) || groove) {
    const live = /\blive\b|\breal\b|\bacoustic\b/.test(text);
    const kit = live ? "kit_live" : /808/.test(text) ? "kit_808" : /909/.test(text) ? "kit_909" : null;
    let drums = byRole("drums");
    const s = style ?? song.style;
    const pattern = groove ?? (isStyle(s) ? STYLES[s].drums : "four_on_floor");
    const isNew = !drums;
    if (!drums) drums = add("drums", { instrument: kit ?? (s === "disco" ? "kit_disco" : "kit_909"), pattern });
    edit(drums, (t) => {
      if (kit) t.instrument = kit;
      if (live && !groove) Object.assign(t, { pattern: "live_groove", humanize: 0.45 });
      if (groove) t.pattern = groove;
    });
    said.push(groove ? `drums on ${groove.replace(/_/g, " ")}` : live ? "live drums" : isNew ? "drums in" : "drums updated");
  }

  for (const perc of ROLE_INSTRUMENTS.perc) {
    if (!new RegExp(`\\b${perc.replace("_", " ")}`).test(text)) continue;
    const existing = [...tracks.values()].find((t) => t.role === "perc" && t.instrument === perc);
    if (!existing) add("perc", { id: perc, instrument: perc, pattern: perc === "tambourine" ? "sixteenths" : perc === "clap" ? "backbeat" : "eighths" });
    said.push(`${perc} in`);
  }

  // --- singing ----------------------------------------------------------------------------
  let record: Op | null = null;
  let sungPart: Track | undefined;
  const wantsVocal = VOCAL_WORDS.test(text);
  if (wantsVocal) {
    const register = /\b(female|woman|girl|soprano|diva)\b/.test(text) ? "female_vocal" : /\b(male|man|guy|baritone)\b/.test(text) ? "male_vocal" : /\bchoir\b/.test(text) ? "choir" : "female_vocal";
    const take = ctx.takes.at(-1);
    let vocal = byRole("vocal");
    const lift = take && register !== "male_vocal" && averageMidi(take) < 60 ? 12 : 0;
    if (!vocal) vocal = add("vocal", { instrument: register, melody_id: take?.id ?? null, lyrics: null, transpose: lift }); // null: sing the take's words
    else edit(vocal, (t) => Object.assign(t, { instrument: register, transpose: lift }));
    const lead = byRole("lead");
    if (lead && take && lead.melody_id === take.id) edit(lead, (t) => (t.muted = true));
    if (!take) record = op({ action: "record_melody", track_id: vocal.id, bars: loopBars(song) });
    said.push(take ? `${register.replace("_", " ")} on your line` : "sing it to me");
  } else if (sing) {
    // The part that can play what's sung: the one named, or a lead for drums (the rule applyOps uses too).
    const role = takeRole(sing.role);
    sungPart = byRole(role) ?? add(role);
    record = op({ action: "record_melody", track_id: sungPart.id, bars: loopBars(song) });
    if (role !== sing.role) said.push(`${sing.word ?? sing.role} can't play a sung line, so sing it on the ${sungPart.id}`);
    else said.push(sing.word ? `sing the ${sing.word} on the next bar` : "recording on the next bar, sing it");
  }

  // --- effects and mix on one track --------------------------------------------------------
  // "Let me sing the bass and make it louder": the bass.
  const fxTarget = (mentioned ? byRole(mentioned) : undefined) ?? sungPart ?? [...touched].map((id) => tracks.get(id)!).find((t) => t.role !== "perc") ?? fallbackTarget();
  if (fxTarget) {
    const more = (v: number) => Math.min(1, Math.max(v + 0.35, 0.5));
    const fxRules: [RegExp, (t: Track) => void, string][] = [
      [/\bleslie|rotary\b/, (t) => (t.fx.leslie = 0.75), "Leslie"],
      [/\bphas/, (t) => (t.fx.phaser = 0.6), "phaser"],
      [/\bchorus\b/, (t) => (t.fx.chorus = more(t.fx.chorus)), "chorus"],
      [/\b(reverb|space|wet|roomy|hall)\b/, (t) => (t.fx.reverb = /\b(less|no|dry)\b/.test(text) ? 0.05 : more(t.fx.reverb)), "reverb"],
      [/\b(delay|echo)\b/, (t) => (t.fx.delay = /\b(less|no)\b/.test(text) ? 0 : more(t.fx.delay)), "delay"],
      [/\b(distort|dirty|crunch|gritty|overdriv)\w*/, (t) => (t.fx.distortion = more(t.fx.distortion)), "drive"],
      [/\b(dark|darker|muffled|filter)\w*/, (t) => (t.fx.filter = 0.35), "filter down"],
      [/\b(bright|brighter|open it up)\b/, (t) => (t.fx.filter = 1), "filter open"],
      [/\b(louder|turn (it )?up|more of)\b/, (t) => (t.volume = Math.min(1, t.volume + 0.15)), "louder"],
      [/\b(quieter|softer|turn (it )?down|less of)\b/, (t) => (t.volume = Math.max(0.05, t.volume - 0.15)), "quieter"],
      [/\bswing/, (t) => (t.swing = 0.5), "swing"],
    ];
    for (const [re, apply, label] of fxRules) {
      if (re.test(text)) {
        edit(fxTarget, apply);
        said.push(label);
      }
    }
  }

  const removeRole = /\b(remove|drop|kill|lose|get rid of|cut|mute)\b/.test(text) ? mentioned : null;
  const removed = removeRole ? byRole(removeRole) : undefined;
  if (removed) {
    tracks.delete(removed.id);
    touched.delete(removed.id);
    ops.push(op({ action: "remove_track", track_id: removed.id }));
    said.push(`${removed.id} out`);
  }

  if (/^\s*(stop|pause)\b|\bstop the (music|track|beat)\b/.test(text)) ops.push(op({ action: "stop" }));
  if (/^\s*(play|start)\b|\bplay it\b/.test(text)) ops.push(op({ action: "play" }));

  for (const id of touched) {
    const track = tracks.get(id);
    if (!track) continue;
    ops.push(op({ action: added.has(id) ? "add_track" : "update_track", track }));
  }
  if (record) ops.push(record);

  return { reply: said.length ? capitalize(said.join(", ")) : "", ops, song_command: null };
}

// Asking for a singer ("add a female vocal"): a vocal part, not a request to sing a line yourself.
const VOCAL_WORDS = /\b(vocal|vocals|singer)\b|(?<!own )\bvoice\b/;
// "Record" only where it's a command ("record", "hit record", "let me record the bass"), so "like a broken
// record" or "an old vinyl record" never starts a take.
const SING =
  /\b(?:sing(?:ing)?|hum(?:ming)?)\b|(?:^|[,.]\s*|\b(?:and|then|let me|let's|lets|i'll|i will|can i|could i|can you|you can|wanna|gonna|hit|press|start|to|i'm|i am|please|now|ok|okay)\s+)record(?:ing)?\b(?! (?:scratch|player|label|store|button))/;
// A part named after these isn't the one sung for: the backing ("sing over the bass", "hum along with the
// strings", "on top of the chords") or the opposite ("without the bass", "instead of the drums").
const NOT_SUNG_FOR = /\b(?:over|along|with|to|under|against|top|without|instead|than|except|after|before)\b/;
// Words that name the line itself rather than a part to play it: "a melody", "a harmony", "my own voice".
// "Synth" and "organ" do name a part (the chords), so "hum a line on the synth" records there.
const NAMES_THE_LINE = /^(?:melod(?:y|ies)|harmon(?:y|ies)|chords?|top ?line|lead|voice|vocals?|singer)$/;

interface SingRequest {
  role: Role; // the part named, as named; the parser hands drums' lines to a lead with takeRole
  word: string | null; // how it was named ("strings"), for the reply
}

/**
 * "Let me sing the bassline", "I'll hum a line for the strings", "hit record". The singing clause runs from
 * the verb to the next "and", "then", "but" or comma. Two separate steps:
 * - every part named in that clause is taken out of the text, so the rules that add parts and pick an
 *   effects target don't read "for the strings" or "over the drums" as asking for those parts;
 * - the part sung for is the first one named that isn't the line itself (melody, harmony) and isn't
 *   behind a backing or opposite word ("over", "along with", "without"). None: the lead.
 * The rest of the request applies as usual.
 */
function claimSinging(text: string): { sing: SingRequest | null; text: string } {
  const verb = SING.exec(text);
  if (!verb || /\b(stop|don't)\b/.test(text) || VOCAL_WORDS.test(text)) return { sing: null, text };
  const start = verb.index + verb[0].length;
  const rest = text.slice(start);
  const clause = rest.slice(0, /\b(?:and|then|but)\b|,/.exec(rest)?.index ?? rest.length);
  const named = roleWordsIn(clause);

  const target = named.find((m, i) => {
    const since = i ? named[i - 1].at + named[i - 1].word.length : 0;
    return !NAMES_THE_LINE.test(m.word) && !NOT_SUNG_FOR.test(clause.slice(since, m.at));
  });
  let stripped = rest;
  for (const m of [...named].reverse()) stripped = stripped.slice(0, m.at) + stripped.slice(m.at + m.word.length);
  const sing = target ? { role: target.role, word: target.word } : { role: "lead" as const, word: null };
  return { sing, text: text.slice(0, start) + stripped };
}

/** The role words in a stretch of text, in the order they're said. */
function roleWordsIn(text: string): { role: Role; at: number; word: string }[] {
  const found: { role: Role; at: number; word: string }[] = [];
  for (const [re, role] of ROLE_WORDS) {
    for (const m of text.matchAll(new RegExp(re.source, "g"))) {
      const word = m[0];
      if (!found.some((f) => m.index < f.at + f.word.length && f.at < m.index + word.length)) found.push({ role, at: m.index, word });
    }
  }
  return found.sort((a, b) => a.at - b.at);
}

/** "D minor 7, 2 bars, into F major 7, into G" -> Dm7 x2, Fmaj7, G. */
export function extractProgression(transcript: string): ChordSlot[] | null {
  let text = ` ${transcript} `;
  for (const [word, digit] of Object.entries(NUMBER_WORDS)) text = text.replace(new RegExp(`\\b${word}\\b`, "gi"), digit);
  const looksLikeChords = /\b(chord|progression|into|then|minor|major|maj|min|seventh|bars?)\b|[A-G][#b]?m?(aj)?[79]\b/i.test(text);
  if (!looksLikeChords) return null;

  const re =
    /(^|[\s,.;:])([A-G])(\s*(?:sharp|flat|#|b(?![a-z])))?\s*(major|minor|maj|min|m(?![a-z]))?\s*(seventh|seven|7|ninth|nine|9|sixth|6|sus\s*[24]|diminished|dim|augmented|aug|add\s*9)?(?![a-z])/g;
  const slots: ChordSlot[] = [];
  let m: RegExpExecArray | null;
  while ((m = re.exec(text))) {
    const [, , letter, acc, quality, ext] = m;
    const after = text.slice(m.index + m[0].length, m.index + m[0].length + 18);
    const before = text.slice(Math.max(0, m.index - 8), m.index + m[1].length).toLowerCase();
    // "A" is usually the article: only a chord with a quality, or right after "into"/"then"/a comma.
    if (letter === "A" && !quality && !ext && !acc && !/(into|then|to|,)\s*$/.test(before) && !/^\s*(,|into|then|for|\d+ bars?)/i.test(after)) continue;
    const q = (quality ?? "").toLowerCase();
    const e = (ext ?? "").toLowerCase().replace(/\s+/g, "");
    const minor = q === "minor" || q === "min" || q === "m";
    const major = q === "major" || q === "maj";
    let suffix = minor ? "m" : "";
    if (/^(seventh|seven|7)$/.test(e)) suffix = minor ? "m7" : major ? "maj7" : "7";
    else if (/^(ninth|nine|9)$/.test(e)) suffix = minor ? "m9" : major ? "maj9" : "9";
    else if (/^(sixth|6)$/.test(e)) suffix = minor ? "m6" : "6";
    else if (/^sus/.test(e)) suffix = e;
    else if (/^dim/.test(e)) suffix = "dim";
    else if (/^aug/.test(e)) suffix = "aug";
    else if (/^add/.test(e)) suffix = minor ? "madd9" : "add9";
    const bars = /^\s*,?\s*(?:for\s+)?(\d)\s*bars?/i.exec(after);
    slots.push({ chord: `${letter}${accidental(acc)}${suffix}`, bars: bars ? Number(bars[1]) : 1 });
  }
  return slots.length >= 2 || (slots.length === 1 && /\bchord\b/i.test(text)) ? slots : null;
}

function accidental(acc: string | undefined): string {
  if (!acc) return "";
  return /sharp|#/.test(acc) ? "#" : "b";
}

function averageMidi(take: MelodyTake): number {
  return take.notes.length ? take.notes.reduce((s, n) => s + n.midi, 0) / take.notes.length : 60;
}

function songReply(command: SongCommand): string {
  if (command.action === "new") return "New song";
  if (command.action === "load") return `Opening “${command.name}”`;
  return command.name ? `Saved as “${command.name}”` : "Saved";
}

function capitalize(s: string): string {
  return s.charAt(0).toUpperCase() + s.slice(1);
}

// Only whole requests count, said from the start: "open up the filter" or "start over with the drums" must
// never switch songs mid-performance.
const NEW_SONG = /^(?:(?:ok(?:ay)?|let's|can we|please),? )*(?:(?:start )?a new song|new song|start (?:over|fresh|from scratch)|clear everything|blank slate)(?: please)?$/i;
const SAVE = /^(?:(?:ok(?:ay)?|please),? )*save(?: (?:this|it|the song|this song))?(?: (?:as|called|under) (.+))?$/i;
// No "open up": that's the filter idiom ("open up the bass").
const LOAD = /^(?:(?:ok(?:ay)?|please|let's),? )*(?:load|open(?! up\b)|go back to)(?: the)?(?: song)? (.+?)( song| one)?$/i;
// Words that don't tell names apart. "song" and "one" aren't here: "Bass song" is not just "the bass".
const FILLER = new Set(["the", "a", "an", "my", "that", "this", "it", "on", "of", "to", "and"]);

/** "save this as Sunset Disco", "save it", "load disco jam", "open the lofi one", "new song", "start over". */
export function parseSongCommand(transcript: string, library: LibraryView): SongCommand | null {
  const text = transcript.trim().replace(/[’']/g, "'").replace(/[.!?]+$/, "");
  if (NEW_SONG.test(text)) return { action: "new", name: null };
  const save = SAVE.exec(text);
  if (save) return { action: "save", name: cleanName(save[1] ?? "") || null };
  const load = LOAD.exec(text);
  // "the lofi one" / "the disco song" say it's a song, so part of its name is enough; otherwise the whole name.
  const name = load ? matchingName(cleanName(load[1]), library.saved, !!load[2]) : null;
  return name ? { action: "load", name } : null;
}

function cleanName(raw: string): string {
  return songName(raw.replace(/^["“']|["”']$/g, "").replace(/^(called|named) /i, "")) ?? "";
}

/** The kept name that was meant, newest first: one with the same meaningful words as what was said, or, when
 * `partial` ("the lofi one"), one containing them all ("Lofi sketch"). "Open the bass" finds "Bass" only. */
function matchingName(said: string, names: readonly string[], partial: boolean): string | null {
  const words = (s: string) => [...new Set(s.toLowerCase().split(/[^a-z0-9]+/).filter((w) => w && !FILLER.has(w)))];
  const want = words(said);
  if (!want.length) return null;
  const fits = (name: string) => {
    const have = words(name);
    return want.every((w) => have.includes(w)) && (partial || have.length === want.length);
  };
  return names.find(fits) ?? null;
}
