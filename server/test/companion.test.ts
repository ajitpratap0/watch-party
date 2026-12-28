import { describe, expect, it } from "vitest";
import { COMPANION_APPS, companionApp, companionUrl, isValidCompanionId, storeUrl } from "../src/companion";
import { applyWatch, type WatchMember } from "../src/watch";
import {
  applyControl,
  applyHeartbeat,
  countdownRemaining,
  COUNTDOWN_MS,
  expectedPosition,
  initialState,
  MAX_TITLE_LENGTH,
  parseClientMessage,
} from "../src/protocol";

const T0 = 1_000_000;

describe("companion registry", () => {
  it("has unique prefixes that fit a media id", () => {
    const prefixes = COMPANION_APPS.map((a) => a.prefix);
    expect(new Set(prefixes).size).toBe(prefixes.length);
    for (const p of prefixes) expect(p).toMatch(/^[a-z0-9]{1,4}$/);
  });

  it("looks apps up by media id; YouTube ids are not companion ids", () => {
    expect(companionApp("nf:80100172")?.name).toBe("Netflix");
    expect(companionApp("pv:0QK1TABCDEF")?.appId).toBe("prime");
    expect(companionApp("dQw4w9WgXcQ")).toBeNull();
    expect(companionApp("zz:1")).toBeNull();
    expect(companionApp(null)).toBeNull();
    expect(isValidCompanionId("nf:1")).toBe(true);
    expect(isValidCompanionId("nf:")).toBe(false);
    expect(isValidCompanionId(":1")).toBe(false);
    expect(isValidCompanionId("zz:1")).toBe(false);
  });

  it("deep-links a known title id, else searches the title, else opens the app", () => {
    expect(companionUrl("nf:80100172")).toBe("https://www.netflix.com/title/80100172");
    expect(companionUrl("nf:q-abc", "Stranger Things")).toBe("https://www.netflix.com/search?q=Stranger%20Things");
    expect(companionUrl("hs:q-abc", "RRR & more")).toBe("https://www.hotstar.com/in/explore?search_query=RRR%20%26%20more");
    expect(companionUrl("z5:q-abc")).toBe("https://www.zee5.com/");
    expect(companionUrl("dQw4w9WgXcQ")).toBeNull();
    expect(storeUrl(companionApp("nf:1")!)).toBe("https://play.google.com/store/apps/details?id=com.netflix.mediaclient");
  });
});

describe("countdown", () => {
  const loaded = applyControl(initialState(T0), { op: "load", mediaId: "nf:80100172", title: "Stranger Things" }, T0);

  it("load keeps the human title", () => {
    expect(loaded.mediaTitle).toBe("Stranger Things");
    expect(applyControl(loaded, { op: "load", mediaId: "dQw4w9WgXcQ" }, T0).mediaTitle).toBeNull();
  });

  it("starts playing COUNTDOWN_MS after the server accepts it, holding at pos until then", () => {
    const s = applyControl(loaded, { op: "countdown", pos: 754 }, T0 + 1000);
    expect(s).toMatchObject({ playing: true, position: 754, refTime: T0 + 1000 + COUNTDOWN_MS, version: loaded.version + 1 });
    expect(countdownRemaining(s, T0 + 1000)).toBe(COUNTDOWN_MS);
    expect(expectedPosition(s, T0 + 1000)).toBe(754);
    expect(expectedPosition(s, T0 + 3000)).toBe(754);
    expect(countdownRemaining(s, T0 + 1000 + COUNTDOWN_MS)).toBe(0);
    expect(expectedPosition(s, T0 + 1000 + COUNTDOWN_MS + 2000)).toBeCloseTo(756);
  });

  it("without pos counts down from where the room is", () => {
    const playing = applyControl(loaded, { op: "play", pos: 10 }, T0);
    const s = applyControl(playing, { op: "countdown" }, T0 + 5000);
    expect(s.position).toBeCloseTo(15);
    expect(s.refTime).toBe(T0 + 5000 + COUNTDOWN_MS);
  });

  it("host heartbeats during the countdown don't undo it", () => {
    const s = applyControl(loaded, { op: "countdown", pos: 60 }, T0);
    expect(applyHeartbeat(s, { pos: 0, playing: false }, T0 + 1000)).toBeNull();
    expect(applyHeartbeat(s, { pos: 60, playing: true, at: T0 + 900 }, T0 + 1000)).toBeNull();
    // Afterwards heartbeats correct as usual.
    expect(applyHeartbeat(s, { pos: 0, playing: false }, T0 + COUNTDOWN_MS + 1000)?.playing).toBe(false);
  });

  it("seek and rate keep a pending countdown; pause cancels it", () => {
    const s = applyControl(loaded, { op: "countdown", pos: 60 }, T0);
    const seeked = applyControl(s, { op: "seek", pos: 90, at: T0 }, T0 + 1000);
    expect(seeked.refTime).toBe(s.refTime);
    expect(expectedPosition(seeked, T0 + 2000)).toBe(90);
    expect(applyControl(s, { op: "rate", rate: 1.5 }, T0 + 1000).refTime).toBe(s.refTime);
    const paused = applyControl(s, { op: "pause" }, T0 + 1000);
    expect(paused).toMatchObject({ playing: false, position: 60 });
    expect(countdownRemaining(paused, T0 + 1000)).toBe(0);
  });
});

