import { describe, expect, it } from "vitest";
import {
  applyControl,
  applyHeartbeat,
  expectedPosition,
  initialState,
  parseClientMessage,
  pickHost,
  takeToken,
} from "../src/protocol";

const T0 = 1_000_000;

describe("expectedPosition", () => {
  it("advances only while playing, scaled by rate", () => {
    const s = { ...initialState(T0), mediaId: "abc", playing: true, position: 10, rate: 1.5 };
    expect(expectedPosition(s, T0 + 2000)).toBeCloseTo(13);
    expect(expectedPosition({ ...s, playing: false }, T0 + 2000)).toBe(10);
  });
});

describe("applyControl", () => {
  const loaded = applyControl(initialState(T0), { op: "load", mediaId: "dQw4w9WgXcQ" }, T0);

  it("load resets to a paused start and bumps version", () => {
    expect(loaded).toMatchObject({ mediaId: "dQw4w9WgXcQ", playing: false, position: 0, rate: 1, version: 1 });
  });

  it("play then pause keeps the elapsed time", () => {
    const playing = applyControl(loaded, { op: "play" }, T0 + 1000);
    const paused = applyControl(playing, { op: "pause" }, T0 + 6000);
    expect(paused.playing).toBe(false);
    expect(paused.position).toBeCloseTo(5);
    expect(paused.version).toBe(3);
  });

  it("seek clamps negatives and NaN to zero", () => {
    expect(applyControl(loaded, { op: "seek", pos: -4 }, T0).position).toBe(0);
    expect(applyControl(loaded, { op: "seek", pos: NaN }, T0).position).toBe(0);
  });

  it("rate is clamped", () => {
    expect(applyControl(loaded, { op: "rate", rate: 9 }, T0).rate).toBe(2);
    expect(applyControl(loaded, { op: "rate", rate: 0 }, T0).rate).toBe(0.25);
  });

  it("a rate change re-anchors so elapsed time at the old rate is kept", () => {
    const playing = applyControl(loaded, { op: "play" }, T0);
    const faster = applyControl(playing, { op: "rate", rate: 2 }, T0 + 4000);
    expect(expectedPosition(faster, T0 + 4000)).toBeCloseTo(4);
    expect(expectedPosition(faster, T0 + 5000)).toBeCloseTo(6);
  });
});

describe("applyHeartbeat", () => {
  const playing = applyControl(applyControl(initialState(T0), { op: "load", mediaId: "x" }, T0), { op: "play" }, T0);

  it("ignores small drift", () => {
    expect(applyHeartbeat(playing, { pos: 10.3, playing: true }, T0 + 10_000)).toBeNull();
  });

  it("re-anchors to the host when it falls behind (buffering, ads)", () => {
    const fixed = applyHeartbeat(playing, { pos: 7, playing: true }, T0 + 10_000)!;
    expect(fixed.position).toBe(7);
    expect(fixed.refTime).toBe(T0 + 10_000);
    expect(fixed.version).toBe(playing.version + 1);
  });

  it("does nothing before media is loaded", () => {
    expect(applyHeartbeat(initialState(T0), { pos: 5, playing: true }, T0)).toBeNull();
  });
});

describe("parseClientMessage", () => {
  it("accepts valid messages", () => {
    expect(parseClientMessage('{"t":"ping","c":5}')).toEqual({ t: "ping", c: 5 });
    expect(parseClientMessage('{"t":"ctl","op":"load","mediaId":"dQw4w9WgXcQ"}')).toEqual({ t: "ctl", op: "load", mediaId: "dQw4w9WgXcQ" });
  });

  it("rejects malformed or hostile input", () => {
    for (const bad of [
      "not json",
      "null",
      '{"t":"ctl","op":"seek"}',
      '{"t":"ctl","op":"load","mediaId":"<script>"}',
      '{"t":"ctl","op":"play","pos":"10"}',
      '{"t":"chat","text":5}',
      '{"t":"nope"}',
    ]) {
      expect(parseClientMessage(bad)).toBeNull();
    }
  });
});

describe("takeToken", () => {
  it("allows a burst of 5 then refills at 1/s", () => {
    let b = { tokens: 5, at: T0 };
    let ok = true;
    for (let i = 0; i < 5; i++) [ok, b] = takeToken(b, T0);
    expect(ok).toBe(true);
    [ok, b] = takeToken(b, T0);
    expect(ok).toBe(false);
    [ok, b] = takeToken(b, T0 + 1000);
    expect(ok).toBe(true);
  });
});

describe("pickHost", () => {
  it("keeps a present host, else prefers the creator, else the earliest joiner", () => {
    expect(pickHost("b", ["a", "b"], "a")).toBe("b");
    expect(pickHost("z", ["c", "a"], "a")).toBe("a");
    expect(pickHost("z", ["c", "d"], "a")).toBe("c");
    expect(pickHost(null, [], "a")).toBeNull();
  });
});

describe("voice messages", () => {
  it("accepts announce and leave, rejects junk", () => {
    expect(parseClientMessage(JSON.stringify({ t: "voice", sessionId: "s1", track: "mic", muted: false }))).toEqual({
      t: "voice",
      sessionId: "s1",
      track: "mic",
      muted: false,
    });
    expect(parseClientMessage(JSON.stringify({ t: "voice", leave: true }))).toEqual({ t: "voice", leave: true });
    expect(parseClientMessage(JSON.stringify({ t: "voice", sessionId: "s1", track: "mic" }))).toBeNull();
    expect(parseClientMessage(JSON.stringify({ t: "voice", sessionId: "s1", track: "bad name!", muted: false }))).toBeNull();
    expect(parseClientMessage(JSON.stringify({ t: "voice", sessionId: "x".repeat(200), track: "mic", muted: false }))).toBeNull();
  });
});
