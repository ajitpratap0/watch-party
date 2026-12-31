import { describe, expect, it } from "vitest";
import {
  MAX_MEMBERS,
  REACTIONS,
  REACT_BURST,
  REACT_PER_SEC,
  applyControl,
  canJoin,
  applyHeartbeat,
  catchUp,
  expectedPosition,
  HOST_GRACE_MS,
  initialState,
  nextHost,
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

  it("ignores a report read before the last change", () => {
    expect(applyHeartbeat(playing, { pos: 0, playing: false, at: T0 - 50 }, T0 + 50)).toBeNull();
    expect(applyHeartbeat(playing, { pos: 0, playing: false, at: T0 + 10 }, T0 + 50)).toMatchObject({ playing: false });
  });

  it("credits the time a heartbeat spent on the network", () => {
    // Host read 7s at T0+9.7s; it arrives at T0+10s, when the host is at 7.3s.
    const fixed = applyHeartbeat(playing, { pos: 7, playing: true, at: T0 + 9_700 }, T0 + 10_000)!;
    expect(fixed.position).toBeCloseTo(7.3);
    // In step once the delay is counted: no correction.
    expect(applyHeartbeat(playing, { pos: 9.7, playing: true, at: T0 + 9_700 }, T0 + 10_000)).toBeNull();
  });
});

describe("network delay on host controls", () => {
  const loaded = applyControl(initialState(T0), { op: "load", mediaId: "x" }, T0);

  it("play lands where the host is when it arrives", () => {
    const s = applyControl(loaded, { op: "play", pos: 20, at: T0 + 1000 }, T0 + 1250);
    expect(s.position).toBeCloseTo(20.25);
    expect(s.refTime).toBe(T0 + 1250);
  });

  it("pause keeps the reported position", () => {
    const playing = applyControl(loaded, { op: "play" }, T0);
    expect(applyControl(playing, { op: "pause", pos: 30, at: T0 }, T0 + 400).position).toBe(30);
  });

  it("seek adds the delay only while playing", () => {
    const playing = applyControl(loaded, { op: "play" }, T0);
    expect(applyControl(playing, { op: "seek", pos: 50, at: T0 + 100 }, T0 + 300).position).toBeCloseTo(50.2);
    expect(applyControl(loaded, { op: "seek", pos: 50, at: T0 + 100 }, T0 + 300).position).toBe(50);
  });

  it("caps the credited delay and ignores clocks from the future", () => {
    expect(catchUp(10, T0 - 60_000, T0, true, 1)).toBeCloseTo(15);
    expect(catchUp(10, T0 + 5_000, T0, true, 1)).toBe(10);
    expect(catchUp(10, undefined, T0, true, 1)).toBe(10);
    expect(catchUp(10, T0 - 1000, T0, true, 2)).toBeCloseTo(12);
  });
});

describe("parseClientMessage", () => {
  it("accepts valid messages", () => {
    expect(parseClientMessage('{"t":"ping","c":5}')).toEqual({ t: "ping", c: 5 });
    expect(parseClientMessage('{"t":"ctl","op":"load","mediaId":"dQw4w9WgXcQ"}')).toEqual({ t: "ctl", op: "load", mediaId: "dQw4w9WgXcQ" });
    expect(parseClientMessage('{"t":"ctl","op":"play","pos":4,"at":9}')).toEqual({ t: "ctl", op: "play", pos: 4, at: 9 });
    expect(parseClientMessage('{"t":"hb","pos":4,"playing":true,"at":9}')).toEqual({ t: "hb", pos: 4, playing: true, at: 9 });
  });

  it("rejects malformed or hostile input", () => {
    for (const bad of [
      "not json",
      "null",
      '{"t":"ctl","op":"seek"}',
      '{"t":"ctl","op":"load","mediaId":"<script>"}',
      '{"t":"ctl","op":"play","pos":"10"}',
      '{"t":"chat","text":5}',
      '{"t":"ctl","op":"seek","pos":3,"at":"soon"}',
      '{"t":"hb","pos":3,"playing":true,"at":null}',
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

describe("nextHost", () => {
  it("keeps a host who drops off for the grace period", () => {
    const away = nextHost("a", null, ["b"], "a", T0);
    expect(away).toEqual({ host: "a", awaySince: T0 });
    expect(nextHost("a", T0, ["b"], "a", T0 + HOST_GRACE_MS - 1)).toEqual({ host: "a", awaySince: T0 });
  });

  it("hands over once the grace period is over", () => {
    expect(nextHost("a", T0, ["b"], "a", T0 + HOST_GRACE_MS)).toEqual({ host: "b", awaySince: null });
  });

  it("clears the away mark when the host comes back", () => {
    expect(nextHost("a", T0, ["b", "a"], "a", T0 + 5000)).toEqual({ host: "a", awaySince: null });
  });

  it("hands over at once when the grace period is 0", () => {
    expect(nextHost("a", null, ["b"], "a", T0, 0)).toEqual({ host: "b", awaySince: null });
  });

  it("picks someone straight away when there is no host yet", () => {
    expect(nextHost(null, null, ["c", "d"], "a", T0)).toEqual({ host: "c", awaySince: null });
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

describe("reactions", () => {
  it("accepts every allow-listed emoji", () => {
    for (const e of REACTIONS) {
      expect(parseClientMessage(JSON.stringify({ t: "react", e }))).toEqual({ t: "react", e });
    }
  });

  it("rejects anything else", () => {
    for (const e of ["💩", "", "❤", "❤️❤️", 1, null, undefined, ["🔥"], { e: "🔥" }]) {
      expect(parseClientMessage(JSON.stringify({ t: "react", e }))).toBeNull();
    }
    expect(parseClientMessage(JSON.stringify({ t: "react" }))).toBeNull();
  });

  it("drops extra fields", () => {
    expect(parseClientMessage(JSON.stringify({ t: "react", e: "🔥", from: "mallory", at: 1 }))).toEqual({ t: "react", e: "🔥" });
  });

  it("allows a burst, then refills at the reaction rate", () => {
    let b = { tokens: REACT_BURST, at: T0 };
    let ok: boolean;
    for (let i = 0; i < REACT_BURST; i++) {
      [ok, b] = takeToken(b, T0, REACT_BURST, REACT_PER_SEC);
      expect(ok).toBe(true);
    }
    [ok, b] = takeToken(b, T0, REACT_BURST, REACT_PER_SEC);
    expect(ok).toBe(false);
    // One second later, REACT_PER_SEC more get through.
    let t = T0 + 1000;
    for (let i = 0; i < REACT_PER_SEC; i++) {
      [ok, b] = takeToken(b, t, REACT_BURST, REACT_PER_SEC);
      expect(ok).toBe(true);
    }
    [ok, b] = takeToken(b, t, REACT_BURST, REACT_PER_SEC);
    expect(ok).toBe(false);
  });
});

describe("canJoin", () => {
  const room = (n: number) => Array.from({ length: n }, (_, i) => `u${i}`);

  it("lets people in up to MAX_MEMBERS", () => {
    expect(MAX_MEMBERS).toBe(8);
    expect(canJoin([], "a")).toBe(true);
    expect(canJoin(room(7), "new")).toBe(true);
    expect(canJoin(room(8), "new")).toBe(false);
  });

  it("always lets someone already in the room back in", () => {
    expect(canJoin(room(8), "u3")).toBe(true);
  });

  it("counts distinct people, not devices", () => {
    expect(canJoin([...room(7), "u0", "u1"], "new")).toBe(true);
  });
});
