import { describe, expect, it } from "vitest";
import { emptySong, trackLyrics } from "../song/model";
import { applyOps, makeTrack } from "../song/ops";
import type { MelodyTake, Song } from "../song/schema";
import { extractProgression, parseLocally } from "./localParser";

/** Replays utterances through the parser and applyOps, like the app does. */
function session(lines: string[], takes: MelodyTake[] = []) {
  let song: Song = emptySong();
  let lastTrackId: string | null = null;
  const replies: string[] = [];
  let record: { trackId: string; bars: number } | null = null;
  for (const line of lines) {
    const intent = parseLocally(line, song, { takes, lastTrackId, library: { current: "Draft", saved: [] } });
    const result = applyOps(song, intent.ops, { takes });
    song = result.song;
    record = result.record ?? record;
    const touched = intent.ops.map((o) => o.track?.id).filter(Boolean);
    lastTrackId = (touched.at(-1) as string | undefined) ?? lastTrackId;
    replies.push(intent.reply);
  }
  const track = (role: string) => song.tracks.find((t) => t.role === role);
  return { song, replies, record, track };
}

describe("extractProgression", () => {
  it.each([
    ["D minor 7, 2 bars, into F major 7, into G", ["Dm7:2", "Fmaj7:1", "G:1"]],
    ["Dm7 two bars into Fmaj7 into G", ["Dm7:2", "Fmaj7:1", "G:1"]],
    ["play A minor then F then C then G", ["Am:1", "F:1", "C:1", "G:1"]],
    ["B flat major seven into E flat", ["Bbmaj7:1", "Eb:1"]],
    ["C sharp minor for 4 bars then A", ["C#m:4", "A:1"]],
  ])("reads %s", (line, expected) => {
    expect(extractProgression(line)?.map((s) => `${s.chord}:${s.bars}`)).toEqual(expected);
  });

  it("ignores sentences that aren't about chords", () => {
    expect(extractProgression("A bass line please")).toBeNull();
    expect(extractProgression("Bring in a tambourine")).toBeNull();
  });
});

describe("the session from the video, offline", () => {
  const video = [
    "We're producing a music track using only our voice. We want some chords.",
    "We want them to be kind of disco-y.",
    "D minor 7, 2 bars, into F major 7, into G. Synth.",
    "Can you change it to more like an organ sound, but like with a Leslie and a kind of phaser on it",
    "Yeah, that's sick. Let's bring in a bass line.",
    "Make the bassline more live.",
    "All right, how about like a housey piano, classic kind of house piano sound",
    "Nice. That's sick.",
    "Arpeggiator type thing, like a kind of sparkling on top of everything",
    "Perfect. Bring in a tambourine.",
    "I want to put in a lead line. I'll sing it to you.",
  ];

  it("builds the same arrangement they built", () => {
    const { song, track, record } = session(video);
    expect(song.style).toBe("disco");
    expect(song.bpm).toBe(122);
    expect(song.key).toBe("D minor");
    expect(song.progression).toEqual([
      { chord: "Dm7", bars: 2 },
      { chord: "Fmaj7", bars: 1 },
      { chord: "G", bars: 1 },
    ]);
    expect(track("chords")).toMatchObject({ instrument: "organ" });
    expect(track("chords")!.fx.leslie).toBeGreaterThan(0.5);
    expect(track("chords")!.fx.phaser).toBeGreaterThan(0.3);
    expect(track("bass")).toMatchObject({ instrument: "live_bass", pattern: "live" });
    expect(track("keys")).toMatchObject({ instrument: "house_piano" });
    expect(track("arp")).toMatchObject({ instrument: "sparkle" });
    expect(track("perc")).toMatchObject({ instrument: "tambourine" });
    expect(record).toEqual({ trackId: "lead", bars: 4 });
  });

  it("makes no changes for reactions", () => {
    const before = session(video.slice(0, 7));
    const after = session([...video.slice(0, 7), "Nice. That's sick."]);
    expect(after.song).toEqual(before.song);
  });

  it("goes live drums, then hands the sung line to a female vocal", () => {
    const take: MelodyTake = {
      id: "take1",
      bars: 4,
      startBar: 0,
      lyrics: "that's inside there's a secret of getting on the moon",
      notes: [{ step: 0, len: 4, midi: 55, velocity: 0.8 }],
    };
    const { track } = session([...video, "Go live drums", "Change it to like a female vocal"], [take]);
    expect(track("drums")).toMatchObject({ instrument: "kit_live", pattern: "live_groove" });
    expect(track("vocal")).toMatchObject({ instrument: "female_vocal", melody_id: "take1", transpose: 12 });
    expect(trackLyrics(track("vocal")!, [take])).toMatch(/secret/);
  });
});

