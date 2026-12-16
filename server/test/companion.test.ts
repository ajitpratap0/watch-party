import { describe, expect, it } from "vitest";
import { COMPANION_APPS, companionApp, companionUrl, isValidCompanionId, storeUrl } from "../src/companion";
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
