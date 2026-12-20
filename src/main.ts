import "./style.css";
import * as Tone from "tone";
import { browserStore, SongLibrary } from "./app/library";
import { Session } from "./app/session";
import { SongDocument, type NameResult } from "./app/songDocument";
import { Engine } from "./audio/engine";
import { interpretSpeech } from "./intent/client";
import { beatLabel } from "./input/pitch";
import { MelodyRecorder, type RecordedMelody } from "./input/recorder";
import { SpeechInput, type ListenState } from "./input/speech";
import { makeTrack, type RecordRequest } from "./song/ops";
import { STEPS_PER_BAR } from "./song/patterns";
import type { MelodyTake, SongCommand } from "./song/schema";
import { midiName, midiToHz } from "./song/theory";
import { describeOp } from "./ui/describe";
import { NoteHud, Raw, StatusLine, StreamPanel, TrackChips } from "./ui/overlays";
import { describeSaved, SongsPanel } from "./ui/songsPanel";
import { listMicInputs, MicMeter } from "./ui/micMeter";
import { TapButton } from "./ui/tapButton";
import { Tunnel } from "./visuals/tunnel";

const $ = <T extends HTMLElement>(sel: string) => document.querySelector<T>(sel)!;

const engine = new Engine();
const tunnel = new Tunnel($<HTMLCanvasElement>("#tunnel"));
const stream = new StreamPanel($("#stream"));
const hud = new NoteHud($("#hud"));
const chips = new TrackChips($("#tracks"));
const status = new StatusLine($("#pill"), $("#caption"), $("#reply"));
const recorder = new MelodyRecorder(engine);
const library = new SongLibrary(browserStore());
const MIC_KEY = "music-maker.mic"; // the input picked in the mic menu
const micMeter = new MicMeter($("#mic"), (deviceId) => void pickMic(deviceId));
const muteButton = $("#mute");
muteButton.addEventListener("click", () => setMicMuted(!recorder.isMuted));
const pauseButton = $("#pause");
pauseButton.addEventListener("click", () => {
  if (started) session.togglePlaying();
});
const tapButton = new TapButton($("#tap"), {
  enabled: () => started,
  onTempo: (bpm) => session.setTempo(bpm),
  onRunEnd: (run) => {
    stream.push({ t: stamp(), event: "tempo.tap", bpm: session.song.bpm, taps: run.taps });
    status.answer(`${session.song.bpm} BPM`);
  },
});

const session = new Session();
const doc = new SongDocument(library, session, {
  onSwitch: () => {
    recorder.cancel();
    tapButton.reset();
    $("#resume").hidden = true;
  },
  onStorageProblem: (message) => stream.push({ event: "system.notice", message }),
});
session.subscribe(sync);
let sessionStart = performance.now();
let started = false;
let queue: Promise<void> = Promise.resolve();
let listenState: ListenState = "off";
let lyrics: string[] = []; // words heard while a take is being sung
let warnedOffline = false;

const speech = new SpeechInput({
  onInterim: (text) => status.live(text),
  onFinal: (text, route) => {
    if (route === "lyrics") lyrics.push(text);
    else say(text);
  },
  onState: (state) => {
    listenState = state;
    if (!recorder.recording) showListenState();
  },
});

/** Queue a sentence: each one is interpreted against the song as the previous one left it. */
function say(text: string) {
  status.live("");
  queue = queue.then(() => handle(text)).catch((err) => console.error(err));
}

async function handle(text: string) {
  const fill = stream.push({ t: stamp(), event: "voice.prompt", transcript: text, intent: new Raw("…") });
  status.set("THINKING", "thinking");
  const generation = session.generation;
  const result = await interpretSpeech(text, {
    song: session.song,
    takes: session.takes,
    recent: session.recent,
    lastTrackId: session.lastTrackId,
    library: library.view(doc.name),
  });
  if (session.generation !== generation) {
    // Another song was opened while Claude was thinking: these edits were meant for the old one.
    fill({ intent: { action: "none" }, skipped: "another song was opened meanwhile" });
    showListenState();
    return;
  }
  const applied = session.apply(text, result);

  const intents = result.intent.ops.map((op) => describeOp(op, applied.before, applied.song));
  fill({
    intent: intents.length === 1 ? intents[0] : intents.length ? intents : { action: "none" },
    via: result.engine === "claude" ? `${result.model ?? "claude"} · ${(result.ms / 1000).toFixed(1)}s` : "offline rules",
  });
  if (result.problem && !warnedOffline) {
    warnedOffline = true;
    stream.push({ event: "system.notice", message: `Claude unavailable (${result.problem}). Using offline rules.` });
  }
  if (result.problem) console.warn("[intent]", result.problem);
  for (const warning of applied.warnings) console.warn("[ops]", warning);
  status.answer(result.intent.reply);
  if (result.intent.song_command) runSongCommand(result.intent.song_command);

  // Opening or starting a song replaces this one: a recording asked for in the same breath has no track left.
  if (applied.record && session.generation === generation) void recordTake(applied.record);
  else showListenState();
}