describe("parseClientMessage (companion)", () => {
  it("accepts countdown, at and titled loads", () => {
    expect(parseClientMessage('{"t":"ctl","op":"countdown"}')).toEqual({ t: "ctl", op: "countdown" });
    expect(parseClientMessage('{"t":"ctl","op":"countdown","pos":12.5}')).toEqual({ t: "ctl", op: "countdown", pos: 12.5 });
    expect(parseClientMessage('{"t":"at","pos":754}')).toEqual({ t: "at", pos: 754 });
    expect(parseClientMessage('{"t":"ctl","op":"load","mediaId":"nf:80100172","title":"  Dark  "}')).toEqual({
      t: "ctl",
      op: "load",
      mediaId: "nf:80100172",
      title: "Dark",
    });
    // An empty title is dropped rather than stored.
    expect(parseClientMessage('{"t":"ctl","op":"load","mediaId":"nf:1","title":" "}')).toEqual({ t: "ctl", op: "load", mediaId: "nf:1" });
  });

  it("rejects bad companion input", () => {
    for (const bad of [
      '{"t":"ctl","op":"countdown","pos":"1"}',
      '{"t":"at"}',
      '{"t":"at","pos":-1}',
      '{"t":"at","pos":"12:34"}',
      '{"t":"at","pos":1e9}',
      '{"t":"ctl","op":"load","mediaId":"zz:123"}',
      '{"t":"ctl","op":"load","mediaId":"nf:"}',
      '{"t":"ctl","op":"load","mediaId":"nf:1","title":5}',
      JSON.stringify({ t: "ctl", op: "load", mediaId: "nf:1", title: "x".repeat(MAX_TITLE_LENGTH + 1) }),
    ]) {
      expect(parseClientMessage(bad)).toBeNull();
    }
  });
});

