// Speech to text with the browser's SpeechRecognition (Chrome and Edge; Safari partly).
// Hands-free keeps listening and restarts itself; push-to-talk listens only while a key is held.

interface RecognitionResult {
  isFinal: boolean;
  0: { transcript: string };
}
interface RecognitionEvent {
  resultIndex: number;
  results: ArrayLike<RecognitionResult>;
}
interface Recognition {
  continuous: boolean;
  interimResults: boolean;
  lang: string;
  onresult: ((e: RecognitionEvent) => void) | null;
  onerror: ((e: { error: string }) => void) | null;
  onend: (() => void) | null;
  onstart: (() => void) | null;
  start(): void;
  stop(): void;
  abort(): void;
}
type RecognitionCtor = new () => Recognition;

export type ListenMode = "hands-free" | "push-to-talk";
export type ListenState = "off" | "muted" | "listening" | "idle" | "blocked" | "unsupported";
/** Where finished sentences go: commands for the producer, or the words of a melody being sung. */
export type Route = "command" | "lyrics";

export interface SpeechCallbacks {
  onInterim(text: string): void;
  onFinal(text: string, route: Route): void;
  onState(state: ListenState): void;
}

export class SpeechInput {
  mode: ListenMode = "hands-free";
  route: Route = "command";
  private readonly ctor: RecognitionCtor | null;
  private rec: Recognition | null = null;
  private enabled = false; // the app has started; nothing listens before that
  private blocked = false; // the user denied the microphone
  private holding = false;
  private muted = false; // the user muted the mic: nothing is heard, commands or lyrics
  private running = false;
  private pendingInterim = "";
  private interimTimer: number | undefined;

  constructor(private readonly cb: SpeechCallbacks) {
    const w = window as unknown as { SpeechRecognition?: RecognitionCtor; webkitSpeechRecognition?: RecognitionCtor };
    this.ctor = w.SpeechRecognition ?? w.webkitSpeechRecognition ?? null;
  }

  /** Called once the app has started (and the user has interacted, so the mic prompt is allowed). */
  enable() {
    this.enabled = true;
    this.reconcile();
  }

  setMode(mode: ListenMode) {
    this.mode = mode;
    this.reconcile();
  }

  /** Lyrics capture needs the recognizer on even in push-to-talk mode. */
  setRoute(route: Route) {
    this.route = route;
    this.reconcile();
  }

  /** Mute: stop hearing anything until unmuted (noise around, a conversation that isn't for the app). */
  setMuted(muted: boolean) {
    this.muted = muted;
    this.reconcile();
  }

  holdStart() {
    if (this.mode !== "push-to-talk" || this.holding) return;
    this.holding = true;
    this.reconcile();
  }

  holdEnd() {
    if (!this.holding) return;
    this.holding = false;
    this.reconcile();
    // If the recognizer never finalizes what it heard, use the last interim text.
    window.clearTimeout(this.interimTimer);
    if (!this.wanted) this.interimTimer = window.setTimeout(() => this.flushInterim(), 1200);
  }

  /** Should the recognizer be running right now? The one place that decides. */
  private get wanted(): boolean {
    if (!this.ctor || !this.enabled || this.blocked || this.muted) return false;
    return this.mode === "hands-free" || this.route === "lyrics" || this.holding;
  }

  /** Starts or stops recognition to match `wanted`, and reports the state when nothing is running. */
  private reconcile() {
    if (!this.ctor) return this.cb.onState("unsupported");
    if (this.blocked) return this.cb.onState("blocked");
    if (this.wanted) return this.begin();
    this.rec?.stop();
    if (!this.running) this.cb.onState(this.idleState());
  }

  private idleState(): ListenState {
    if (this.muted) return "muted";
    return this.enabled && this.mode === "push-to-talk" ? "idle" : "off";
  }

  private begin() {
    if (!this.ctor || this.running || this.rec) return;
    const rec = new this.ctor();
    rec.continuous = true;
    rec.interimResults = true;
    rec.lang = navigator.language || "en-US";
    rec.onstart = () => {
      this.running = true;
      this.cb.onState("listening");
    };
    rec.onresult = (e) => {
      let interim = "";
      for (let i = e.resultIndex; i < e.results.length; i++) {
        const r = e.results[i];
        const text = r[0].transcript.trim();
        if (!text) continue;
        if (r.isFinal) {
          this.pendingInterim = "";
          window.clearTimeout(this.interimTimer);
          this.cb.onFinal(text, this.route);
        } else interim += `${text} `;
      }
      this.pendingInterim = interim.trim();
      this.cb.onInterim(this.pendingInterim);
    };
    rec.onerror = (e) => {
      if (e.error === "not-allowed" || e.error === "service-not-allowed") {
        this.blocked = true;
        this.cb.onState("blocked");
      }
      // "no-speech", "aborted" and "network" end the session; onend restarts it if still wanted.
    };
    rec.onend = () => {
      this.running = false;
      this.rec = null;
      if (this.wanted) window.setTimeout(() => this.wanted && this.begin(), 150);
      else if (!this.blocked) this.cb.onState(this.idleState());
    };
    this.rec = rec;
    try {
      rec.start();
    } catch {
      // start() throws if the browser's previous session hasn't fully ended; try again shortly.
      this.rec = null;
      window.setTimeout(() => this.wanted && this.begin(), 300);
    }
  }

  private flushInterim() {
    if (!this.pendingInterim) return;
    const text = this.pendingInterim;
    this.pendingInterim = "";
    this.cb.onInterim("");
    this.cb.onFinal(text, this.route);
  }
}
