// Asks the server (Claude) what a sentence means; falls back to the offline rules if that fails.
import {
  IntentErrorSchema,
  IntentResponseSchema,
  summarizeTake,
  type Exchange,
  type Intent,
  type IntentRequest,
  type LibraryView,
  type MelodyTake,
  type Song,
} from "../song/schema";
import { parseLocally } from "./localParser";

/** Everything a sentence is read against. */
export interface SpeechContext {
  song: Song;
  takes: readonly MelodyTake[];
  recent: readonly Exchange[];
  lastTrackId: string | null; // what "it" means
  library: LibraryView;
}

export interface Interpretation {
  intent: Intent;
  engine: "claude" | "rules";
  model: string | null;
  ms: number;
  problem: string | null; // why Claude wasn't used, if it wasn't
}

export async function interpretSpeech(transcript: string, ctx: SpeechContext): Promise<Interpretation> {
  const { song, takes, recent, library } = ctx;
  const started = performance.now();
  const controller = new AbortController();
  const timeout = window.setTimeout(() => controller.abort(), 20000);
  let problem: string;
  try {
    const { playing: _playing, ...songView } = song;
    const request: IntentRequest = { transcript, song: songView, takes: takes.map(summarizeTake), recent: recent.slice(-6), library };
    const res = await fetch("/api/intent", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(request),
      signal: controller.signal,
    });
    const body: unknown = await res.json();
    if (res.ok) {
      const parsed = IntentResponseSchema.safeParse(body);
      if (parsed.success) {
        return {
          intent: parsed.data.intent,
          engine: "claude",
          model: parsed.data.model,
          ms: Math.round(performance.now() - started),
          problem: null,
        };
      }
      problem = "Claude's answer didn't match the song format";
    } else {
      problem = IntentErrorSchema.safeParse(body).data?.error ?? `HTTP ${res.status}`;
    }
  } catch (err) {
    problem = controller.signal.aborted ? "Claude took too long" : err instanceof Error ? err.message : String(err);
  } finally {
    window.clearTimeout(timeout);
  }
  return {
    intent: parseLocally(transcript, song, ctx),
    engine: "rules",
    model: null,
    ms: Math.round(performance.now() - started),
    problem,
  };
}