describe("other requests", () => {
  it("changes tempo and removes tracks", () => {
    const { song } = session(["Bring in some drums", "Make it 128 bpm", "Kill the drums"]);
    expect(song.bpm).toBe(128);
    expect(song.tracks).toHaveLength(0);
  });

  it("adds effects to the track you name", () => {
    const { track } = session(["Bring in a bass line", "Some chords please", "put a lot of distortion on the bass"]);
    expect(track("bass")!.fx.distortion).toBeGreaterThan(0.3);
    expect(track("chords")!.fx.distortion).toBe(0);
  });
});

describe("song commands, offline", () => {
  const library = { current: "Draft", saved: ["Disco jam", "Night Drive", "Lofi sketch", "Bass song", "Drum jam", "Chorus idea", "Piano thing"] };
  const parse = (line: string) => parseLocally(line, emptySong(), { takes: [], lastTrackId: null, library });
  const command = (line: string) => parse(line).song_command;

  it("saves under the name given, without reading the name as a request", () => {
    expect(parse("Save this as disco jam")).toMatchObject({ ops: [], song_command: { action: "save", name: "disco jam" } });
    expect(command("save it")).toEqual({ action: "save", name: null });
  });

  it("opens the kept song that matches", () => {
    expect(command("load disco jam")).toEqual({ action: "load", name: "Disco jam" });
    expect(command("open the lofi one")).toEqual({ action: "load", name: "Lofi sketch" });
    expect(command("go back to night drive")).toEqual({ action: "load", name: "Night Drive" });
    expect(command("open the drum jam song")).toEqual({ action: "load", name: "Drum jam" });
  });

  it("starts a new song", () => {
    expect(command("let's start from scratch")).toEqual({ action: "new", name: null });
    expect(command("New song.")).toEqual({ action: "new", name: null });
  });

  it("never mistakes a music request for a song command", () => {
    for (const line of [
      "open up the filter on the bass",
      "open it up",
      "open up the bass",
      "open up the piano",
      "OK open the bass",
      "go back to the chorus",
      "start over with the drums",
      "don't save it",
      "bring in a disco bassline",
    ]) {
      expect(command(line), line).toBeNull();
    }
  });
});

