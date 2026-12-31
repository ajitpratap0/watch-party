import { companionApp } from "./companion";

/**
 * Live matches. Every phone and TV gets the feed at its own delay, so a match
 * room has no shared clock. It keeps how far each person's screen runs behind,
 * and each phone holds back chat and reactions from people who are ahead.
 *
 * Only the differences between people matter. They come from a "line-up":
 * everyone taps when they see the same named ball. Naming the over keeps the
 * taps comparable even when one screen is a whole ball behind another.
 */
export interface MatchRoom {
  /** Seconds behind the earliest screen, by user id. Missing means not set. */
  delays: Record<string, number>;
  line: LineUp | null;
}

export interface LineUp {
  id: string;
  /** Everyone taps on the first ball of this over. */
  over: number;
  by: string;
  until: number;
  /** `delays` without this line-up's taps, so late taps can be worked in. */
  before: Record<string, number>;
  /** Server time (ms) at which each person saw the ball. */
  taps: Record<string, number>;
  /** Someone dropped out; when to stop waiting for their tap. */
  recheck?: number;
}

export type MatchAction = { t: "match" } & (
  | { op: "delay"; s: number | null }
  | { op: "line"; over: number }
  | { op: "tap"; id: string; at?: number }
  | { op: "stop"; id: string }
);

export interface MatchSnapshot {
  t: "match";
  delays: Record<string, number>;
  line: { id: string; over: number; by: string; until: number; tapped: string[] } | null;
}

export const MAX_DELAY_S = 180;
export const MAX_OVER = 20;
export const LINE_UP_MS = 10 * 60_000;
/** A tap may have spent this long on the network. */
const MAX_TAP_LAG_MS = 5000;
/** People remembered per room, so someone who reconnects keeps their delay. */
const MAX_DELAYS = 50;

export const emptyMatch = (): MatchRoom => ({ delays: {}, line: null });

/** "hs:live-abc": the title is a live match. Older apps see an ordinary title. */
export const isLiveMatch = (mediaId: string | null): boolean =>
  companionApp(mediaId) !== null && mediaId!.slice(mediaId!.indexOf(":") + 1).startsWith("live-");

const isNum = (x: unknown): x is number => typeof x === "number" && Number.isFinite(x);
const isId = (x: unknown): x is string => typeof x === "string" && /^[a-zA-Z0-9_-]{1,64}$/.test(x);
const tenths = (s: number) => Math.round(Math.min(MAX_DELAY_S, Math.max(0, s)) * 10) / 10;

export function parseMatch(m: Record<string, unknown>): MatchAction | null {
  const { op, s, over, id, at } = m;
  switch (op) {
    case "delay":
      if (s === null) return { t: "match", op, s };
      return isNum(s) && s >= 0 && s <= MAX_DELAY_S ? { t: "match", op, s } : null;
    case "line":
      return Number.isInteger(over) && (over as number) >= 1 && (over as number) <= MAX_OVER
        ? { t: "match", op, over: over as number } : null;
    case "tap":
      if (!isId(id) || (at !== undefined && !isNum(at))) return null;
      return { t: "match", op, id, ...(at !== undefined ? { at } : {}) };
    case "stop":
      return isId(id) ? { t: "match", op, id } : null;
    default:
      return null;
  }
}

/** Work the taps into the delays. One tap alone says nothing. */
function lineUpDelays(line: LineUp, present: readonly string[]): Record<string, number> | null {
  const tapped = Object.entries(line.taps).sort((a, b) => a[1] - b[1]);
  if (tapped.length < 2) return null;
  const [first, start] = tapped[0];
  // Someone who hasn't tapped may still be ahead of everyone who has. Keep the
  // earliest tapper where they were until the whole room has been measured.
  const others = present.some((id) => !(id in line.taps) && line.before[id] !== undefined);
  const base = others ? line.before[first] ?? 0 : 0;
  return {
    ...line.before,
    ...Object.fromEntries(tapped.map(([id, at]) => [id, tenths(base + (at - start) / 1000)])),
  };
}

/** The room after `user` acts, or null when nothing changes. */
export function applyMatch(
  room: MatchRoom,
  msg: MatchAction,
  user: string,
  host: string | null,
  present: readonly string[],
  now: number,
): MatchRoom | null {
  const line = room.line && room.line.until > now ? room.line : null;
  switch (msg.op) {
    case "delay": {
      const set = (all: Record<string, number>) => {
        const { [user]: _, ...rest } = all;
        // Newest last, so the oldest entries are the ones forgotten.
        return Object.fromEntries(
          [...Object.entries(rest), ...(msg.s === null ? [] : [[user, tenths(msg.s)] as const])].slice(-MAX_DELAYS),
        );
      };
      // Their own number beats their tap.
      const taps = { ...line?.taps };
      delete taps[user];
      return { delays: set(room.delays), line: line && { ...line, before: set(line.before), taps } };
    }
    case "line":
      if (line) return null;
      return {
        delays: room.delays,
        line: { id: crypto.randomUUID(), over: msg.over, by: user, until: now + LINE_UP_MS, before: room.delays, taps: {} },
      };
    case "tap": {
      if (!line || line.id !== msg.id || line.taps[user] !== undefined) return null;
      const at = Math.min(now, Math.max(now - MAX_TAP_LAG_MS, msg.at ?? now));
      const next = { ...line, taps: { ...line.taps, [user]: at } };
      // Someone who just dropped may still come back to tap.
      const done = (line.recheck ?? 0) <= now && present.length > 1 && present.every((id) => next.taps[id] !== undefined);
      return { delays: lineUpDelays(next, present) ?? room.delays, line: done ? null : next };
    }
    case "stop":
      return line?.id === msg.id && (line.by === user || host === user) ? { delays: room.delays, line: null } : null;
  }
}

/** Close the line-up if the people still here have all tapped, unless someone who dropped may return. */
export function withoutAbsent(room: MatchRoom, present: readonly string[], now: number): MatchRoom {
  const { line } = room;
  if (!line || line.until <= now || line.recheck !== undefined || present.some((id) => line.taps[id] === undefined)) return room;
  return { delays: lineUpDelays(line, present) ?? room.delays, line: null };
}

/** Forget someone who was removed or deleted their account. */
export function withoutPerson(room: MatchRoom, user: string): MatchRoom {
  const drop = <T>(all: Record<string, T>) => Object.fromEntries(Object.entries(all).filter(([id]) => id !== user));
  const line = room.line && { ...room.line, before: drop(room.line.before), taps: drop(room.line.taps) };
  return { delays: drop(room.delays), line };
}

export function matchSnapshot(room: MatchRoom, now: number): MatchSnapshot {
  const line = room.line && room.line.until > now ? room.line : null;
  return {
    t: "match",
    delays: room.delays,
    line: line && { id: line.id, over: line.over, by: line.by, until: line.until, tapped: Object.keys(line.taps) },
  };
}
