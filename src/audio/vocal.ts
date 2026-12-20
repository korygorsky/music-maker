// A formant "singer": a buzzy source shaped by vowel resonances, gliding between notes.
// It sings the vowels of the words you sang, one syllable per note. It is a synth voice,
// closer to a vocoder than a person, but it follows your melody and your words.
import * as Tone from "tone";
import type { StepEvent } from "../song/patterns";
import { midiToHz } from "../song/theory";
import { lyricsToVowels, type Vowel } from "./vowels";
import type { Voice } from "./instruments";

type Register = "female" | "male" | "choir";

// [frequency Hz, level dB] for the first four formants (classic soprano and tenor tables).
const FORMANTS: Record<"female" | "male", Record<Vowel, [number, number][]>> = {
  female: {
    a: [[800, 0], [1150, -6], [2900, -32], [3900, -20]],
    e: [[350, 0], [2000, -20], [2800, -15], [3600, -40]],
    i: [[270, 0], [2140, -12], [2950, -26], [3900, -26]],
    o: [[450, 0], [800, -11], [2830, -22], [3800, -22]],
    u: [[325, 0], [700, -16], [2700, -35], [3800, -40]],
  },
  male: {
    a: [[650, 0], [1080, -6], [2650, -7], [2900, -8]],
    e: [[400, 0], [1700, -14], [2600, -12], [3200, -14]],
    i: [[290, 0], [1870, -15], [2800, -18], [3250, -20]],
    o: [[400, 0], [800, -10], [2600, -12], [2800, -12]],
    u: [[350, 0], [600, -20], [2700, -17], [2900, -14]],
  },
};
const BANDWIDTHS = [80, 90, 120, 130];

export class FormantVoice implements Voice {
  readonly output = new Tone.Gain(1.2);
  private readonly amp = new Tone.Gain(0);
  private readonly oscs: Tone.Oscillator[] = [];
  private readonly filters: Tone.Filter[] = [];
  private readonly levels: Tone.Gain[] = [];
  private readonly nodes: Tone.ToneAudioNode[] = [];
  private readonly table: Record<Vowel, [number, number][]>;
  private vowels: Vowel[] = ["a"];

  constructor(register: Register) {
    this.table = FORMANTS[register === "male" ? "male" : "female"];
    const source = this.keep(new Tone.Gain(0.5));
    const detunes = register === "choir" ? [-12, 0, 11] : [0];
    for (const detune of detunes) {
      const osc = this.keep(new Tone.Oscillator({ type: "sawtooth", frequency: 220, detune }).connect(source));
      const vibrato = this.keep(new Tone.LFO({ frequency: 5.3 + detune / 40, min: detune - 22, max: detune + 22 }));
      vibrato.connect(osc.detune);
      vibrato.start();
      osc.start();
      this.oscs.push(osc);
    }
    const breath = this.keep(new Tone.Noise("pink"));
    breath.connect(this.keep(new Tone.Gain(register === "male" ? 0.02 : 0.05)).connect(source));
    breath.start();

    const formantScale = register === "male" ? 1 : 1.04;
    const sum = this.keep(new Tone.Gain(1)).connect(this.amp);
    BANDWIDTHS.forEach((bw, i) => {
      const [f, db] = this.table.a[i];
      const filter = this.keep(new Tone.Filter({ type: "bandpass", frequency: f * formantScale, Q: (f / bw) * 0.9 }));
      const level = this.keep(new Tone.Gain(Tone.dbToGain(db)));
      source.connect(filter);
      filter.connect(level);
      level.connect(sum);
      this.filters.push(filter);
      this.levels.push(level);
    });
    this.amp.connect(this.output);
  }

  setLyrics(lyrics: string | null) {
    this.vowels = lyricsToVowels(lyrics ?? "");
  }

  trigger(e: StepEvent, time: number, duration: number) {
    if (e.kind !== "note") return;
    const { velocity, index = 0 } = e;
    const hz = midiToHz(e.midis[0]);
    for (const osc of this.oscs) osc.frequency.setTargetAtTime(hz, time, 0.022);
    const vowel = this.vowels[index % this.vowels.length];
    this.table[vowel].forEach(([f, db], i) => {
      this.filters[i].frequency.setTargetAtTime(f, time, 0.03);
      this.levels[i].gain.setTargetAtTime(Tone.dbToGain(db), time, 0.03);
    });
    this.amp.gain.setTargetAtTime(0.25 + velocity * 0.75, time, 0.018);
    this.amp.gain.setTargetAtTime(0, time + Math.max(0.05, duration * 0.92), 0.05);
  }

  dispose() {
    for (const n of this.nodes) n.dispose();
    this.amp.dispose();
    this.output.dispose();
  }

  private keep<T extends Tone.ToneAudioNode>(node: T): T {
    this.nodes.push(node);
    return node;
  }
}
