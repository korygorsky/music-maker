// Every instrument's synthesized sound (Tone.js). Acoustic-style ones play recorded samples over these
// (samples.ts); the synth patch covers them until the samples load, and whenever they can't.
import * as Tone from "tone";
import type { DrumHit, StepEvent } from "../song/patterns";
import type { Instrument, RoleInstrument } from "../song/schema";
import { midiToHz } from "../song/theory";
import { SampledVoice, sampleSourceFor } from "./samples";
import { FormantVoice } from "./vocal";

export interface Voice {
  readonly output: Tone.ToneAudioNode;
  /**
   * Plays one event at `time` for `duration` seconds. Pitched voices play note events and drums play hit
   * events; a voice ignores the kind it has no sound for (a sanitized track never sends it one).
   */
  trigger(e: StepEvent, time: number, duration: number): void;
  /** Singing voices only: the words to take vowels from. */
  setLyrics?(lyrics: string | null): void;
  dispose(): void;
}

/**
 * Every instrument in the schema, each with its synthesized sound. Exhaustive: a new instrument without a
 * voice won't compile. Instruments with recorded samples (samples.ts) still need one: it plays until the
 * samples load, and whenever they can't.
 */
const VOICES: Record<Instrument, () => Voice> = {
  synth: () =>
    polyVoice(
      new Tone.PolySynth(Tone.Synth, {
        oscillator: { type: "fatsawtooth", count: 3, spread: 24 },
        envelope: { attack: 0.01, decay: 0.3, sustain: 0.55, release: 0.35 },
      }),
      0.22,
    ),
  organ: () =>
    polyVoice(
      new Tone.PolySynth(Tone.Synth, {
        // Drawbar-style: fundamental plus a stack of upper harmonics, near-instant attack, no decay.
        oscillator: { type: "custom", partials: [1, 0.75, 0.55, 0.0, 0.35, 0.0, 0.2, 0.0, 0.12] },
        envelope: { attack: 0.006, decay: 0.05, sustain: 0.95, release: 0.06 },
      }),
      0.2,
    ),
  house_piano: () =>
    // M1-style: bright FM attack that decays fast into a thinner body.
    polyVoice(
      new Tone.PolySynth(Tone.FMSynth, {
        harmonicity: 2,
        modulationIndex: 4,
        oscillator: { type: "sine" },
        envelope: { attack: 0.002, decay: 1.1, sustain: 0.08, release: 0.5 },
        modulation: { type: "triangle" },
        modulationEnvelope: { attack: 0.002, decay: 0.35, sustain: 0.05, release: 0.3 },
      }),
      0.32,
    ),
  electric_piano: () =>
    polyVoice(
      new Tone.PolySynth(Tone.FMSynth, {
        harmonicity: 1,
        modulationIndex: 2.2,
        envelope: { attack: 0.003, decay: 1.6, sustain: 0.25, release: 0.7 },
        modulationEnvelope: { attack: 0.002, decay: 0.5, sustain: 0.1, release: 0.4 },
      }),
      0.3,
    ),
  strings: () =>
    polyVoice(
      new Tone.PolySynth(Tone.Synth, {
        oscillator: { type: "fatsawtooth", count: 4, spread: 30 },
        envelope: { attack: 0.35, decay: 0.2, sustain: 0.85, release: 1.2 },
      }),
      0.16,
    ),
  pad: () =>
    polyVoice(
      new Tone.PolySynth(Tone.AMSynth, {
        harmonicity: 1.5,
        envelope: { attack: 0.7, decay: 0.4, sustain: 0.9, release: 2 },
      }),
      0.22,
    ),
  pluck: () =>
    polyVoice(
      new Tone.PolySynth(Tone.Synth, {
        oscillator: { type: "triangle" },
        envelope: { attack: 0.001, decay: 0.22, sustain: 0, release: 0.2 },
      }),
      0.35,
    ),
  brass: () =>
    polyVoice(
      new Tone.PolySynth(Tone.Synth, {
        oscillator: { type: "sawtooth" },
        envelope: { attack: 0.06, decay: 0.2, sustain: 0.7, release: 0.25 },
      }),
      0.2,
    ),
  sparkle: () =>
    polyVoice(
      new Tone.PolySynth(Tone.Synth, {
        oscillator: { type: "custom", partials: [1, 0, 0.3, 0, 0.1] },
        envelope: { attack: 0.002, decay: 0.18, sustain: 0.05, release: 0.25 },
      }),
      0.35,
    ),
  bell: () =>
    polyVoice(
      new Tone.PolySynth(Tone.FMSynth, {
        harmonicity: 3.01,
        modulationIndex: 10,
        envelope: { attack: 0.001, decay: 0.9, sustain: 0, release: 0.8 },
        modulationEnvelope: { attack: 0.001, decay: 0.4, sustain: 0, release: 0.4 },
      }),
      0.25,
    ),


  synth_bass: () =>
    mono({
      oscillator: { type: "sawtooth" },
      filter: { Q: 2, type: "lowpass", rolloff: -24 },
      envelope: { attack: 0.004, decay: 0.25, sustain: 0.5, release: 0.1 },
      filterEnvelope: { attack: 0.002, decay: 0.2, sustain: 0.25, release: 0.2, baseFrequency: 110, octaves: 3.5 },
    }, 0.5),
  live_bass: () =>
    // Finger-style electric: round triangle, quick thump, short release so notes don't smear.
    mono({
      oscillator: { type: "triangle" },
      filter: { Q: 1, type: "lowpass", rolloff: -24 },
      envelope: { attack: 0.006, decay: 0.35, sustain: 0.55, release: 0.07 },
      filterEnvelope: { attack: 0.003, decay: 0.16, sustain: 0.4, release: 0.2, baseFrequency: 180, octaves: 2.6 },
    }, 0.75),
  sub_bass: () =>
    mono({
      oscillator: { type: "sine" },
      envelope: { attack: 0.01, decay: 0.2, sustain: 0.9, release: 0.15 },
      filterEnvelope: { baseFrequency: 300, octaves: 0 },
    }, 0.7),
  acid_bass: () =>
    mono({
      oscillator: { type: "sawtooth" },
      filter: { Q: 12, type: "lowpass", rolloff: -24 },
      envelope: { attack: 0.002, decay: 0.2, sustain: 0.3, release: 0.05 },
      filterEnvelope: { attack: 0.002, decay: 0.14, sustain: 0.05, release: 0.1, baseFrequency: 180, octaves: 4.2 },
      portamento: 0.03,
    }, 0.4),
  slap_bass: () =>
    mono({
      oscillator: { type: "square" },
      filter: { Q: 3, type: "lowpass", rolloff: -24 },
      envelope: { attack: 0.002, decay: 0.15, sustain: 0.35, release: 0.06 },
      filterEnvelope: { attack: 0.001, decay: 0.08, sustain: 0.2, release: 0.1, baseFrequency: 300, octaves: 4 },
    }, 0.38),

  saw_lead: () =>
    mono({
      oscillator: { type: "fatsawtooth", count: 2, spread: 14 },
      filter: { Q: 1, type: "lowpass", rolloff: -12 },
      envelope: { attack: 0.01, decay: 0.2, sustain: 0.7, release: 0.2 },
      filterEnvelope: { attack: 0.01, decay: 0.3, sustain: 0.6, release: 0.3, baseFrequency: 800, octaves: 2.5 },
      portamento: 0.04,
    }, 0.3, true),
  square_lead: () =>
    mono({
      oscillator: { type: "square" },
      filter: { Q: 1, type: "lowpass", rolloff: -12 },
      envelope: { attack: 0.01, decay: 0.15, sustain: 0.6, release: 0.15 },
      filterEnvelope: { baseFrequency: 1200, octaves: 2 },
      portamento: 0.03,
    }, 0.25, true),
  flute: () =>
    mono({
      oscillator: { type: "custom", partials: [1, 0.15, 0.05] },
      envelope: { attack: 0.08, decay: 0.1, sustain: 0.85, release: 0.25 },
      filterEnvelope: { baseFrequency: 3000, octaves: 0 },
      portamento: 0.05,
    }, 0.5, true),
  whistle: () =>
    mono({
      oscillator: { type: "sine" },
      envelope: { attack: 0.04, decay: 0.1, sustain: 0.9, release: 0.2 },
      filterEnvelope: { baseFrequency: 5000, octaves: 0 },
      portamento: 0.06,
    }, 0.45, true),

  female_vocal: () => new FormantVoice("female"),
  male_vocal: () => new FormantVoice("male"),
  choir: () => new FormantVoice("choir"),

  kit_808: () => new DrumKit("kit_808"),
  kit_909: () => new DrumKit("kit_909"),
  kit_live: () => new DrumKit("kit_live"),
  kit_disco: () => new DrumKit("kit_disco"),

  tambourine: () => percussion("tambourine"),
  shaker: () => percussion("shaker"),
  clap: () => percussion("clap"),
  cowbell: () => percussion("cowbell"),
  conga: () => percussion("conga"),
  rimshot: () => percussion("rimshot"),
  open_hat: () => percussion("open_hat"),
};

