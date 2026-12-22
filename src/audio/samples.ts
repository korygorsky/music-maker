// Recorded instruments, streamed on first use from public sample libraries through smplr:
// a Steinway-style grand, a Wurlitzer, General MIDI soundfont instruments (organ, bass, strings...)
// and classic drum machines (TR-909, TR-808, LinnDrum). Samples are kept in the browser's cache
// after the first load. Each sampled instrument wraps its synth patch, which plays until the samples
// are ready and keeps playing if they never arrive (offline, blocked), so a part is never silent.
import * as Tone from "tone";
import {
  CacheStorage,
  DrumAbuse,
  ElectricPiano,
  SampleLoader,
  Soundfont,
  SplendidGrandPiano,
  type Smplr,
  type Storage,
} from "smplr";
import type { DrumHit, HitEvent, StepEvent } from "../song/patterns";
import type { Instrument } from "../song/schema";
import { rawAudioContext } from "./context";
import type { Voice } from "./instruments";

/** What every sampled instrument shares: one buffer cache, backed by the browser's Cache Storage. */
interface Shared {
  storage: Storage;
  loader: SampleLoader;
}

const sharedByContext = new WeakMap<BaseAudioContext, Shared>();
function sharedFor(ctx: BaseAudioContext): Shared {
  let shared = sharedByContext.get(ctx);
  if (!shared) {
    const storage = new CacheStorage("music-maker-samples");
    shared = { storage, loader: SampleLoader(ctx, { storage }) };
    sharedByContext.set(ctx, shared);
  }
  return shared;
}

type Create = (ctx: BaseAudioContext, opts: { destination: AudioNode } & Shared) => Smplr;

/** A pitched instrument: every note of a chord or line plays the sample at that pitch. */
interface PitchedSource {
  kind: "pitched";
  create: Create;
  level: number; // gain into the channel, set so a note peaks about as loud as the synth patch it replaces
}

/** A drum machine, and which of its sample groups (and how detuned) to play for a hit. */
interface DrumSource {
  kind: "drums";
  machine: string;
  level: number;
  sound(e: HitEvent): DrumSound | undefined; // undefined: no sample for this hit, the synth plays it
}

interface DrumSound {
  group: string;
  detune?: number; // cents
}

type SampleSource = PitchedSource | DrumSource;

/**
 * How a soundfont holds a note past the end of its sample (each is about 3 seconds):
 * - "published": loop points from the public soundfont loop data, looped for as long as the note lasts;
 * - "ours": loop points this app made (scripts/soundfont-loops.py) for instruments with none published;
 * - "decays": no loop, the sound dies away by itself the way a plucked or struck one does.
 */
type Sustain = "published" | "ours" | "decays";

const soundfont = (instrument: string, level: number, sustain: Sustain): PitchedSource => ({
  kind: "pitched",
  create: (ctx, opts) =>
    Soundfont(ctx, {
      kit: "MusyngKite",
      instrument,
      loadLoopData: sustain !== "decays",
      ...(sustain === "ours" ? { loopDataUrl: `/loops/MusyngKite/${instrument}-loop.json` } : {}),
      ...opts,
    }),
  level,
});

/** The machine's sample group for each drum hit; toms share one sample, pitched apart. */
const KIT_GROUPS: Record<Exclude<DrumHit, "perc">, DrumSound> = {
  kick: { group: "Kick" },
  snare: { group: "Snare" },
  clap: { group: "Clap" },
  chh: { group: "Hi-Hat Closed" },
  ohh: { group: "Hi-Hat Open" },
  tom_low: { group: "Tom", detune: -500 },
  tom_mid: { group: "Tom" },
  tom_high: { group: "Tom", detune: 400 },
};

/** A whole kit: each drum hit plays the matching group. */
const kit = (machine: string, level: number): DrumSource => ({
  kind: "drums",
  machine,
  level,
  sound: (e) => (e.hit === "perc" ? undefined : KIT_GROUPS[e.hit]),
});

/** One percussion sound played for every hit; accents can be pitched up (a higher conga). */
const one = (machine: string, group: string, level: number, accentDetune = 0): DrumSource => ({
  kind: "drums",
  machine,
  level,
  sound: (e) => ({ group, detune: e.velocity > 0.85 ? accentDetune : 0 }),
});

/**
 * Instruments that sound better recorded. Synth sounds (pads, synth and acid basses, saw leads, the
 * sparkle arp) stay synthesized, as they are on real records; the vocals, choir included, stay formant
 * voices, because samples can't sing your words.
 */
