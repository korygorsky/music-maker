// Plays the song: a 16th-note clock asks each track's pattern what to play, and each track runs
// through its own effects chain into a shared reverb, delay and master bus.
import * as Tone from "tone";
import { emptySong, trackLyrics } from "../song/model";
import { eventsAt, type StepEvent } from "../song/patterns";
import type { Fx, Instrument, MelodyTake, Role, Song, Track } from "../song/schema";
import { createVoice, type Voice } from "./instruments";

/** An event as it was played, for the visuals. */
export type PlayedNote = StepEvent & { trackId: string; role: Role; duration: number };

type NoteListener = (note: PlayedNote) => void;

interface Bus {
  input: Tone.Gain;
  reverb: Tone.ToneAudioNode;
  delay: Tone.FeedbackDelay;
}

const DUCKED_GAIN = 0.32; // about -10 dB

export class Engine {
  readonly analyser: Tone.Analyser;
  private song: Song = emptySong();
  private takes = new Map<string, MelodyTake>();
  private readonly channels = new Map<string, Channel>();
  private readonly noteListeners = new Set<NoteListener>();
  private readonly bus: Bus;
  private readonly output = new Tone.Gain(1).toDestination();
  private lastStep = 0;

  constructor() {
    const limiter = new Tone.Limiter(-1).connect(this.output);
    const comp = new Tone.Compressor({ threshold: -16, ratio: 3, attack: 0.01, release: 0.2 }).connect(limiter);
    const input = new Tone.Gain(0.8).connect(comp);
    this.analyser = new Tone.Analyser("fft", 64);
    input.connect(this.analyser);
    const reverb = new Tone.Reverb({ decay: 3.2, preDelay: 0.02, wet: 1 }).connect(input);
    const delay = new Tone.FeedbackDelay({ delayTime: "8n.", feedback: 0.38, wet: 1 }).connect(input);
    delay.connect(new Tone.Gain(0.25).connect(reverb));
    this.bus = { input, reverb, delay };

    const transport = Tone.getTransport();
    transport.bpm.value = this.song.bpm;
    transport.scheduleRepeat((time) => this.tick(time), "16n", 0);
  }

  async start() {
    await Tone.start();
    if (this.song.playing && Tone.getTransport().state !== "started") Tone.getTransport().start("+0.05");
  }

  update(song: Song, takes: readonly MelodyTake[]) {
    this.song = song;
    this.takes = new Map(takes.map((t) => [t.id, t]));

    const transport = Tone.getTransport();
    if (Math.abs(transport.bpm.value - song.bpm) > 0.01) {
      transport.bpm.rampTo(song.bpm, 0.4);
      this.bus.delay.delayTime.rampTo((60 / song.bpm) * 0.75, 0.4);
    }

    const ids = new Set(song.tracks.map((t) => t.id));
    for (const [id, channel] of this.channels) {
      if (!ids.has(id)) {
        channel.dispose();
        this.channels.delete(id);
      }
    }
    for (const track of song.tracks) {
      const lyrics = trackLyrics(track, takes);
      const existing = this.channels.get(track.id);
      if (existing) existing.apply(track, lyrics);
      else this.channels.set(track.id, new Channel(track, lyrics, this.bus));
    }

    if (song.playing && transport.state !== "started" && Tone.getContext().state === "running") transport.start("+0.05");
    if (!song.playing && transport.state === "started") transport.stop();
  }

  onNote(listener: NoteListener): () => void {
    this.noteListeners.add(listener);
    return () => this.noteListeners.delete(listener);
  }

  get bpm(): number {
    return this.song.bpm;
  }

  get currentStep(): number {
    return this.lastStep;
  }

  /** Turns the music down while someone sings (about -10 dB), so the speakers bleed less into the mic
   * and the pitch tracker hears the voice. The visuals still follow the full mix. */
  duck(on: boolean, at?: number) {
    this.output.gain.cancelScheduledValues(at ?? Tone.now());
    this.output.gain.rampTo(on ? DUCKED_GAIN : 1, 0.15, at);
  }

  barSeconds(): number {
    return (60 / this.song.bpm) * 4;
  }

  /** Audio-clock time and transport bar number of the next bar line at least `minLead` seconds away. */
  nextBar(minLead: number): { time: number; bar: number } {
    const transport = Tone.getTransport();
    const now = Tone.getContext().currentTime;
    let time = transport.nextSubdivision("1m");
    if (!time || time <= now) time = now + this.barSeconds();
    while (time - now < minLead) time += this.barSeconds();
    const bar = Math.round(transport.getTicksAtTime(time) / (transport.PPQ * 4));
    return { time, bar };
  }

  private tick(time: number) {
    const transport = Tone.getTransport();
    const absStep = Math.round(transport.getTicksAtTime(time) / (transport.PPQ / 4));
    const stepSeconds = 60 / transport.bpm.value / 4;
    const now = Tone.getContext().currentTime;
    const draw = Tone.getDraw();
    this.lastStep = absStep;

    for (const track of this.song.tracks) {
      const channel = this.channels.get(track.id);
      if (!channel) continue;
      try {
        for (const e of eventsAt(track, { song: this.song, absStep, takes: this.takes })) {
          const at = Math.max(time + e.offset * stepSeconds, now + 0.005);
          const duration = e.kind === "note" ? Math.max(0.03, e.len * stepSeconds) : 0.1;
          channel.voice.trigger(e, at, duration);
          const played: PlayedNote = { ...e, trackId: track.id, role: track.role, duration };
          draw.schedule(() => this.noteListeners.forEach((l) => l(played)), at);
        }
      } catch (err) {
        console.error(`track ${track.id} failed at step ${absStep}`, err);
      }
    }
  }
}