/** The instrument's recorded samples if it has any (falling back to its synth patch), else the synth patch. */
export function createVoice(instrument: Instrument): Voice {
  const synth = VOICES[instrument]();
  const samples = sampleSourceFor(instrument);
  const voice = samples ? new SampledVoice(instrument, synth, samples) : synth;
  const shift = SOUNDS_UP[instrument];
  return shift ? transposed(voice, shift) : voice;
}

/** Instruments that sound above the written note (a whistle sits an octave up), in semitones. */
const SOUNDS_UP: Partial<Record<Instrument, number>> = { whistle: 12 };

function transposed(voice: Voice, semitones: number): Voice {
  return {
    output: voice.output,
    trigger(e, time, duration) {
      voice.trigger(e.kind === "note" ? { ...e, midis: e.midis.map((m) => m + semitones) } : e, time, duration);
    },
    setLyrics: voice.setLyrics?.bind(voice),
    dispose: () => voice.dispose(),
  };
}

type AnyPolySynth = Tone.PolySynth<Tone.Synth> | Tone.PolySynth<Tone.FMSynth> | Tone.PolySynth<Tone.AMSynth>;

/** Takes an already-built PolySynth so Tone's own option types check every patch. */
function polyVoice(synth: AnyPolySynth, level: number): Voice {
  const out = new Tone.Gain(level);
  synth.connect(out);
  synth.maxPolyphony = 24;
  return {
    output: out,
    trigger(e, time, duration) {
      if (e.kind === "note") synth.triggerAttackRelease(e.midis.map(midiToHz), duration, time, e.velocity);
    },
    dispose() {
      synth.dispose();
      out.dispose();
    },
  };
}