const SAMPLES: Partial<Record<Instrument, SampleSource>> = {
  house_piano: {
    kind: "pitched",
    // The register the parts use, so the first load stays small; other notes pitch-shift the nearest.
    create: (ctx, opts) => SplendidGrandPiano(ctx, { ...opts, notesToLoad: { notes: range(36, 96), fallback: "nearest" } }),
    level: 0.47,
  },
  electric_piano: {
    kind: "pitched",
    create: (ctx, opts) => ElectricPiano(ctx, { instrument: "WurlitzerEP200", ...opts }),
    level: 0.46,
  },
  organ: soundfont("drawbar_organ", 2.4, "published"),
  strings: soundfont("string_ensemble_1", 0.4, "ours"),
  brass: soundfont("brass_section", 2.1, "published"),
  bell: soundfont("celesta", 0.93, "decays"),
  live_bass: soundfont("electric_bass_finger", 1.5, "decays"),
  slap_bass: soundfont("slap_bass_1", 3.5, "decays"),
  flute: soundfont("flute", 4, "published"),
  whistle: soundfont("whistle", 4, "published"),

  kit_909: kit("roland-tr-909", 1.0),
  kit_808: kit("roland-tr-808", 1.3),
  kit_live: kit("linn-lm-2", 0.75), // LinnDrum: recorded acoustic drums
  kit_disco: kit("linn-lm-1", 0.9),

  tambourine: one("linn-lm-2", "Tambourine", 0.9),
  shaker: one("linn-lm-2", "Cabasa", 0.55),
  cowbell: one("linn-lm-2", "Cowbell", 0.28),
  conga: one("linn-lm-2", "Conga", 1.4, 500),
  clap: one("linn-lm-2", "Clap", 0.32),
  rimshot: one("roland-tr-909", "Rim", 0.57),
  open_hat: one("linn-lm-2", "Hi-Hat Open", 0.75),
};

export function sampleSourceFor(instrument: Instrument): SampleSource | undefined {
  return SAMPLES[instrument];
}

/** Plays samples once they're loaded and the synth patch until then, or for any sound the samples lack. */
export class SampledVoice implements Voice {
  readonly output = new Tone.Gain(1);
  private readonly entry: GainNode;
  private sampler: Smplr | null = null;
  private groups = new Set<string>();
  private disposed = false;

  constructor(
    instrument: Instrument,
    private readonly fallback: Voice,
    private readonly source: SampleSource,
  ) {
    fallback.output.connect(this.output);
    const ctx = rawAudioContext();
    this.entry = ctx.createGain();
    this.entry.gain.value = source.level;
    Tone.connect(this.entry, this.output);

    const opts = { destination: this.entry, ...sharedFor(ctx) };
    const loaded =
      source.kind === "pitched"
        ? load(() => source.create(ctx, opts), () => [])
        : load(() => DrumAbuse(ctx, { source: { kind: "machine", machine: source.machine }, ...opts }), (d) => d.getGroupNames());
    loaded.then(
      ({ sampler, groups }) => {
        if (this.disposed) return sampler.dispose();
        this.groups = new Set(groups);
        this.sampler = sampler;
      },
      (err: unknown) => console.warn(`[samples] ${instrument} didn't load, using its synth`, err),
    );
  }

  trigger(e: StepEvent, time: number, duration: number) {
    if (!this.sampler || !this.playSample(this.sampler, e, time, duration)) this.fallback.trigger(e, time, duration);
  }

  dispose() {
    this.disposed = true;
    this.sampler?.dispose();
    this.fallback.dispose();
    this.entry.disconnect();
    this.output.dispose();
  }

  /** Returns false when the samples have no sound for this event, so the synth plays it. */
  private playSample(sampler: Smplr, e: StepEvent, time: number, duration: number): boolean {
    const { source } = this;
    if (source.kind === "pitched") {
      if (e.kind !== "note") return false;
      const velocity = toMidiVelocity(e.velocity);
      for (const midi of e.midis) sampler.start({ note: midi, velocity, time, duration });
      return true;
    }
    if (e.kind !== "hit") return false;
    const sound = source.sound(e);
    if (!sound || !this.groups.has(sound.group)) return false;
    // Drum machines have one velocity layer, so keep soft hits audible: velocity only sets the gain.
    const velocity = toMidiVelocity(0.35 + e.velocity * 0.65);
    sampler.start({ note: sound.group, velocity, time, detune: sound.detune ?? 0 });
    return true;
  }
}

/** Waits for a sampler to load. A failure, thrown while creating it or while loading, rejects. */
async function load<S extends Smplr>(make: () => S, groupsOf: (s: S) => string[]): Promise<{ sampler: Smplr; groups: string[] }> {
  const sampler = make();
  try {
    await sampler.ready;
  } catch (err) {
    sampler.dispose();
    throw err;
  }
  return { sampler, groups: groupsOf(sampler) };
}

function toMidiVelocity(v: number): number {
  return Math.max(1, Math.min(127, Math.round(v * 127)));
}

function range(lo: number, hi: number): number[] {
  return Array.from({ length: hi - lo + 1 }, (_, i) => lo + i);
}
