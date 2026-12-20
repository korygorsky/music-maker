import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// A stand-in for the browser's SpeechRecognition: counts starts and lets the test end sessions.
class FakeRecognition {
  static started = 0;
  static live: FakeRecognition[] = [];
  continuous = false;
  interimResults = false;
  lang = "";
  onresult = null;
  onerror = null;
  onend: (() => void) | null = null;
  onstart: (() => void) | null = null;
  start() {
    FakeRecognition.started++;
    FakeRecognition.live.push(this);
    this.onstart?.();
  }
  stop() {
    FakeRecognition.live = FakeRecognition.live.filter((r) => r !== this);
    this.onend?.();
  }
  abort() {
    this.stop();
  }
}

beforeEach(() => {
  FakeRecognition.started = 0;
  FakeRecognition.live = [];
  vi.useFakeTimers();
  vi.stubGlobal("window", { SpeechRecognition: FakeRecognition, setTimeout, clearTimeout });
  vi.stubGlobal("navigator", { language: "en-US" });
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

const load = async () => (await import("./speech")).SpeechInput;
const callbacks = () => ({ onInterim: vi.fn(), onFinal: vi.fn(), onState: vi.fn() });

describe("SpeechInput", () => {
  it("never opens the mic before the app starts, whatever the mode key does", async () => {
    const SpeechInput = await load();
    const speech = new SpeechInput(callbacks());
    speech.setMode("push-to-talk");
    speech.setMode("hands-free");
    speech.setRoute("lyrics");
    expect(FakeRecognition.started).toBe(0);
    speech.enable();
    expect(FakeRecognition.started).toBe(1);
  });

  it("push-to-talk listens only while held, except while lyrics are being caught", async () => {
    const SpeechInput = await load();
    const speech = new SpeechInput(callbacks());
    speech.setMode("push-to-talk");
    speech.enable();
    expect(FakeRecognition.live).toHaveLength(0);
    speech.holdStart();
    expect(FakeRecognition.live).toHaveLength(1);
    speech.holdEnd();
    expect(FakeRecognition.live).toHaveLength(0);
    speech.setRoute("lyrics");
    expect(FakeRecognition.live).toHaveLength(1);
    speech.setRoute("command");
    expect(FakeRecognition.live).toHaveLength(0);
  });

  it("hands-free restarts the recognizer when the browser ends a session", async () => {
    const SpeechInput = await load();
    const speech = new SpeechInput(callbacks());
    speech.enable();
    FakeRecognition.live[0].onend?.();
    vi.advanceTimersByTime(200);
    expect(FakeRecognition.started).toBe(2);
  });

  it("hears nothing while muted, and resumes when unmuted", async () => {
    const SpeechInput = await load();
    const cb = callbacks();
    const speech = new SpeechInput(cb);
    speech.enable();
    speech.setMuted(true);
    expect(FakeRecognition.live).toHaveLength(0);
    expect(cb.onState).toHaveBeenLastCalledWith("muted");
    speech.setRoute("lyrics"); // not even a take's words
    speech.holdStart();
    expect(FakeRecognition.live).toHaveLength(0);
    speech.setMuted(false);
    expect(FakeRecognition.live).toHaveLength(1);
  });
});