/** An insert effect on one channel: its nodes in signal order, and how a 0-1 amount sets them. */
interface Insert {
  readonly nodes: Tone.ToneAudioNode[];
  set(amount: number): void;
}

interface InsertSpec {
  key: keyof Fx;
  create(): Insert;
}

const DISTORTION: InsertSpec = {
  key: "distortion",
  create() {
    const d = new Tone.Distortion({ distortion: 0.4 });
    return {
      nodes: [d],
      set(a) {
        d.distortion = 0.2 + a * 0.7;
        d.wet.value = Math.min(1, a * 1.5);
      },
    };
  },
};

const MODULATION: InsertSpec[] = [
  {
    key: "phaser",
    create() {
      const p = new Tone.Phaser({ frequency: 0.45, octaves: 3.5, baseFrequency: 380, Q: 6 });
      return { nodes: [p], set: (a) => (p.wet.value = 0.3 + a * 0.7) };
    },
  },
  {
    key: "chorus",
    create() {
      const c = new Tone.Chorus({ frequency: 1.4, delayTime: 3.5, depth: 0.7 }).start();
      return { nodes: [c], set: (a) => (c.wet.value = a) };
    },
  },
  {
    key: "leslie",
    // A rotary speaker: the horn's doppler (vibrato), its swing past you (tremolo + pan). Fast "tremolo" speed.
    create() {
      const vibrato = new Tone.Vibrato({ frequency: 6.4, depth: 0.05 });
      const tremolo = new Tone.Tremolo({ frequency: 6.4, depth: 0.4 }).start();
      const panner = new Tone.AutoPanner({ frequency: 6.4, depth: 0.5 }).start();
      return {
        nodes: [vibrato, tremolo, panner],
        set(a) {
          vibrato.depth.value = 0.02 + a * 0.08;
          tremolo.depth.value = 0.15 + a * 0.45;
          panner.depth.value = 0.2 + a * 0.6;
        },
      };
    },
  },
];

/** At or below this amount an effect is left out of the chain. */
const OFF = 0.01;

/** One track's instrument and effects. Effects with zero amount are left out of the chain entirely. */
class Channel {
  voice: Voice;
  private instrument: Instrument;
  private readonly volume = new Tone.Gain(0);
  private readonly reverbSend = new Tone.Gain(0);
  private readonly delaySend = new Tone.Gain(0);
  private readonly filter = new Tone.Filter({ type: "lowpass", frequency: 20000, rolloff: -12, Q: 0.7 });
  private readonly inserts = new Map<keyof Fx, Insert>();
  private chain: Tone.ToneAudioNode[] = [];
  private chainKey: string | null = null;

  constructor(track: Track, lyrics: string | null, bus: Bus) {
    this.instrument = track.instrument;
    this.voice = createVoice(track.instrument);
    this.volume.connect(bus.input);
    this.volume.connect(this.reverbSend);
    this.volume.connect(this.delaySend);
    this.reverbSend.connect(bus.reverb);
    this.delaySend.connect(bus.delay);
    this.apply(track, lyrics);
  }

  apply(track: Track, lyrics: string | null) {
    if (track.instrument !== this.instrument) {
      const old = this.voice;
      this.voice = createVoice(track.instrument);
      this.instrument = track.instrument;
      this.chainKey = null; // force rewiring for the new voice
      setTimeout(() => old.dispose(), 2500); // let its notes ring out
    }
    this.voice.setLyrics?.(lyrics);

    const { fx } = track;
    this.volume.gain.rampTo(track.volume ** 1.6, 0.1);
    this.reverbSend.gain.rampTo(fx.reverb * 0.8, 0.1);
    this.delaySend.gain.rampTo(fx.delay * 0.6, 0.1);
    this.filter.frequency.rampTo(150 * (20000 / 150) ** fx.filter, 0.15);

    // Drive goes before the tone filter, modulation after it.
    const pre = this.activeInserts([DISTORTION], fx);
    const post = this.activeInserts(MODULATION, fx);
    const key = [...pre, ...post].map((i) => i.key).join(">");
    if (key !== this.chainKey) this.rewire([...pre.flatMap((i) => i.nodes), this.filter, ...post.flatMap((i) => i.nodes)], key);
  }

  /** Creates or retunes each effect that is on, and returns those in order. */
  private activeInserts(specs: InsertSpec[], fx: Fx): (Insert & { key: keyof Fx })[] {
    return specs.flatMap((spec) => {
      const amount = fx[spec.key];
      if (amount <= OFF) return [];
      let insert = this.inserts.get(spec.key);
      if (!insert) this.inserts.set(spec.key, (insert = spec.create()));
      insert.set(amount);
      return [{ ...insert, key: spec.key }];
    });
  }

  private rewire(active: Tone.ToneAudioNode[], key: string) {
    for (const node of this.chain) node.disconnect();
    this.voice.output.disconnect();
    const nodes = [this.voice.output, ...active];
    for (let i = 0; i < nodes.length - 1; i++) nodes[i].connect(nodes[i + 1]);
    nodes[nodes.length - 1].connect(this.volume);
    this.chain = active;
    this.chainKey = key;
  }

  dispose() {
    this.volume.gain.rampTo(0, 0.05);
    setTimeout(() => {
      this.voice.dispose();
      for (const node of [this.filter, this.volume, this.reverbSend, this.delaySend]) node.dispose();
      for (const insert of this.inserts.values()) insert.nodes.forEach((n) => n.dispose());
    }, 200);
  }
}
