// The microphone: which input is open, whether it's muted, and what it hears (an analyser). Everything that
// listens to the mic (the recorder, the meter) goes through here, and hears about every change, however it
// came about: opened at Start or by a first recording, another input picked, one unplugged, muted.
// Voice commands are separate: the browser's speech recognition always uses the system's default input.
import type { KeyValueStore } from "../app/library";
import { rawAudioContext } from "../audio/context";

/** An input to choose from. "default" is the system's default input, whatever that is at the moment. */
export interface MicInput {
  id: string;
  label: string;
}

export const DEFAULT_INPUT = "default";

export type MicStatus =
  | { state: "closed"; muted: boolean }
  | { state: "open"; analyser: AnalyserNode; deviceId: string; inputs: MicInput[]; muted: boolean }
  | { state: "blocked"; reason: string; muted: boolean };

const CHOICE_KEY = "music-maker.mic";

export class Microphone {
  private stream: MediaStream | null = null;
  private source: MediaStreamAudioSourceNode | null = null;
  private analyserNode: AnalyserNode | null = null;
  private deviceId = DEFAULT_INPUT;
  private inputs: MicInput[] = [];
  private muted = false;
  private blockedReason: string | null = null;
  private queue: Promise<unknown> = Promise.resolve(); // opens run one at a time, in the order asked for
  private readonly listeners = new Set<(status: MicStatus) => void>();

  constructor(private readonly store: KeyValueStore) {
    navigator.mediaDevices?.addEventListener("devicechange", () => void this.devicesChanged());
  }

  /** Hear about every change, starting with how things stand now. Returns a function that stops listening. */
  subscribe(listener: (status: MicStatus) => void): () => void {
    this.listeners.add(listener);
    listener(this.status);
    return () => this.listeners.delete(listener);
  }

  get status(): MicStatus {
    if (this.stream && this.analyserNode) {
      return { state: "open", analyser: this.analyserNode, deviceId: this.deviceId, inputs: this.inputs, muted: this.muted };
    }
    if (this.blockedReason !== null) return { state: "blocked", reason: this.blockedReason, muted: this.muted };
    return { state: "closed", muted: this.muted };
  }

  get isMuted(): boolean {
    return this.muted;
  }

  /** Opens the input picked last time (or the default), unless the mic is already open. Rejects if the
   * browser won't open any. */
  async open(): Promise<AnalyserNode> {
    await this.enqueue(async () => {
      if (!this.stream) await this.openDevice(this.store.getItem(CHOICE_KEY) ?? DEFAULT_INPUT, false);
    });
    return this.analyserNode!; // set by any open that succeeded; a failed one rejected above
  }

  /**
   * Switches to an input and remembers it. Takes effect at once, mid-recording too: the analyser stays,
   * only what feeds it changes. Falls back to the default if that input is gone. Switches run in the order
   * asked for, so the last one picked is the one that ends up open. If it fails, the input in use stays.
   */
  use(deviceId: string): Promise<void> {
    return this.enqueue(() => this.openDevice(deviceId, true));
  }

  private enqueue(job: () => Promise<void>): Promise<void> {
    const run = this.queue.then(job);
    this.queue = run.catch(() => {});
    return run;
  }

  private async openDevice(deviceId: string, remember: boolean) {
    let stream: MediaStream;
    let opened = deviceId;
    try {
      try {
        stream = await getUserMedia(deviceId);
      } catch (err) {
        if (deviceId === DEFAULT_INPUT || !(err instanceof Error) || err.name !== "OverconstrainedError") throw err;
        opened = DEFAULT_INPUT; // unplugged since it was picked
        stream = await getUserMedia(DEFAULT_INPUT);
      }
    } catch (err) {
      // Nothing open: the mic is blocked. Something open: it stays, and the menu goes back to it.
      if (!this.stream) this.blockedReason = describe(err);
      this.emit();
      throw err;
    }
    this.swapIn(stream, opened);
    if (remember) {
      try {
        this.store.setItem(CHOICE_KEY, opened);
      } catch {
        // Storage full or blocked: the pick works, it just isn't remembered.
      }
    }
    this.inputs = await listInputs();
    this.emit();
  }

