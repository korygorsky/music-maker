# LumoraIntent

Layer 2 of the native Mac app (see `mac/NATIVE-PLAN.md`): one spoken sentence in, song edits out. It sends
Claude the request the web app's `server/intent.ts` sent, falls back to LumoraCore's offline rules when Claude
can't answer (as its `src/intent/client.ts` did), and applies the result to the session, saved songs included (as
its `src/main.ts` did). The web app is gone from this repository; `03a3162` is the last commit that has it. Swift 6, macOS 27, Swift Testing.

```bash
cd mac/Packages/LumoraIntent && swift test       # offline: no network, no credentials
```

## What's in it

| File | Ported from | What it gives you |
| --- | --- | --- |
| `IntentPrompt.swift` | `server/intent.ts` | `IntentPrompt.system`, the system prompt word for word (its lists of instruments, patterns, styles and actions come from LumoraCore, so they can't drift); `IntentPrompt.userMessage(request)`, the per-sentence JSON, byte for byte the web app's |
| `IntentShape.swift` | the zod `Intent` schema in `server/intent.ts` | `IntentShape.schema`, the output schema as a Foundation Models `GenerationSchema`, with zod's descriptions; `IntentShape.decode(json)` → LumoraCore's `Intent` |
| `IntentTransport.swift` | (none) | The `IntentTransport` protocol (one request in, `IntentAnswer` or `IntentFailure` out), `TokenUsage`, and the failure messages the app shows |
| `ClaudeTransport.swift` | `server/intent.ts` | The real transport: `ClaudeLanguageModel` from the Claude for Foundation Models package, Claude Opus 5.5 at low effort, server-side refusal fallbacks (`fallbacks: "default"`), max 8000 tokens. `prepare()` runs App Attest's first-run attestation early |
| `IntentInterpreter.swift` | `src/intent/client.ts` | `interpret(sentence, context:)` → `Interpretation` (the intent, who answered, how long it took, why Claude's answer wasn't used); `check()`, the web app's Check button. Claude first with the rules as fallback (`.claudeFirst`, the web app's order) or rules first (`.rulesFirst`); a 20 s limit on the whole wait |
| `Producer.swift` | the `handleSpeech` path of `src/main.ts` | `@MainActor Producer`: `say(sentence)` interprets, applies the ops to the `Session`, runs save / load / new against `SongDocument` and `SongLibrary`, and returns a `Turn` (what to show, the "Claude unavailable" notice once, a record request). The caller waits for each sentence before the next; edits read against a song that has since been replaced are skipped |
| `SongCommands.swift` | `saveSong`, `openSong`, `startNewSong` in `src/main.ts` | Save, open and start songs, whether said or clicked: what happened (`SongEvent`) and what to say about it |
| `OrderedJSON.swift` | (none) | An `Encoder` to LumoraCore's `JSONValue` that keeps keys in encoding order, as `JSON.stringify` does |

```swift
let transport = ClaudeTransport(.appAttest(clientID: "clid_…"))
try? await transport.prepare()                    // attest now, not on the first sentence
let producer = Producer(
    interpreter: IntentInterpreter(transport: transport),
    session: session, document: document, library: library
)
let turn = await producer.say("make it disco")    // turn.answer, turn.interpretation.via, turn.notice
```

## Authentication: App Attest, no key in the app

The shipping app authenticates with App Attest through the package: no API key ships and no proxy runs. Each
install attests once (a few seconds), then trades its attestation for one-hour access tokens that the package
renews. It needs two things set up once:

1. **A Claude Console app integration.** At platform.claude.com/keys/app-integrations (admin role
   needed), add one for Lumora: Apple Team ID `GV92JV3774`, bundle ID `ca.gorsky.lumora`. It gives a client ID
   (`clid_…`), which goes into `ClaudeTransport.Configuration.appAttest(clientID:)`. A client ID is not a
   secret.