/** Everything that shows or plays the session catches up with it. Before Start nothing is shown or
 * playing yet (a resumed song loads then); start() syncs once the audio is up. */
function sync() {
  if (!started) return;
  const { song, takes } = session;
  engine.update(song, takes);
  tunnel.setTempo(song.bpm);
  tapButton.showTempo(song.bpm);
  pauseButton.textContent = song.playing ? "⏸" : "▶";
  pauseButton.setAttribute("aria-label", song.playing ? "Pause" : "Play");
  chips.render(song);
  stream.session(song, elapsed());
}

/** Count in, record the sung melody, turn it into a take. Whatever happens, the HUD and mic routing are put back. */
async function recordTake(req: RecordRequest) {
  if (recorder.recording) return;
  if (recorder.isMuted) {
    status.answer("The mic is muted. Unmute it (Shift+M) to sing.");
    return;
  }
  lyrics = [];
  speech.setRoute("lyrics");
  hud.show(true);
  hud.update(null);
  hud.phase("COUNT-IN");
  status.answer("Sing on the next bar");
  stream.push({ t: stamp(), event: "vocal.record_topline", track: req.trackId, bars: req.bars });
  let melody: RecordedMelody | null = null;
  try {
    melody = await recorder.record(req.bars, {
      onCountIn: (beats) => {
        status.set(`SING IN ${beats}`, "recording");
        hud.phase(`IN ${beats}`);
      },
      onRecording: ({ barsDone, bars, seconds, totalSeconds }) => {
        status.set(`RECORDING ${Math.min(barsDone + 1, bars)}/${bars}`, "recording");
        hud.phase(`LIVE ${seconds.toFixed(1)}s / ${totalSeconds.toFixed(1)}s`);
      },
      onLive: (reading) => hud.update(reading),
    });
    if (melody) await finishTake(melody, req.trackId);
  } catch (err) {
    stream.push({ event: "system.notice", message: err instanceof Error ? err.message : String(err) });
  } finally {
    window.setTimeout(() => hud.show(false), melody ? 1500 : 0);
    speech.setRoute("command");
    showListenState();
  }
}

async function finishTake(melody: RecordedMelody, trackId: string) {
  const take = session.addTake(melody, trackId);
  const stepSeconds = 60 / session.song.bpm / 4;
  const shown = take.notes.slice(0, 10);
  stream.push({
    t: stamp(),
    event: "vocal.transcribe_notes",
    track: trackId,
    take: take.id,
    notes: shown.map((n) => ({
      note: midiName(n.midi),
      dur: new Raw(`${(n.len * stepSeconds).toFixed(2)}s (${Math.round(n.len * stepSeconds * 1000)}ms)`),
      beat: beatLabel(n.len),
      hz: Number(midiToHz(n.midi).toFixed(1)),
    })),
    ...(take.notes.length > shown.length ? { more: take.notes.length - shown.length } : {}),
  });
  status.answer(take.notes.length ? `Got ${take.notes.length} notes` : "Didn't catch a melody. Try again, a bit louder?");

  // Speech recognition finalizes a beat or two late, so keep catching the sung words for a moment.
  await new Promise((resolve) => window.setTimeout(resolve, 2500));
  const words = lyrics.join(" ").trim();
  if (words) {
    session.setLyrics(take, words);
    stream.push({ event: "vocal.lyrics", take: take.id, lyrics: words });
  }
}

function showListenState() {
  const labels: Record<ListenState, [string, Parameters<StatusLine["set"]>[1]]> = {
    listening: ["LISTENING", "listening"],
    idle: ["HOLD SPACE TO TALK", "idle"],
    off: [started ? "MIC OFF · PRESS M" : "PRESS START", "idle"],
    muted: ["MIC MUTED · SHIFT+M", "warn"],
    blocked: ["MIC BLOCKED · TYPE BELOW", "warn"],
    unsupported: ["NO SPEECH RECOGNITION IN THIS BROWSER · TYPE BELOW", "warn"],
  };
  const [text, kind] = labels[listenState];
  status.set(text, kind);
}

