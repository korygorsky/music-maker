// Writes the golden files the Mac app's LumoraCore package is tested against: the web app's own song model,
// offline rules and patterns run over a broad set of cases, saved as JSON. The Swift tests must reproduce them.
//
//   node scripts/core-golden.ts
//
// Run it on Apple silicon: JavaScript's Math.sin (which the patterns' humanize hash uses) rounds the way V8
// is built there, and LumoraCore copies that. Regenerate after changing anything under src/song, src/intent,
// src/app, src/input/tapTempo.ts or src/ui/describe.ts, then make the Swift side match.
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { runnerImport } from "vite";

// Node 22 and 23 reproduce the committed goldens; Node 24.7 rounds some Math.pow results differently in the
// last bit (30 of theory.json's midiToHz values), which would show as a change that isn't one.
const nodeMajor = Number(process.versions.node.split(".")[0]);
if (nodeMajor !== 22 && nodeMajor !== 23) {
  console.error(`core-golden: run this with Node 22 or 23 (this is ${process.version}): other versions round Math.pow differently.`);
  process.exit(1);
}

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const out = join(root, "mac/Packages/LumoraCore/Tests/LumoraCoreTests/Golden");

// The cases import src/ the way the app does (extensionless paths), so load them through Vite.
const { module } = await runnerImport<typeof import("./core-golden/cases.ts")>(join(root, "scripts/core-golden/cases.ts"), {
  root,
  logLevel: "error",
});

mkdirSync(out, { recursive: true });
for (const [name, golden] of Object.entries(module.buildGoldens(root))) {
  // One case per line, so a change in the TypeScript shows up as a readable diff.
  const body = Object.entries(golden)
    .map(([key, value]) => {
      const text = Array.isArray(value) ? `[\n${value.map((v) => JSON.stringify(v)).join(",\n")}\n]` : JSON.stringify(value);
      return `${JSON.stringify(key)}: ${text}`;
    })
    .join(",\n");
  writeFileSync(join(out, `${name}.json`), `{\n${body}\n}\n`);
  console.log(`${name}.json`);
}