2. **The app signed by that team.** The team in the signature is what Apple vouches for, so it has to be the one in
   the integration. On this Mac, App Attest works without the
   `com.apple.developer.devicecheck.appattest-environment` entitlement (checked 2026-12-22; it then attests as
   production). Saving the key and the token needs the `keychain-access-groups` entitlement, and so a provisioning
   profile: without them the keychain refuses, and the app attests at every launch. `mac/project.yml` has both.

App Attest works only in the signed app on real hardware: not in `swift test`, not in the simulator. So the
offline tests use a fake transport, and the live tests use the developer's Console sign-in (below).

## Tests

**Offline** (`LumoraIntentTests`, run by plain `swift test`):

- *Request parity.* `Tests/LumoraIntentTests/Golden/requests.json` began as the exact request bodies the web
  app's `server/intent.ts` sent, recorded before the web app was removed (`03a3162` is the last commit that has
  it). The tests check that the Swift system prompt, user message and output schema match them. A loopback
  server standing in for the API checks the wire: model, max tokens, effort, `fallbacks: "default"`, prompt
  caching, and that an over-long request is refused before it is sent. When the prompt, the schema, the model or
  the token limit changes on purpose, re-record the file (below).
- *Behaviour.* `ReplayTransport` returns given answers, failures or delays: the interpreter's fallback,
  timeout and both orders; the producer's notice, stale-edit skip and song commands; the transport's
  error mapping (401, 429, 500, unreachable) through the loopback server.
- *Recorded answers.* `Golden/answers.json` holds Claude's answers to the live tests' ten commands, as they
  arrived. Each is played back through the loopback server into the real `ClaudeTransport`, so the package's
  streaming, `IntentShape.decode` and LumoraCore's validation all read real output.

**Re-recording `requests.json`.** After changing what is sent to Claude on purpose:

```bash
cd mac/Packages/LumoraIntent
swift test                    # the request tests the change breaks fail
LUMORA_RECORD=1 swift test    # writes what Swift sends now over the parts that don't match
git diff                      # read what moved before committing it
swift test                    # passes against the new file
```

A record run rewrites, in each case's `sent`, only the parts that don't match: the system prompt
(`system[0].text`), the message (`messages[0].content`), `model`, `max_tokens` and the schema. Everything else
in the file is kept byte for byte, each case's `input` included, so a record run with no change changes
nothing. It prints `[record] requests.json: 4 values recorded`; recording makes the tests pass whatever the
code sends, so read the diff. To add a case, copy one, change its `input`, and record.

The schema is the one part that isn't recorded in place. The file still holds it the way the web app wrote it
(`$ref`s, enums without a type, the TypeScript SDK's integer-range notes), and the test compares it as Foundation
Models says it. The first time the schema changes, a record run replaces it whole with the schema Swift sends,
which is a diff of about 1,100 lines across the two cases, once. After that a schema change shows as only the
lines that changed (the package sends the schema's keys sorted, so their order doesn't move between runs). The recorder is LumoraCore's `GoldenRecorder` target (test support; see LumoraCore's README).

`LUMORA_RECORD=1` is also what makes the live tests rewrite `Golden/answers.json`, but only when they run
(`LUMORA_LIVE=1`): a plain `LUMORA_RECORD=1 swift test` never calls the API.

**Live** (`LumoraIntentLiveTests`): calls the real API, skipped unless `LUMORA_LIVE=1`. It uses the
developer's Claude Console sign-in (`ant auth login`), passed for one command and never stored:

```bash
LUMORA_LIVE=1 LUMORA_LIVE_BEARER="$(ant auth print-credentials --access-token)" swift test --filter LiveTests
```