function elapsed(): number {
  return (performance.now() - sessionStart) / 1000;
}

function stamp(): Raw {
  return new Raw(`${elapsed().toFixed(2)}s`);
}

async function start() {
  if (started) return;
  started = true;
  sessionStart = performance.now();
  $("#start").classList.add("gone");
  await engine.start();
  speech.enable();
  // Open the mic now, not at the first recording, so the meter shows whether it hears you before you sing.
  void openMic();
  sync();
  showListenState();
  stream.push({ t: stamp(), event: "session.start", hint: "talk to start: 'we want some disco chords'" });
}

// --- songs: every song is kept in this browser -------------------------------------------------------

function saveSong(name: string | null): NameResult {
  const result = doc.save(name);
  if (result.ok && started) stream.push({ t: stamp(), event: "session.save", name: result.name });
  return result;
}

function openSong(id: string): NameResult {
  const result = doc.open(id);
  if (result.ok && started) stream.push({ t: stamp(), event: "session.open", name: result.name });
  status.answer(result.ok ? `“${result.name}”` : result.error);
  return result;
}

// --- the microphone ----------------------------------------------------------------------------------

async function openMic() {
  try {
    await recorder.useDevice(readMicChoice());
    micMeter.attach(recorder.input!);
    await showMicInputs();
    navigator.mediaDevices.addEventListener("devicechange", () => void showMicInputs());
  } catch (err) {
    micMeter.blocked(err instanceof Error ? err.message : String(err));
  }
}

/** Mute or unmute everything the mic feeds: voice commands, lyrics, the meter and recording. */
function setMicMuted(muted: boolean) {
  if (muted) recorder.cancel(); // a take being sung can't go on without the mic
  recorder.setMuted(muted);
  speech.setMuted(muted);
  micMeter.setMuted(muted);
  muteButton.setAttribute("aria-pressed", String(muted));
  muteButton.textContent = muted ? "🔇" : "🎙";
  muteButton.title = muted ? "Unmute the mic (or press Shift+M)" : "Mute the mic: no commands, no singing (or press Shift+M)";
  status.answer(muted ? "Mic muted" : "Mic on");
}

async function pickMic(deviceId: string) {
  try {
    await recorder.useDevice(deviceId);
    localStorage.setItem(MIC_KEY, deviceId);
  } catch (err) {
    stream.push({ event: "system.notice", message: `Couldn't open that microphone: ${err instanceof Error ? err.message : err}` });
  }
  await showMicInputs();
}

async function showMicInputs() {
  micMeter.showInputs(await listMicInputs(), recorder.deviceId);
}

function readMicChoice(): string | null {
  try {
    return localStorage.getItem(MIC_KEY);
  } catch {
    return null;
  }
}

function startNewSong() {
  doc.startNew();
  if (started) stream.push({ t: stamp(), event: "session.new", name: doc.name });
  status.answer("New song");
}

/** "save this as …", "load …", "new song", said out loud. Claude's reply is already on screen; this
 * replaces it when the command can't be carried out as said. */
function runSongCommand(command: SongCommand) {
  switch (command.action) {
    case "save": {
      const result = saveSong(command.name);
      if (!result.ok) status.answer(result.error);
      break;
    }
    case "load": {
      const stored = command.name ? library.findByName(command.name) : null;
      if (stored) openSong(stored.id);
      else status.answer(command.name ? `No song called “${command.name}”` : "Which song?");
      break;
    }
    case "new":
      startNewSong();
      break;
  }
}

const songs = new SongsPanel($<HTMLDialogElement>("#songs"), {
  list: () => library.list(),
  openId: () => doc.openId,
  currentName: () => (doc.draft ? "" : doc.name),
  save: saveSong,
  open: openSong,
  remove: (id) => doc.delete(id),
  startNew: startNewSong,
});
$("#songs-button").addEventListener("click", () => songs.open());