describe("versioned Netflix messages", () => {
  const parse = (m: unknown) => parseClientMessage(JSON.stringify(m));
  const base = { t: "watch", version: 4 };

  it("lets only the current host pause at the exact server position beyond the 48-hour input limit", () => {
    const loaded = applyControl(initialState(T0), { op: "load", mediaId: "nf:1", pos: 172800 }, T0);
    const playing = applyControl(loaded, { op: "play" }, T0);
    const pause = parse({ t: "watch", op: "pause", version: playing.version });
    expect(pause).toEqual({ t: "watch", op: "pause", version: playing.version });
    if (pause?.t !== "watch") throw new Error("Expected a watch action");
    const accounts = new Map<string, WatchMember>([["host", {}], ["guest", {}]]);
    const now = T0 + 1250;
    expect(applyWatch(pause, playing, "guest", "host", accounts, now)).toEqual({ error: "not_host" });
    expect(applyWatch({ ...pause, version: loaded.version }, playing, "host", "host", accounts, now))
      .toEqual({ error: "bad_message" });
    expect(applyWatch(pause, playing, "host", "host", accounts, now))
      .toMatchObject({ playback: { playing: false, position: 172801.25, refTime: now, version: playing.version + 1 } });
  });

  it("rejects actions before a title loads, and expired asks even if the alarm is late", () => {
    const empty = initialState(T0);
    const accounts = new Map<string, WatchMember>([["host", {}], ["guest", {}]]);
    const ready = { t: "watch", op: "ready", version: 0, status: "ready" } as const;
    expect(applyWatch(ready, empty, "host", "host", accounts, T0)).toEqual({ error: "bad_message" });
    const paused = applyControl(empty, { op: "load", mediaId: "nf:1" }, T0);
    const playing = applyControl(paused, { op: "play" }, T0);
    const ask = { t: "watch", op: "ask", host: "host", version: playing.version } as const;
    expect(applyWatch(ask, playing, "visitor", "host", accounts, T0)).toEqual({ error: "bad_message" });
    expect(applyWatch(ask, playing, "host", "host", accounts, T0)).toEqual({ error: "bad_message" });
    expect(applyWatch({ ...ready, version: playing.version }, playing, "guest", "host", accounts, T0)).toEqual({ error: "bad_message" });
    const accept = { ...ask, op: "accept", id: "req" } as const;
    const expiresAt = T0 + 30000;
    accounts.set("guest", { signal: { host: "host", id: "req", version: playing.version, expiresAt } });
    expect(applyWatch(accept, playing, "host", "host", accounts, expiresAt - 1))
      .toMatchObject({ playback: { playing: false, position: 29.999 } });
    expect(applyWatch(accept, playing, "host", "host", accounts, expiresAt)).toEqual({ error: "bad_message" });
  });

  it("preserves versions and accepted delays, never caller-supplied identity or expiry", () => {
    for (const action of [
      { op: "ready", status: "wait" }, { op: "ready", status: "clear" }, { op: "ready", status: "ready" },
      { op: "ask", host: "host" }, { op: "withdraw", id: "abc" }, { op: "accept", id: "abc" }, { op: "decline", id: "abc" },
      { op: "pause", pos: 172800 }, { op: "countdown", delayMs: 3500, pos: 0 }, { op: "countdown", delayMs: 15000, pos: 1.5 },
    ]) {
      expect(parse({ ...base, ...action, from: "host", expiresAt: 1 })).toEqual({ ...base, ...action });
    }
    expect(parse({ t: "at", pos: 1, version: 0 })).toEqual({ t: "at", pos: 1, version: 0 });
  });

  it("rejects malformed versions, signals, positions and unnegotiated countdown fields", () => {
    for (const version of [-1, 0.5, 2 ** 53, "1", null]) {
      expect(parse({ ...base, op: "ask", version })).toBeNull();
      expect(parse({ t: "at", pos: 1, version })).toBeNull();
    }
    for (const action of [
      { op: "ask", host: "host", version: undefined }, { op: "unknown" }, { op: "ready", status: "away" },
      { op: "ask" }, { op: "ask", host: "" }, { op: "ask", host: "h".repeat(129) }, { op: "withdraw" },
      { op: "accept" }, { op: "decline", id: "" }, { op: "accept", id: "x".repeat(200) },
      { op: "pause", pos: null }, { op: "pause", pos: "1" }, { op: "pause", pos: -1 }, { op: "pause", pos: 172801 },
      { op: "countdown", pos: 1 }, { op: "countdown", delayMs: 3500 }, { op: "countdown", pos: 1, delayMs: 15001 },
      { op: "countdown", pos: 1, delayMs: "15000" }, { op: "countdown", pos: 172801, delayMs: 15000 },
    ]) expect(parse({ ...base, ...action })).toBeNull();
    expect(parse({ t: "ctl", op: "countdown", delayMs: 15000 })).toBeNull();
    expect(parse({ t: "ctl", op: "countdown", version: 1, delayMs: 3000 })).toBeNull();
  });
});
