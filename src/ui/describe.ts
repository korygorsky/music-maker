// How an op shows up in the JSON_STREAM panel: the action names the video's overlay used
// (compose.generate_harmony, compose.set_progression, ...) plus only the fields that changed.
import { ROLE_FAMILY, type Op, type Role, type Song, type Track } from "../song/schema";
import type { Json } from "./overlays";

const ADD_VERBS: Record<Role, string> = {
  chords: "compose.generate_harmony",
  keys: "compose.generate_keys",
  pad: "compose.generate_pad",
  bass: "compose.generate_bassline",
  arp: "compose.generate_arpeggio",
  drums: "compose.generate_drums",
  perc: "compose.add_percussion",
  lead: "compose.add_lead",
  vocal: "vocal.render_voice",
};

/** `before` is the song the op was applied to, `after` the result (both may differ by other ops). */
export function describeOp(op: Op, before: Song, after: Song): { [k: string]: Json } {
  switch (op.action) {
    case "set_tempo":
      return { action: "compose.set_tempo", bpm: after.bpm };
    case "set_key":
      return { action: "compose.set_key", key: after.key };
    case "set_style":
      return { action: "compose.set_style", style: after.style };
    case "set_progression":
      return { action: "compose.set_progression", chords: after.progression.map((s) => s.chord), bars: after.progression.map((s) => s.bars) };
    case "add_track":
      return op.track
        ? { action: ADD_VERBS[op.track.role], inst: op.track.instrument, pattern: op.track.pattern }
        : { action: "compose.add_track", skipped: "no track given" };
    case "update_track":
      return op.track ? describeUpdate(op.track, before) : { action: "sound.update", skipped: "no track given" };
    case "remove_track":
      return { action: "mix.remove", track: op.track_id ?? op.track?.id ?? null };
    case "record_melody":
      return { action: "vocal.record_topline", track: op.track_id ?? op.track?.id ?? "lead" };
    case "play":
      return { action: "transport.play" };
    case "stop":
      return { action: "transport.stop" };
  }
}

function describeUpdate(t: Track, before: Song): { [k: string]: Json } {
  const prev = before.tracks.find((x) => x.id === t.id) ?? before.tracks.find((x) => x.role === t.role);
  const out: { [k: string]: Json } = { action: ROLE_FAMILY[t.role] === "melody" ? "vocal.update" : "sound.update", track: prev?.id ?? t.id };
  if (!prev || prev.instrument !== t.instrument) out.inst = t.instrument;
  if (!prev || prev.pattern !== t.pattern) out.pattern = t.pattern;
  const fx: { [k: string]: Json } = {};
  for (const [k, v] of Object.entries(t.fx) as [keyof Track["fx"], number][]) {
    if (!prev || Math.abs(prev.fx[k] - v) > 0.01) fx[k] = round2(v);
  }
  if (Object.keys(fx).length) out.fx = fx;
  if (prev && Math.abs(prev.volume - t.volume) > 0.01) out.volume = round2(t.volume);
  if (prev && Math.abs(prev.humanize - t.humanize) > 0.01) out.humanize = round2(t.humanize);
  if (prev && prev.transpose !== t.transpose) out.transpose = t.transpose;
  if (prev && prev.muted !== t.muted) out.muted = t.muted;
  return out;
}

function round2(v: number): number {
  return Number(v.toFixed(2));
}