`ANTHROPIC_API_KEY` works in place of `LUMORA_LIVE_BEARER`. Options: `LUMORA_LIVE_MODELS=opus5_5,sonnet5_5,haiku5_5`,
`LUMORA_LIVE_ROUNDS=2`, `LUMORA_LIVE_OUT=/path/report.json`, and `LUMORA_RECORD=1` to rewrite
`Golden/answers.json` from the first model's answers. The timed test fails if any answer runs to the token
limit.

## Where it differs from the web app, on purpose

- **Descriptions lose the integer-range note.** The TypeScript SDK appends `{minimum: …, maximum: …}` (JavaScript's
  safe-integer range) to integer fields' descriptions; Foundation Models doesn't. Otherwise the schema is the web
  app's, checked field by field: nullable fields are required and `anyOf [X, null]` (12 of them, under the API's
  limit of 16 union-typed fields).
- **The system prompt is sent as a string**, with the package's automatic prompt caching (`cache_control` on
  the request), where the web app sends one text block marked for caching. Same cached prefix.
- **A new `LanguageModelSession` per sentence.** The context Claude needs (the song, the last six exchanges,
  the saved songs) travels in each message, as in the web app, so the session's own transcript isn't used.
- **Claude first, by default.** `mac/NATIVE-PLAN.md` says "rules first (as today)", but the web app asks Claude
  first and uses the rules only when Claude fails. `.claudeFirst` keeps today's behaviour; `.rulesFirst` is
  there to try (see Latency).
- **Error wording.** The web server's 400, 429 and 5xx texts keep their wording as `IntentFailure` messages (5xx
  without the status code, which the package doesn't expose); the 401 text drops its `ant auth login` hint,
  which means nothing in the app. New: a request that is out of bounds is refused before it is sent (`outOfBounds`), and App Attest
  failures (`attestation`).
- **The offline notice** shows once, on the first applied turn whose answer came from the rules, as in the web
  app.

## Latency

Measured 2026-12-20 on an M1 Max, by `LiveTests` (`sentence to intent, timed`): the ten
commands in order, each read against the song the last left, twice per model, low effort. The time is from
sending the sentence to having the decoded `Intent`.

| Model | Median | Slowest | Input / output tokens per sentence |
| --- | --- | --- | --- |
| Claude Opus 5.5 (shipping) | 2.18 s | 3.19 s | ~7,600 / ~165 |
| Claude Sonnet 5.5 | 2.09 s | 4.83 s | ~7,800 / ~220 |
| Claude Haiku 5.5 | 1.20 s | 3.03 s | ~7,600 / ~195 |

- **The first request of a run** took 4.2 s (9.9 s in an earlier run): the connection, plus the API compiling the
  schema's grammar, which it then caches. Later "cold" calls took about 0.8 s.
- **Streaming** (`streamResponse`): the first text arrives after a median 1.07 s, but the first complete op only
  at 2.19 s, against 2.22 s for the whole answer. Applying ops as they stream would save almost nothing, since
  most answers hold one op. Showing the `reply` as it streams would put words on screen about a second sooner.
- **A faster model**: Haiku 5.5 saves about a second a sentence (45%) and costs a fortieth as much. On these ten
  it read every sentence sensibly, with small differences in choice (128 BPM for "a bit faster" where Opus chose
  126). Sonnet 5.5 is no faster than Opus here.
- **Prompt caching** saves nothing measurable in time at this prompt size (the same request cached and not:
  1.63 s and 1.67 s). It is a cost question: most of each request's ~7,600 input tokens are the same system
  prompt and schema every time. The package caches with one marker at the end of the prompt, so only an
  identical request hits the cache; the web app marks the system prompt itself, so every sentence reuses it. At
  Opus 5.5's prices that is roughly 3¢ a sentence now, against about 1¢ with the system prompt cached. Fixing it
  needs the package to mark the system prompt (or a long-lived session, which changes what is sent).
- **Rules first** (`.rulesFirst`) answers with no network wait, but on these ten the offline rules claimed 9
  sentences and left the same song as Claude for only 3: the rules would replace Claude's reading almost always.