  /** The input in use went away (unplugged, taken by another app): let go of it, then try the default. */
  private lost(stream: MediaStream) {
    if (this.stream !== stream) return;
    this.source?.disconnect();
    this.stream.getTracks().forEach((t) => t.stop());
    this.stream = null;
    this.source = null;
    void this.enqueue(() => this.openDevice(DEFAULT_INPUT, false)).catch(() => {}); // a failure shows as NO MIC
  }

  /** Mute: the mic stays open (so unmuting is instant) but everything it hears is silence. */
  setMuted(muted: boolean) {
    this.muted = muted;
    this.stream?.getAudioTracks().forEach((t) => (t.enabled = !muted));
    this.emit();
  }

  private swapIn(stream: MediaStream, deviceId: string) {
    this.source?.disconnect();
    this.stream?.getTracks().forEach((t) => t.stop());
    const ctx = rawAudioContext();
    if (!this.analyserNode) {
      this.analyserNode = ctx.createAnalyser();
      this.analyserNode.fftSize = 2048;
    }
    for (const track of stream.getAudioTracks()) {
      track.enabled = !this.muted;
      // The input was unplugged (or taken away): go back to the default rather than record silence.
      track.addEventListener("ended", () => this.lost(stream));
    }
    this.stream = stream;
    this.deviceId = deviceId;
    this.blockedReason = null;
    this.source = ctx.createMediaStreamSource(stream);
    this.source.connect(this.analyserNode);
  }

  private async devicesChanged() {
    if (!this.stream) return;
    this.inputs = await listInputs();
    // The input in use disappeared without its track ending (some browsers): fall back to the default.
    if (this.deviceId !== DEFAULT_INPUT && !this.inputs.some((i) => i.id === this.deviceId)) {
      this.lost(this.stream);
      return;
    }
    this.emit();
  }

  private emit() {
    const status = this.status;
    for (const listener of this.listeners) listener(status);
  }
}

function describe(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

function getUserMedia(deviceId: string): Promise<MediaStream> {
  // Missing outside a secure context (http:// on another machine): say so rather than a TypeError.
  if (!navigator.mediaDevices) return Promise.reject(new Error("the browser only allows the mic on https or localhost"));
  return navigator.mediaDevices.getUserMedia({
    audio: {
      // Echo cancellation keeps the speakers out of the pitch tracker; the others would distort the voice.
      echoCancellation: true,
      noiseSuppression: false,
      autoGainControl: false,
      // The default is asked for by leaving the device out, which every browser understands.
      ...(deviceId === DEFAULT_INPUT ? {} : { deviceId: { exact: deviceId } }),
    },
  });
}

/** The browser's audio inputs, the system default first, with readable names ("MacBook Pro Microphone",
 * not "... (05ac:8103)"). */
async function listInputs(): Promise<MicInput[]> {
  const devices = (await navigator.mediaDevices.enumerateDevices()).filter((d) => d.kind === "audioinput");
  const tidy = (label: string) => label.replace(/\s*\([0-9a-f]{4}:[0-9a-f]{4}\)$/i, "");
  // Chrome lists the default as its own entry ("Default - MacBook Pro Microphone"); others don't.
  const named = devices.find((d) => d.deviceId === DEFAULT_INPUT);
  const defaultLabel = named ? `System default: ${tidy(named.label.replace(/^Default\s*-\s*/i, ""))}` : "System default";
  return [
    { id: DEFAULT_INPUT, label: defaultLabel },
    ...devices
      .filter((d) => d.deviceId !== DEFAULT_INPUT && d.deviceId !== "communications")
      .map((d, i) => ({ id: d.deviceId, label: tidy(d.label) || `Microphone ${i + 1}` })),
  ];
}
