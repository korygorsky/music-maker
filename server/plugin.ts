// Adds the /api routes to Vite's dev and preview servers, so one `npm run dev` runs the whole app.
import type { IncomingMessage, ServerResponse } from "node:http";
import type { Connect, Plugin } from "vite";
import { emptySong } from "../src/song/model.ts";
import { IntentRequestSchema, type IntentResponse } from "../src/song/schema.ts";
import { interpret, MODEL } from "./intent.ts";

const MAX_BODY = 256 * 1024;

export function intentApi(): Plugin {
  const install = (middlewares: Connect.Server) => {
    middlewares.use("/api/intent", (req, res) => void handleIntent(req, res));
    middlewares.use("/api/check", (_req, res) => void handleCheck(res));
  };
  return {
    name: "music-maker-intent-api",
    configureServer: (server) => install(server.middlewares),
    configurePreviewServer: (server) => install(server.middlewares),
  };
}

async function handleIntent(req: IncomingMessage, res: ServerResponse) {
  if (req.method !== "POST") return send(res, 405, { error: "POST only" });
  let body: unknown;
  try {
    body = JSON.parse(await readBody(req));
  } catch {
    return send(res, 400, { error: "invalid JSON" });
  }
  const parsed = IntentRequestSchema.safeParse(body);
  if (!parsed.success) return send(res, 400, { error: "bad request", issues: parsed.error.issues.slice(0, 5) });
  const outcome = await interpret(parsed.data);
  if (outcome.ok) {
    const body: IntentResponse = { intent: outcome.intent, model: outcome.model, ms: outcome.ms };
    return send(res, 200, body);
  }
  console.warn(`[intent] ${outcome.error}`);
  return send(res, outcome.status, { error: outcome.error });
}

/** One real call with a tiny request, so you can tell whether Claude is reachable before you perform. */
async function handleCheck(res: ServerResponse) {
  const { playing: _playing, ...song } = emptySong();
  const outcome = await interpret({ transcript: "nice", song, takes: [], recent: [], library: { current: "Untitled", saved: [] } });
  send(res, outcome.ok ? 200 : outcome.status, outcome.ok ? { ok: true, model: outcome.model, ms: outcome.ms } : { ok: false, model: MODEL, error: outcome.error });
}

function readBody(req: IncomingMessage): Promise<string> {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks: Buffer[] = [];
    req.on("data", (chunk: Buffer) => {
      size += chunk.length;
      if (size > MAX_BODY) {
        reject(new Error("body too large"));
        req.destroy();
      } else chunks.push(chunk);
    });
    req.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
    req.on("error", reject);
  });
}

function send(res: ServerResponse, status: number, body: unknown) {
  res.statusCode = status;
  res.setHeader("content-type", "application/json");
  res.end(JSON.stringify(body));
}
