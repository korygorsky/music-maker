// The microphone: which input is open, whether it's muted, and what it hears (an analyser). Everything that
// listens to the mic (the recorder, the meter) goes through here, and hears about every change, however it
// came about: opened at Start or by a first recording, another input picked, one unplugged, muted.
// Voice commands are separate: the browser's speech recognition always uses the system's default input.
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

/** Where the picked input is remembered (localStorage in the app). */
export type ChoiceStore = Pick<Storage, "getItem" | "setItem">;
const CHOICE_KEY = "music-maker.mic";

export class Microphone {
  private stream: MediaStream | null = null;
  private source: MediaStreamAudioSourceNode | null = null;
  private analyserNode: AnalyserNode | null = null;
  private deviceId = DEFAULT_INPUT;
  private inputs: MicInput[] = [];
  private muted = false;
  private blockedReason: string | null = null;
  private opening = 0; // counts open requests: only the latest one asked for may take effect
  private readonly listeners = new Set<(status: MicStatus) => void>();

  constructor(private readonly store: ChoiceStore) {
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
    if (!this.stream) await this.use(this.store.getItem(CHOICE_KEY) ?? DEFAULT_INPUT, false);
    return this.analyserNode!;
  }

  /**
   * Switches to an input and remembers it. Takes effect at once, mid-recording too: the analyser stays,
   * only what feeds it changes. Falls back to the default if that input is gone. If another switch is asked
   * for before this one opens, the later one wins.
   */
  async use(deviceId: string, remember = true): Promise<void> {
    const request = ++this.opening;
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
      if (request === this.opening && !this.stream) {
        this.blockedReason = err instanceof Error ? err.message : String(err);
        this.emit();
      }
      throw err;
    }
    if (request !== this.opening) {
      stream.getTracks().forEach((t) => t.stop()); // a later request replaced this one
      return;
    }
    this.swapIn(stream, opened);
    if (remember) this.store.setItem(CHOICE_KEY, opened);
    this.inputs = await listInputs();
    this.emit();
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
      track.addEventListener("ended", () => {
        if (this.stream === stream) void this.use(DEFAULT_INPUT, false).catch(() => {});
      });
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
      await this.use(DEFAULT_INPUT, false).catch(() => {});
      return;
    }
    this.emit();
  }

  private emit() {
    const status = this.status;
    for (const listener of this.listeners) listener(status);
  }
}

function getUserMedia(deviceId: string): Promise<MediaStream> {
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
