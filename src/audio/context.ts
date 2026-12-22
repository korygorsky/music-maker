import * as Tone from "tone";

/** Tone's context as the Web Audio context it wraps, for native nodes and libraries that take one. */
export function rawAudioContext(): AudioContext {
  return Tone.getContext().rawContext as AudioContext;
}