function mono(options: ConstructorParameters<typeof Tone.MonoSynth>[0], level: number, vibrato = false): Voice {
  const out = new Tone.Gain(level);
  const vib = vibrato ? new Tone.Vibrato({ frequency: 5.2, depth: 0.06 }).connect(out) : null;
  const synth = new Tone.MonoSynth(options).connect(vib ?? out);
  return {
    output: out,
    trigger(e, time, duration) {
      if (e.kind === "note") synth.triggerAttackRelease(midiToHz(e.midis[0]), duration, time, e.velocity);
    },
    dispose() {
      synth.dispose();
      vib?.dispose();
      out.dispose();
    },
  };
}

interface KitParams {
  kickOctaves: number;
  kickDecay: number;
  kickPitch: number;
  snareTone: number;
  snareDecay: number;
  hatDecay: number;
  roomy: boolean;
}

const KITS: Record<RoleInstrument<"drums">, KitParams> = {
  kit_909: { kickOctaves: 5, kickDecay: 0.45, kickPitch: 45, snareTone: 190, snareDecay: 0.18, hatDecay: 0.05, roomy: false },
  kit_808: { kickOctaves: 7, kickDecay: 1.2, kickPitch: 38, snareTone: 170, snareDecay: 0.14, hatDecay: 0.04, roomy: false },
  kit_disco: { kickOctaves: 4, kickDecay: 0.3, kickPitch: 52, snareTone: 210, snareDecay: 0.16, hatDecay: 0.06, roomy: false },
  kit_live: { kickOctaves: 3.5, kickDecay: 0.35, kickPitch: 55, snareTone: 200, snareDecay: 0.28, hatDecay: 0.08, roomy: true },
};

class DrumKit implements Voice {
  readonly output = new Tone.Gain(0.9);
  private readonly p: KitParams;
  private readonly kick: Tone.MembraneSynth;
  private readonly snareBody: Tone.MembraneSynth;
  private readonly snareNoise: Tone.NoiseSynth;
  private readonly clap: Tone.NoiseSynth;
  private readonly hat: Tone.MetalSynth;
  private readonly openHat: Tone.MetalSynth;
  private readonly toms: Tone.MembraneSynth;
  private readonly nodes: Tone.ToneAudioNode[] = [];

