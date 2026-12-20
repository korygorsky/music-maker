import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { MicStatus } from "./microphone";

// Web Audio and media devices, faked: a stream per device, analysers and sources that record their wiring.
vi.mock("../audio/context", () => ({
  rawAudioContext: () => ({
    createAnalyser: () => ({ fftSize: 0 }),
    createMediaStreamSource: (stream: FakeStream) => ({
      stream,
      connect: vi.fn(),
      disconnect: vi.fn(),
    }),
  }),
}));

class FakeTrack {
  enabled = true;
  stopped = false;
  private ended: (() => void) | null = null;
  constructor(readonly deviceId: string) {}
  stop() {
    this.stopped = true;
  }
  addEventListener(_: "ended", fn: () => void) {
    this.ended = fn;
  }
  unplug() {
    this.ended?.();
  }
}

class FakeStream {
  readonly track: FakeTrack;
  constructor(deviceId: string) {
    this.track = new FakeTrack(deviceId);
  }
  getTracks() {
    return [this.track];
  }
  getAudioTracks() {
    return [this.track];
  }
}

type Device = { deviceId: string; label: string };
let devices: Device[];
let opened: FakeStream[];
let deny: Error | null;
/** Pending getUserMedia calls, resolved by the test in the order it chooses. */
let pending: Array<{ id: string; resolve: () => void }>;
let manual: boolean;

function getUserMedia({ audio }: { audio: { deviceId?: { exact: string } } }): Promise<FakeStream> {
  const id = audio.deviceId?.exact ?? "default";
  if (deny) return Promise.reject(deny);
  if (id !== "default" && !devices.some((d) => d.deviceId === id)) {
    return Promise.reject(Object.assign(new Error("gone"), { name: "OverconstrainedError" }));
  }
  const open = () => {
    const stream = new FakeStream(id);
    opened.push(stream);
    return stream;
  };
  if (!manual) return Promise.resolve(open());
  return new Promise((resolve) => pending.push({ id, resolve: () => resolve(open()) }));
}

beforeEach(() => {
  devices = [
    { deviceId: "default", label: "Default - MacBook Pro Microphone" },
    { deviceId: "built-in", label: "MacBook Pro Microphone" },
    { deviceId: "usb", label: "USB Audio Interface (1234:abcd)" },
  ];
  opened = [];
  pending = [];
  deny = null;
  manual = false;
  vi.stubGlobal("navigator", {
    mediaDevices: {
      getUserMedia: vi.fn(getUserMedia),
      enumerateDevices: async () => devices.map((d) => ({ ...d, kind: "audioinput" })),
      addEventListener: vi.fn(),
    },
  });
});
afterEach(() => vi.unstubAllGlobals());

const memoryStore = (initial: string | null = null) => {
  let value = initial;
  return { getItem: () => value, setItem: (_: string, v: string) => void (value = v), get value() { return value; } };
};

async function makeMic(store = memoryStore()) {
  const { Microphone } = await import("./microphone");
  const mic = new Microphone(store);
  const seen: MicStatus[] = [];
  mic.subscribe((s) => seen.push(s));
  return { mic, store, seen, last: () => seen[seen.length - 1] };
}

const flush = () => new Promise((r) => setTimeout(r, 0));

describe("Microphone", () => {
  it("lists the system default as a choice, with the input it stands for, and opens it by default", async () => {
    const { mic, last } = await makeMic();
    await mic.open();
    const status = last();
    expect(status.state).toBe("open");
    if (status.state !== "open") return;
    expect(status.deviceId).toBe("default");
    expect(status.inputs.map((i) => i.label)).toEqual([
      "System default: MacBook Pro Microphone",
      "MacBook Pro Microphone",
      "USB Audio Interface",
    ]);
  });

  it("switches inputs, stops the old one and remembers the pick", async () => {
    const { mic, store, last } = await makeMic();
    await mic.open();
    await mic.use("usb");
    expect(opened[0].track.stopped).toBe(true);
    expect(opened[1].track.stopped).toBe(false);
    expect(store.value).toBe("usb");
    expect(last()).toMatchObject({ state: "open", deviceId: "usb" });
  });

  it("opens the input picked last time", async () => {
    const { mic, last } = await makeMic(memoryStore("usb"));
    await mic.open();
    expect(last()).toMatchObject({ state: "open", deviceId: "usb" });
  });

  it("opens picks in the order made, so the last one picked ends up open", async () => {
    const { mic, last } = await makeMic();
    manual = true;
    const first = mic.use("built-in");
    const second = mic.use("usb");
    await flush();
    expect(pending.map((p) => p.id)).toEqual(["built-in"]); // the second waits its turn
    pending.shift()!.resolve();
    await first;
    await flush();
    pending.shift()!.resolve();
    await second;
    expect(last()).toMatchObject({ state: "open", deviceId: "usb" });
    expect(opened.find((s) => s.track.deviceId === "built-in")!.track.stopped).toBe(true);
  });

  it("keeps the input in use, and says so, when a switch fails", async () => {
    const { mic, last, seen } = await makeMic();
    await mic.open();
    const before = seen.length;
    devices = devices.filter((d) => d.deviceId !== "usb");
    deny = new Error("Device in use");
    await expect(mic.use("usb")).rejects.toThrow();
    expect(seen.length).toBeGreaterThan(before); // the menu hears the mic is unchanged
    expect(last()).toMatchObject({ state: "open", deviceId: "default" });
  });

  it("shows NO MIC when the input is unplugged and nothing else will open", async () => {
    const { mic, last } = await makeMic();
    await mic.open();
    deny = new Error("No microphone");
    opened[0].track.unplug();
    await flush();
    await flush();
    expect(last()).toMatchObject({ state: "blocked", reason: "No microphone" });
  });

  it("falls back to the default when the remembered input is gone, or the one in use is unplugged", async () => {
    const { mic, last } = await makeMic(memoryStore("old-headset"));
    await mic.open();
    expect(last()).toMatchObject({ state: "open", deviceId: "default" });

    await mic.use("usb");
    opened[opened.length - 1].track.unplug();
    await flush();
    await flush();
    expect(last()).toMatchObject({ state: "open", deviceId: "default" });
  });

  it("mutes by silencing the input, also across a switch", async () => {
    const { mic, last } = await makeMic();
    await mic.open();
    mic.setMuted(true);
    expect(opened[0].track.enabled).toBe(false);
    expect(last().muted).toBe(true);
    await mic.use("usb");
    expect(opened[1].track.enabled).toBe(false);
    mic.setMuted(false);
    expect(opened[1].track.enabled).toBe(true);
  });

  it("reports why when the browser won't open the mic", async () => {
    const { mic, last } = await makeMic();
    deny = new Error("Permission denied");
    await expect(mic.open()).rejects.toThrow("Permission denied");
    expect(last()).toMatchObject({ state: "blocked", reason: "Permission denied" });
    // Allowed later (by a recording, say): the meter hears about it too.
    deny = null;
    await mic.open();
    expect(last().state).toBe("open");
  });
});
