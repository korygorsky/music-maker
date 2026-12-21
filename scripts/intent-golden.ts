// Writes the golden files the Mac app's LumoraIntent package is tested against: the exact request the web app's
// Claude route (server/intent.ts) sends for a set of sentences and songs. Nothing reaches the network: fetch is
// replaced by one that records the request body and answers with a canned reply.
//
//   node scripts/intent-golden.ts
//
// Regenerate after changing server/intent.ts or src/song/schema.ts, then make the Swift side match.
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { runnerImport } from "vite";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const out = join(root, "mac/Packages/LumoraIntent/Tests/LumoraIntentTests/Golden");

// No credentials are read or sent: the stubbed fetch below answers every call.
process.env.ANTHROPIC_API_KEY = "golden-no-network";
delete process.env.ANTHROPIC_AUTH_TOKEN;

const captured: unknown[] = [];
globalThis.fetch = (async (_url: string, init?: RequestInit) => {
  captured.push(JSON.parse(String(init?.body)));
  const body = {
    id: "msg_golden",
    type: "message",
    role: "assistant",
    model: "claude-opus-5-5",
    content: [{ type: "text", text: JSON.stringify({ reply: "", ops: [], song_command: null }) }],
    stop_reason: "end_turn",
    stop_sequence: null,
    usage: { input_tokens: 0, output_tokens: 0 },
  };
  return new Response(JSON.stringify(body), { status: 200, headers: { "content-type": "application/json" } });
}) as typeof fetch;

const { module: intent } = await runnerImport<typeof import("../server/intent.ts")>(join(root, "server/intent.ts"), { root, logLevel: "error" });
const { module: schema } = await runnerImport<typeof import("../src/song/schema.ts")>(join(root, "src/song/schema.ts"), { root, logLevel: "error" });
const { module: model } = await runnerImport<typeof import("../src/song/model.ts")>(join(root, "src/song/model.ts"), { root, logLevel: "error" });
const { module: ops } = await runnerImport<typeof import("../src/song/ops.ts")>(join(root, "src/song/ops.ts"), { root, logLevel: "error" });

// Songs to read sentences against: empty, and a busy one with a sung take on a vocal track.
const empty = model.emptySong();
const busy = ops.applyOps(
  empty,
  [
    schema.makeOp({ action: "set_style", style: "disco" }),
    schema.makeOp({ action: "set_tempo", bpm: 118 }),
    schema.makeOp({ action: "set_key", key: "D minor" }),
    schema.makeOp({ action: "set_progression", progression: [{ chord: "Dm7", bars: 2 }, { chord: "Fmaj7", bars: 1 }, { chord: "G", bars: 1 }] }),
    schema.makeOp({ action: "add_track", track: ops.makeTrack("chords") }),
    schema.makeOp({ action: "add_track", track: ops.makeTrack("bass") }),
    schema.makeOp({ action: "add_track", track: ops.makeTrack("drums") }),
    schema.makeOp({ action: "play" }),
  ],
  { takes: [] },
).song;
const take = {
  id: "take1",
  bars: 2,
  startBar: 4,
  notes: [
    { step: 0, len: 4, midi: 62, velocity: 0.8 },
    { step: 4, len: 2, midi: 65, velocity: 0.7 },
    { step: 8, len: 8, midi: 69, velocity: 0.9 },
  ],
  lyrics: "under the city lights",
};

const cases = [
  { transcript: "make it disco", song: empty, takes: [], recent: [], library: { current: "Untitled", saved: [] } },
  {
    transcript: "put a female vocal on my melody and add some leslie to the organ ✨",
    song: busy,
    takes: [take],
    recent: [
      { said: "Dee minor seven two bars into F major seven into G", reply: "Dm7, Fmaj7, G" },
      { said: "nice", reply: "" },
    ],
    library: { current: "Night Drive", saved: ["Night Drive", "Sunset Disco", "Draft 12/20 9:14 PM"] },
  },
];

const requests = [];
for (const c of cases) {
  const { playing: _playing, ...song } = c.song;
  const request = { transcript: c.transcript, song, takes: c.takes.map(schema.summarizeTake), recent: c.recent, library: c.library };
  const before = captured.length;
  const outcome = await intent.interpret(request);
  if (!outcome.ok || captured.length !== before + 1) throw new Error(`no request captured for "${c.transcript}": ${JSON.stringify(outcome)}`);
  requests.push({ input: { ...request, song: c.song, fullTakes: c.takes }, sent: captured[before] });
}

mkdirSync(out, { recursive: true });
writeFileSync(join(out, "requests.json"), `${JSON.stringify(requests, null, 2)}\n`);
console.log("requests.json");
