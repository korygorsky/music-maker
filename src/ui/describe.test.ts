import { describe, expect, it } from "vitest";
import { emptySong } from "../song/model";
import { makeTrack } from "../song/ops";
import { makeOp } from "../song/schema";
import { describeOp } from "./describe";

describe("describeOp", () => {
  it("survives a track op with no track (the schema allows it)", () => {
    const song = emptySong();
    expect(describeOp(makeOp({ action: "add_track" }), song, song)).toMatchObject({ skipped: "no track given" });
    expect(describeOp(makeOp({ action: "update_track" }), song, song)).toMatchObject({ skipped: "no track given" });
  });

  it("names a new part the way the video's overlay did", () => {
    const song = emptySong();
    const op = makeOp({ action: "add_track", track: makeTrack("bass", { instrument: "live_bass", pattern: "live" }) });
    expect(describeOp(op, song, song)).toEqual({ action: "compose.generate_bassline", inst: "live_bass", pattern: "live" });
  });

  it("shows only what changed in an update", () => {
    const organ = makeTrack("chords", { instrument: "organ" });
    const before = { ...emptySong(), tracks: [organ] };
    const op = makeOp({ action: "update_track", track: { ...organ, fx: { ...organ.fx, leslie: 0.75 } } });
    expect(describeOp(op, before, before)).toEqual({ action: "sound.update", track: "chords", fx: { leslie: 0.75 } });
  });
});