// Pick up where the last visit left off (the song that was open is kept, so this only reopens it).
const resumed = doc.resume();
if (resumed) {
  $("#resume-text").textContent = `Picks up where you left off: ${resumed.name} · ${describeSaved(resumed)}.`;
  $("#resume").hidden = false;
}
$("#fresh-button").addEventListener("click", startNewSong);
// Save before the page goes away. pagehide covers closing and reloading; on phones a hidden tab may be
// discarded without one, so going to the background saves too.
window.addEventListener("pagehide", () => doc.flush());
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "hidden") doc.flush();
});

// --- wiring -------------------------------------------------------------------------------------

engine.onNote((n) => {
  tunnel.note(n);
  chips.flash(n.trackId);
});

tunnel.start();
(function meter() {
  const fft = engine.analyser.getValue() as Float32Array;
  let sum = 0;
  for (let i = 0; i < fft.length; i++) sum += Math.max(0, (fft[i] + 100) / 70);
  tunnel.setEnergy(Math.min(1, sum / fft.length));
  requestAnimationFrame(meter);
})();
window.setInterval(() => started && stream.session(session.song, elapsed()), 1000);

$("#start-button").addEventListener("click", () => void start());
$("#check-button").addEventListener("click", async () => {
  const out = $("#check-result");
  out.textContent = "Checking…";
  try {
    const res = await fetch("/api/check");
    const body = await res.json();
    out.textContent = body.ok ? `Claude is ready (${body.model}, ${(body.ms / 1000).toFixed(1)}s)` : `Not connected: ${body.error}. The app will use offline rules.`;
  } catch (err) {
    out.textContent = `Couldn't reach the server: ${err}`;
  }
});

const input = $<HTMLInputElement>("#say");
$("#say-form").addEventListener("submit", (e) => {
  e.preventDefault();
  const text = input.value.trim();
  if (!text) return;
  input.value = "";
  if (!started) void start().then(() => say(text));
  else say(text);
});

window.addEventListener("keydown", (e) => {
  if (songs.isOpen) return; // the panel has its own keys (Escape closes it)
  if (e.target instanceof HTMLInputElement) {
    if (e.key === "Escape") e.target.blur();
    return;
  }
  if (e.code === "Space") {
    e.preventDefault();
    if (!e.repeat) speech.holdStart();
    return;
  }
  switch (e.key.toLowerCase()) {
    case "enter":
    case "/":
      e.preventDefault();
      input.focus();
      break;
    case "m":
      if (e.shiftKey) {
        setMicMuted(!recorder.isMuted);
        break;
      }
      // Before Start this only picks the mode; the mic opens when the session starts.
      speech.setMode(speech.mode === "hands-free" ? "push-to-talk" : "hands-free");
      status.answer(speech.mode === "hands-free" ? "Hands-free: just talk" : "Push-to-talk: hold Space");
      break;
    case "h":
      document.body.classList.toggle("clean");
      break;
    case "f":
      if (document.fullscreenElement) void document.exitFullscreen();
      else void document.documentElement.requestFullscreen();
      break;
    case "p":
      session.togglePlaying();
      break;
    case "t":
      if (!e.repeat) tapButton.tap(e.timeStamp);
      break;
    case "s":
      e.preventDefault(); // or the S lands in the name box
      songs.open();
      break;
    case "r":
      if (started && !recorder.recording) say("I want to put in a lead line, I'll sing it to you");
      break;
    case "escape":
      recorder.cancel(); // recordTake's cleanup restores the HUD and the mic
      break;
  }
});
window.addEventListener("keyup", (e) => {
  if (e.code === "Space" && e.target !== input) speech.holdEnd();
});

// For poking at it from the console: window.musicMaker.say("bring in a bass line")
Object.assign(window, {
  musicMaker: {
    say,
    song: () => session.song,
    takes: () => session.takes,
    audio: () => ({ context: Tone.getContext().state, transport: Tone.getTransport().state, step: engine.currentStep }),
  },
});

if (import.meta.env.DEV) {
  // Dev-only: pretend a melody was just sung, to try the lead/vocal path without a microphone.
  Object.assign((window as unknown as { musicMaker: object }).musicMaker, {
    fakeTake(notes: MelodyTake["notes"], words = "", trackId = "lead") {
      const { song } = session;
      if (!song.tracks.some((t) => t.id === trackId)) session.replaceSong({ ...song, tracks: [...song.tracks, makeTrack("lead", { id: trackId })] });
      queue = queue.then(() => {
        lyrics = words ? [words] : [];
        return finishTake({ bars: 4, startBar: Math.floor(engine.currentStep / STEPS_PER_BAR), notes }, trackId);
      });
    },
  });
}

showListenState();