describe("singing a part", () => {
  it.each([
    ["let me sing the bassline", "bass"],
    ["I'll hum a line for the strings", "pad"],
    ["let me sing the piano part", "keys"],
    ["I'll sing it to you", "lead"],
    ["let me hum the drums", "lead"], // drums can't play a sung line
  ])("%s records onto the %s", (line, role) => {
    const { record, song } = session(["we want some disco chords", line]);
    expect(song.tracks.find((t) => t.id === record?.trackId)?.role).toBe(role);
    // Only the part sung for is added: naming the strings doesn't also add a strings chords track.
    expect(song.tracks.map((t) => t.role).sort()).toEqual([...new Set(["chords", role])].sort());
  });

  it("keeps the rest of a request that also asks to sing", () => {
    const faster = session(["we want some disco chords", "make it faster and let me sing"]);
    expect(faster.song.bpm).toBeGreaterThan(emptySong().bpm);
    expect(faster.record).not.toBeNull();
    const chords = session(["play D minor 7 into F major 7 into G and I'll hum a melody"]);
    expect(chords.song.progression.map((s) => s.chord)).toEqual(["Dm7", "Fmaj7", "G"]);
    expect(chords.song.key).toBe("D minor");
    expect(chords.record).not.toBeNull();
  });

  const parse = (line: string) => parseLocally(line, session(["we want some disco chords", "add a bassline"]).song, { takes: [], lastTrackId: null, library: { current: "Draft", saved: [] } });
  const recordsOn = (line: string) => parse(line).ops.find((o) => o.action === "record_melody")?.track_id ?? null;
  const roles = (line: string) => parse(line).ops.flatMap((o) => (o.track ? [`${o.action}:${o.track.role}`] : o.action === "remove_track" ? [`remove:${o.track_id}`] : []));

  // The base song has chords and a bass; a part that isn't there is added under its role's name.
  it.each([
    ["make the melody louder", null],
    ["more reverb on the melody", null],
    ["add a record scratch", null],
    ["record", "lead"],
    ["let me record", "lead"],
    ["hit record", "lead"],
    ["can i record now", "lead"],
    ["record this", "lead"],
    ["record another take", "lead"],
    ["let me try singing", "lead"],
    ["record a melody", "lead"],
    ["sing a harmony", "lead"],
    ["I'm singing the bassline", "bass"],
    ["record bass", "bass"],
    ["sing it on the bass", "bass"],
    ["record me on the bass", "bass"],
    ["sing a line on the bass", "bass"],
    ["sing a melody for the bass", "bass"],
    ["sing something for the bass", "bass"],
    ["sing a bit of bass", "bass"],
    ["let me sing a melody for the strings", "pad"],
    ["hum the string part", "pad"],
    ["hum a riff on the keys", "keys"],
    // Sung over, along with or to a part: that part is the backing, not what's sung for.
    ["let me sing a melody over the bass", "lead"],
    ["record over the chords", "lead"],
    ["let me sing along to the bass", "lead"],
    ["sing to the bass", "lead"],
    ["i want to hum along with the strings", "lead"],
    ["let me sing the lead and add a bass line", "lead"],
    ["let me hum the drums", "lead"], // drums can't play a sung line
    ["sing a tambourine part", "lead"],
    ["sing the bass louder", "bass"],
    ["hum the bass with lots of delay", "bass"],
    ["can i sing a bass line over the drums", "bass"],
    ["let me sing over the drum beat", "lead"],
    ["hum the drum beat", "lead"],
    ["sing a counter melody to the bass", "lead"],
    ["sing a little melody on the piano", "keys"],
    ["sing the melody really loud on the bass", "bass"],
    ["sing a melody on the chords", "lead"],
    ["let me sing on the chords", "lead"],
    ["sing a melody on top of the bass", "lead"],
    ["record my own voice", "lead"],
    ["start recording", "lead"],
    ["record another take on the bass", "bass"],
    ["it's stuck like a broken record", null],
    ["add vinyl crackle like an old record", null],
    ["turn off record", null],
    ["add a beat and record scratch", null],
    ["i wanna record", "lead"],
    ["we're gonna record now", "lead"],
    ["can you record me", "lead"],
    ["i wanna record the bass", "bass"],
    ["hum a line on the synth", "chords"],
    ["sing it on the organ", "chords"],
    ["sing without the bass", "lead"],
    ["sing it instead of the bass", "lead"],
    ["sing louder than the bass", "lead"],
  ])("%s records on %s", (line, part) => {
    expect(recordsOn(line)).toBe(part);
  });

  it("keeps the other parts a sing request names, and adds none it only mentions", () => {
    expect(roles("I'll hum a melody and add drums")).toContain("add_track:drums");
    expect(roles("let me sing a melody, and bring in some drums")).toContain("add_track:drums");
    expect(roles("let me sing the drums part and cut the bass")).toEqual(["remove:bass", "add_track:lead"]);
    expect(roles("let me sing a melody for the strings")).toEqual(["add_track:pad"]);
    expect(roles("i want to hum along with the strings")).toEqual(["add_track:lead"]);
    expect(roles("hum a riff on the keys")).toEqual(["add_track:keys"]);
    expect(roles("can i sing a bass line over the drums")).toEqual([]);
    expect(roles("let me sing over the drum beat")).toEqual(["add_track:lead"]);
    expect(roles("hum the drum beat")).toEqual(["add_track:lead"]);
    expect(roles("sing a counter melody to the bass")).toEqual(["add_track:lead"]);
    expect(roles("sing a little melody on the piano")).toEqual(["add_track:keys"]);
    // "Really" isn't "real": the bass keeps its sound.
    expect(roles("sing the melody really loud on the bass")).toEqual([]);
  });

  it.each([
    ["let me sing the bass and make it louder", "bass"],
    ["let me sing a lead and make it louder", "lead"],
    ["let me sing the keys and add reverb", "keys"],
    ["hum the arp with lots of delay", "arp"],
    ["let me sing the drums and make them louder", "lead"],
    ["sing the bass louder", "bass"],
    ["hum the bass with lots of delay", "bass"],
    ["sing a harmony and make it louder", "lead"],
  ])("%s puts the effect on the %s", (line, role) => {
    expect(parse(line).ops.filter((o) => o.track).map((o) => o.track?.role)).toEqual([role]);
  });

  it("puts the effect on the part sung for even when the song has a lead", () => {
    const base = session(["we want some disco chords", "add a bassline"]).song;
    const withLead = { ...base, tracks: [...base.tracks, makeTrack("lead")] };
    const ops = parseLocally("sing a melody for the strings and make it louder", withLead, { takes: [], lastTrackId: null, library: { current: "Draft", saved: [] } }).ops;
    expect(ops.filter((o) => o.track).map((o) => o.track?.role)).toEqual(["pad"]);
  });

  it("says when a part can't play a sung line", () => {
    expect(parse("let me hum the drums").reply).toMatch(/drums can't play a sung line, so sing it on the lead/i);
    expect(parse("I'll hum a line for the strings").reply).toMatch(/sing the strings on the next bar/i);
  });
});

describe("asking for a groove or a key", () => {
  it.each([
    ["four on the floor", "four_on_floor"],
    ["give me a four on the floor kick", "four_on_floor"],
    ["four on the flour", "four_on_floor"], // as speech recognition sometimes hears it
    ["switch to a breakbeat", "breakbeat"],
    ["half time drums", "halftime"],
  ])("%s puts the drums on %s", (line, pattern) => {
    const { track } = session(["we want some disco chords", "add some live drums", line]);
    expect(track("drums")?.pattern).toBe(pattern);
  });

  it("reads chords joined by 'to' as chords, not a key change", () => {
    expect(session(["play D minor 7 two bars to F major 7 to G"]).song.key).toBe("D minor");
    expect(session(["C major to A minor to F to G"]).song.key).toBe("C major");
  });

  it.each([
    ["change the key to E minor", "E minor"],
    ["put it in E minor", "E minor"],
    ["key of G", "G minor"], // keeps the mode
    ["change it to E minor", "E minor"],
    ["switch to A minor", "A minor"],
    ["take it to F sharp major", "F# major"],
  ])("%s moves the song and its chords to %s", (line, key) => {
    const { song } = session(["play D minor 7 two bars into F major 7 into G", line]);
    expect(song.key).toBe(key);
    expect(song.progression[0].chord).not.toBe("Dm7");
  });
});

describe("the key a chord progression implies", () => {
  it.each([
    ["play Eb major 7 into Ab major 7 into Bb", "Eb major"],
    ["play Bb minor into Gb major into Ab", "Bb minor"],
    ["play Db into Ab", "Db major"],
  ])("%s is in %s", (line, key) => {
    expect(session([line]).song.key).toBe(key);
  });
});

describe("naming the drums and arp in other words", () => {
  it.each([
    ["mute the drumbeat", "remove_track"],
    ["kill the drumline", "remove_track"],
  ])("%s works on the drums (%s)", (line, action) => {
    const song = session(["we want some disco chords", "add some drums"]).song;
    const ops = parseLocally(line, song, { takes: [], lastTrackId: null, library: { current: "Draft", saved: [] } }).ops;
    expect(ops.find((o) => o.action === action)?.track_id).toBe(song.tracks.find((t) => t.role === "drums")?.id);
  });

  it("turns up the drumkit, not the chords", () => {
    const song = session(["we want some disco chords", "add some drums"]).song;
    const ops = parseLocally("make the drumkit louder", song, { takes: [], lastTrackId: null, library: { current: "Draft", saved: [] } }).ops;
    expect(ops.filter((o) => o.track).map((o) => o.track?.role)).toEqual(["drums"]);
  });
});