  constructor(kit: RoleInstrument<"drums">) {
    this.p = KITS[kit];
    const room = this.p.roomy ? this.keep(new Tone.Freeverb({ roomSize: 0.45, dampening: 3500, wet: 0.18 }).connect(this.output)) : this.output;

    this.kick = this.keep(
      new Tone.MembraneSynth({
        pitchDecay: 0.045,
        octaves: this.p.kickOctaves,
        envelope: { attack: 0.001, decay: this.p.kickDecay, sustain: 0, release: 0.1 },
      }).connect(this.output),
    );
    this.snareBody = this.keep(
      new Tone.MembraneSynth({ pitchDecay: 0.02, octaves: 1.5, envelope: { attack: 0.001, decay: 0.12, sustain: 0 } }).connect(room),
    );
    const snareFilter = this.keep(new Tone.Filter({ type: "highpass", frequency: 1400 }).connect(room));
    this.snareNoise = this.keep(
      new Tone.NoiseSynth({ noise: { type: "white" }, envelope: { attack: 0.001, decay: this.p.snareDecay, sustain: 0 } }).connect(snareFilter),
    );
    this.clap = makeClap(room, (n) => this.keep(n), 0.16);
    const hatFilter = this.keep(new Tone.Filter({ type: "highpass", frequency: 7000 }).connect(room));
    this.hat = this.keep(
      new Tone.MetalSynth({
        harmonicity: 5.1,
        modulationIndex: 32,
        resonance: 5000,
        octaves: 1.5,
        envelope: { attack: 0.001, decay: this.p.hatDecay, release: 0.01 },
      }).connect(hatFilter),
    );
    this.openHat = this.keep(makeOpenHat(0.32).connect(hatFilter));
    this.hat.volume.value = -16;
    this.openHat.volume.value = -18;
    this.toms = this.keep(
      new Tone.MembraneSynth({ pitchDecay: 0.06, octaves: 2, envelope: { attack: 0.001, decay: 0.4, sustain: 0 } }).connect(room),
    );
    this.snareBody.volume.value = -8;
    this.snareNoise.volume.value = -10;
    this.clap.volume.value = -8;
  }

  trigger(e: StepEvent, time: number) {
    if (e.kind === "hit") this.hit(e.hit, time, e.velocity);
  }

  private hit(hit: DrumHit, time: number, velocity: number) {
    const v = this.p.roomy ? velocity : 0.4 + velocity * 0.6;
    switch (hit) {
      case "kick":
        this.kick.triggerAttackRelease(this.p.kickPitch, 0.1, time, v);
        break;
      case "snare":
        this.snareBody.triggerAttackRelease(this.p.snareTone, 0.08, time, v);
        this.snareNoise.triggerAttackRelease(0.1, time, v);
        break;
      case "clap":
        playClap(this.clap, time, v);
        break;
      case "chh":
        this.hat.triggerAttackRelease(300, 0.03, time, v);
        break;
      case "ohh":
        this.openHat.triggerAttackRelease(300, 0.25, time, v);
        break;
      case "tom_high":
        this.toms.triggerAttackRelease(190, 0.2, time, v);
        break;
      case "tom_mid":
        this.toms.triggerAttackRelease(140, 0.2, time, v);
        break;
      case "tom_low":
        this.toms.triggerAttackRelease(100, 0.25, time, v);
        break;
      case "perc":
        break;
    }
  }

  dispose() {
    for (const n of this.nodes) n.dispose();
    this.output.dispose();
  }

  private keep<T extends Tone.ToneAudioNode>(node: T): T {
    this.nodes.push(node);
    return node;
  }
}

/** A clap: band-passed noise, played as a few bursts a few ms apart. */
function makeClap(dest: Tone.InputNode, keep: <T extends Tone.ToneAudioNode>(n: T) => T, decay: number): Tone.NoiseSynth {
  const bp = keep(new Tone.Filter({ type: "bandpass", frequency: 1300, Q: 0.9 }).connect(dest));
  return keep(new Tone.NoiseSynth({ noise: { type: "white" }, envelope: { attack: 0.001, decay, sustain: 0 } }).connect(bp));
}

