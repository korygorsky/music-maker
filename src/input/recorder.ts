// Records a sung melody over the loop: counts in to the next bar, tracks pitch for N bars,
// then quantizes what it heard into a take that lines up with the chords it was sung over.
import { rawAudioContext } from "../audio/context";
import type { Engine } from "../audio/engine";
import type { MelodyNote, MelodyTake } from "../song/schema";
import { hzToMidi } from "../song/theory";
import { STEPS_PER_BAR } from "../song/patterns";
import { beatLabel, levelMeter, NoteSegmenter, quantize, rms, voicedPitch } from "./pitch";

export interface LiveReading {
  midi: number; // rounded
  hz: number;
  cents: number; // how far off the nearest note
  level: number; // 0-1, for a meter
  noteSeconds: number; // how long the current note has been held
  beat: string; // "1/8." etc.
}

export interface RecordProgress {
  onCountIn(beatsLeft: number): void;
  /** Called every poll while recording, whether or not a note is heard. */
  onRecording(progress: { barsDone: number; bars: number; seconds: number; totalSeconds: number }): void;
  onLive(reading: LiveReading | null): void;
}

/** A sung melody before it becomes a take: the session gives it an id and the words. */
export type RecordedMelody = Omit<MelodyTake, "id" | "lyrics">;

export class MelodyRecorder {
  private stream: MediaStream | null = null;
  private source: MediaStreamAudioSourceNode | null = null;
  private analyser: AnalyserNode | null = null;
  private wanted: string | null = null; // the input picked, or null for the system default
  private muted = false;
  private timer: number | undefined;
  private finish: ((melody: RecordedMelody | null) => void) | null = null;

  constructor(private readonly engine: Engine) {}

  /** What the mic hears, once it's open (for the meter). */
  get input(): AnalyserNode | null {
    return this.analyser;
  }

  get recording(): boolean {
    return this.finish !== null;
  }

  /** The id of the input in use (from the browser, so "default" resolves to a real one), once open. */
  get deviceId(): string | null {
    return this.stream?.getAudioTracks()[0]?.getSettings().deviceId ?? null;
  }

  /** Mute: the mic still runs (so unmuting is instant) but everything it hears is silence. */
  setMuted(muted: boolean) {
    this.muted = muted;
    this.stream?.getAudioTracks().forEach((t) => (t.enabled = !muted));
  }

  get isMuted(): boolean {
    return this.muted;
  }

  async ensureMic(): Promise<void> {
    if (!this.stream) await this.open();
  }

  /** Switches to another input (null: the system default). Takes effect at once, mid-recording too: the
   * analyser stays, only what feeds it changes. Falls back to the default if that input is gone. */
  async useDevice(deviceId: string | null): Promise<void> {
    this.wanted = deviceId;
    await this.open();
  }

  private async open() {
    // Echo cancellation keeps the speakers out of the pitch tracker; the others would distort the voice.
    const audio = (deviceId: string | null): MediaTrackConstraints => ({
      echoCancellation: true,
      noiseSuppression: false,
      autoGainControl: false,
      ...(deviceId ? { deviceId: { exact: deviceId } } : {}),
    });
    let stream: MediaStream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({ audio: audio(this.wanted) });
    } catch (err) {
      if (!this.wanted || !(err instanceof Error) || err.name !== "OverconstrainedError") throw err;
      this.wanted = null; // unplugged since it was picked
      stream = await navigator.mediaDevices.getUserMedia({ audio: audio(null) });
    }
    this.source?.disconnect();
    this.stream?.getTracks().forEach((t) => t.stop());
    const ctx = rawAudioContext();
    if (!this.analyser) {
      this.analyser = ctx.createAnalyser();
      this.analyser.fftSize = 2048;
    }
    stream.getAudioTracks().forEach((t) => (t.enabled = !this.muted));
    this.stream = stream;
    this.source = ctx.createMediaStreamSource(stream);
    this.source.connect(this.analyser);
  }

  /**
   * Counts in to the next bar and records `bars` bars. Resolves with the melody, or null if cancelled.
   * Rejects if the microphone can't be opened.
   */
  async record(bars: number, progress: RecordProgress): Promise<RecordedMelody | null> {
    if (this.recording) return null;
    try {
      await this.ensureMic();
    } catch (err) {
      throw new Error(`Microphone unavailable: ${err instanceof Error ? err.message : err}`);
    }
    const analyser = this.analyser!;
    const ctx = rawAudioContext();
    const beat = this.engine.barSeconds() / 4;
    const { time: start, bar: startBar } = this.engine.nextBar(beat * 2.5);
    const end = start + bars * this.engine.barSeconds();
    const bpm = this.engine.bpm;
    const totalSteps = bars * STEPS_PER_BAR;
    // You sing along to what you hear, which reaches you `outputLatency` late; the mic adds a little more.
    const latency = (ctx.outputLatency || ctx.baseLatency || 0) + 0.01;
    const segmenter = new NoteSegmenter();
    const buf = new Float32Array(analyser.fftSize);

    return new Promise((resolve) => {
      // The music dips from the first sung bar (the count-in stays full so the beat is easy to hear).
      this.engine.duck(true, start);
      this.finish = (melody) => {
        window.clearInterval(this.timer);
        this.finish = null;
        this.engine.duck(false);
        progress.onLive(null);
        resolve(melody);
      };

      const poll = () => {
        const now = ctx.currentTime;
        const t = now - latency;
        analyser.getFloatTimeDomainData(buf);
        const level = rms(buf);
        const hz = voicedPitch(buf, ctx.sampleRate, level);

        if (now < start) progress.onCountIn(Math.ceil((start - now) / beat));
        else
          progress.onRecording({
            barsDone: Math.min(bars, Math.floor((now - start) / this.engine.barSeconds())),
            bars,
            seconds: Math.min(now, end) - start,
            totalSeconds: end - start,
          });

        if (t >= start - 0.05 && t <= end) segmenter.push({ time: t, hz, level });
        const current = segmenter.current();
        if (hz) {
          const midi = hzToMidi(hz);
          const held = current ? t - current.start : 0;
          progress.onLive({
            midi: Math.round(midi),
            hz,
            cents: Math.round((midi - Math.round(midi)) * 100),
            level: levelMeter(level),
            noteSeconds: held,
            beat: beatLabel(Math.max(1, Math.round(held / (60 / bpm / 4)))),
          });
        } else progress.onLive(null);

        if (now > end + latency + 0.05) {
          segmenter.flush(end);
          const notes: MelodyNote[] = quantize(segmenter.notes(), start, bpm, totalSteps);
          this.finish?.({ bars, startBar, notes });
        }
      };
      this.timer = window.setInterval(poll, 12);
    });
  }

  cancel() {
    this.finish?.(null);
  }
}
