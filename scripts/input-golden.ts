// Writes the golden files the Mac app's LumoraInput package is tested against: the web app's pitch tracker,
// note segmenter and quantizer (src/input/pitch.ts) run over synthetic frames and sung phrases.
//
//   node scripts/input-golden.ts
//
// Writes into mac/Packages/LumoraInput/Tests/LumoraInputTests/:
//   Golden/pitch.json      every case and what the TypeScript made of it
//   Golden/frames.f32      the frame cases' samples (little-endian Float32, one after another)
//   Audio/*.wav            the sung phrases, 16-bit mono, as a mic recording would be
// Regenerate after changing src/input/pitch.ts, then make the Swift side match.
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { runnerImport } from "vite";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const tests = join(root, "mac/Packages/LumoraInput/Tests/LumoraInputTests");

// The cases import src/ the way the app does (extensionless paths), so load them through Vite.
const { module } = await runnerImport<typeof import("./input-golden/cases.ts")>(join(root, "scripts/input-golden/cases.ts"), {
  root,
  logLevel: "error",
});
const { pitch, frames, wavs } = module.buildInputGoldens();

mkdirSync(join(tests, "Golden"), { recursive: true });
mkdirSync(join(tests, "Audio"), { recursive: true });

// One case per line, so a change in the TypeScript shows up as a readable diff.
const body = Object.entries(pitch)
  .map(([key, value]) => {
    const text = Array.isArray(value) ? `[\n${value.map((v) => JSON.stringify(v)).join(",\n")}\n]` : JSON.stringify(value);
    return `${JSON.stringify(key)}: ${text}`;
  })
  .join(",\n");
writeFileSync(join(tests, "Golden/pitch.json"), `{\n${body}\n}\n`);
console.log("Golden/pitch.json");

writeFileSync(join(tests, "Golden/frames.f32"), Buffer.from(frames.buffer, frames.byteOffset, frames.byteLength));
console.log(`Golden/frames.f32 (${frames.length} samples)`);

for (const [name, bytes] of Object.entries(wavs)) {
  writeFileSync(join(tests, "Audio", name), bytes);
  console.log(`Audio/${name}`);
}