function playClap(clap: Tone.NoiseSynth, time: number, v: number) {
  clap.triggerAttackRelease(0.01, time, v * 0.7);
  clap.triggerAttackRelease(0.01, time + 0.011, v * 0.6);
  clap.triggerAttackRelease(0.12, time + 0.022, v);
}

function makeOpenHat(decay: number): Tone.MetalSynth {
  return new Tone.MetalSynth({ harmonicity: 5.1, modulationIndex: 32, resonance: 5000, octaves: 1.5, envelope: { attack: 0.001, decay, release: 0.05 } });
}

function percussion(instrument: RoleInstrument<"perc">): Voice {
  const out = new Tone.Gain(0.8);
  const nodes: Tone.ToneAudioNode[] = [];
  const keep = <T extends Tone.ToneAudioNode>(n: T) => (nodes.push(n), n);
  let trigger: (time: number, velocity: number, accent: boolean) => void;

  switch (instrument) {
    case "tambourine": {
      const hp = keep(new Tone.Filter({ type: "highpass", frequency: 5500 }).connect(out));
      const jingle = keep(
        new Tone.MetalSynth({
          harmonicity: 7.3,
          modulationIndex: 22,
          resonance: 7500,
          octaves: 1,
          envelope: { attack: 0.002, decay: 0.12, release: 0.05 },
        }).connect(hp),
      );
      const shake = keep(new Tone.NoiseSynth({ noise: { type: "white" }, envelope: { attack: 0.004, decay: 0.07, sustain: 0 } }).connect(hp));
      jingle.volume.value = -14;
      shake.volume.value = -12;
      trigger = (time, v) => {
        jingle.triggerAttackRelease(620, 0.08, time, v);
        shake.triggerAttackRelease(0.06, time, v);
      };
      break;
    }
    case "shaker": {
      const hp = keep(new Tone.Filter({ type: "highpass", frequency: 4500 }).connect(out));
      const noise = keep(new Tone.NoiseSynth({ noise: { type: "white" }, envelope: { attack: 0.012, decay: 0.05, sustain: 0 } }).connect(hp));
      noise.volume.value = -10;
      trigger = (time, v) => noise.triggerAttackRelease(0.04, time, v);
      break;
    }
    case "clap": {
      const clap = makeClap(out, keep, 0.15);
      clap.volume.value = -6;
      trigger = (time, v) => playClap(clap, time, v);
      break;
    }
    case "cowbell": {
      const bp = keep(new Tone.Filter({ type: "bandpass", frequency: 800, Q: 1.5 }).connect(out));
      const bell = keep(
        new Tone.PolySynth(Tone.Synth, { oscillator: { type: "square" }, envelope: { attack: 0.001, decay: 0.3, sustain: 0, release: 0.05 } }).connect(bp),
      );
      bell.volume.value = -14;
      trigger = (time, v) => bell.triggerAttackRelease([545, 815], 0.1, time, v);
      break;
    }
    case "conga": {
      const drum = keep(new Tone.MembraneSynth({ pitchDecay: 0.008, octaves: 2, envelope: { attack: 0.001, decay: 0.25, sustain: 0 } }).connect(out));
      trigger = (time, v, accent) => drum.triggerAttackRelease(accent ? 330 : 220, 0.1, time, v);
      break;
    }
    case "rimshot": {
      const rim = keep(
        new Tone.MetalSynth({ harmonicity: 3, modulationIndex: 10, resonance: 2000, octaves: 0.5, envelope: { attack: 0.001, decay: 0.04, release: 0.02 } }).connect(out),
      );
      rim.volume.value = -10;
      trigger = (time, v) => rim.triggerAttackRelease(1700, 0.02, time, v);
      break;
    }
    case "open_hat": {
      const hp = keep(new Tone.Filter({ type: "highpass", frequency: 7000 }).connect(out));
      const hat = keep(makeOpenHat(0.3).connect(hp));
      hat.volume.value = -16;
      trigger = (time, v) => hat.triggerAttackRelease(300, 0.2, time, v);
      break;
    }
  }

  return {
    output: out,
    trigger(e, time) {
      if (e.kind === "hit") trigger(time, e.velocity, e.velocity > 0.85);
    },
    dispose() {
      for (const n of nodes) n.dispose();
      out.dispose();
    },
  };
}
