/**
 * Watch party wire protocol (v1) and the pure room-state logic.
 *
 * Everything here is free of Cloudflare APIs so it can be unit-tested and
 * mirrored 1:1 in the Dart client (app/lib/sync/protocol.dart).
 *
 * Model: the room holds one timestamped playback state. Any client can
 * compute where playback should be "now" from (position, refTime, rate),
 * after correcting its own clock with the NTP-style ping/pong offset.
 */

import { isValidCompanionId } from "./companion";
import { parseMatch, type MatchAction, type MatchSnapshot } from "./match";
import type { RoomOptions } from "./room-options";

export const PROTOCOL_VERSION = 1;

export interface PlaybackState {
  /** YouTube video id, companion-mode title id or file id (see `isFileId`); null before anything is loaded. */
  mediaId: string | null;
  playing: boolean;
  /** Seconds into the media at `refTime`. */
  position: number;
  /** Server clock (ms since epoch) at which `position` was true. */
  refTime: number;
  /** Playback rate, 0.25 to 2. */
  rate: number;
  /** Increments on every accepted change. */
  version: number;
  /** Human title for companion-mode media ("Stranger Things S4E1"); null if not given. */
  mediaTitle: string | null;
}

export interface Member {
  id: string;
  name: string;
  image?: string | null;
}

/** One phone publishing its mic to the SFU. Keyed by connection: one user may join from two devices. */
export interface VoicePeer {
  conn: string;
  userId: string;
  sessionId: string;
  track: string;
  muted: boolean;
}

/**
 * `at` (optional) is the sender's server-clock time (ms) when `pos` was read,
 * so the server can add the time the message spent on the network.
 */
export type ControlOp =
  | { op: "play"; pos?: number; at?: number }
  | { op: "pause"; pos?: number; at?: number }
  | { op: "seek"; pos: number; at?: number }
  | { op: "load"; mediaId: string; pos?: number; title?: string }
  | { op: "rate"; rate: number }
  /** Companion mode: everyone presses play together, COUNTDOWN_MS from now. */
  | { op: "countdown"; pos?: number; delayMs?: CountdownDelay; version?: number };

export const LONG_COUNTDOWN_MS = 15000;
type CountdownDelay = typeof COUNTDOWN_MS | typeof LONG_COUNTDOWN_MS;
export type WatchStatus = "ready" | "wait";
export type WatchAction = { t: "watch"; version: number } & (
  | { op: "ready"; status: WatchStatus | "clear" }
  | { op: "ask"; host: string }
  | { op: "withdraw"; id: string }
  | { op: "accept" | "decline"; id: string }
  | { op: "countdown"; delayMs: CountdownDelay; pos: number }
  | { op: "pause"; pos?: number }
);

export interface WatchSnapshot {
  t: "watch";
  version: number;
  host: string | null;
  ready: { from: string; status: WatchStatus; expiresAt: number }[];
  requests: { from: string; id: string; expiresAt: number }[];
}

export const VOICE_OPS = ["ice", "session", "publish", "tracks", "renegotiate", "close"] as const;
export type VoiceOp = (typeof VOICE_OPS)[number];
/** Longest voice signalling request, over HTTP or the socket. */
export const MAX_VOICE_BODY = 100_000;

/** Client → server */
export type ClientMessage =
  | { t: "ping"; c: number }
  | ({ t: "ctl" } & ControlOp)
  | { t: "hb"; pos: number; playing: boolean; at?: number }
  | { t: "chat"; text: string }
  | { t: "host"; to: string }
  /** A quick emoji reaction; `e` must be one of REACTIONS. */
  | { t: "react"; e: Reaction }
  /** Companion mode: "I'm at `pos` seconds" in my own streaming app. */
  | { t: "at"; pos: number; version?: number }
  | WatchAction
  /** Live matches: my delay, and lining up screens. See match.ts. */
  | MatchAction
  /** This phone is stuck on an ad (`on`), or done with it. See hold.ts. */
  | { t: "hold"; on: true; version: number; pos?: number }
  | { t: "hold"; on: false; pos?: number; at?: number }
  | { t: "voice"; sessionId: string; track: string; muted: boolean }
  | { t: "voice"; leave: true }
  /** A voice signalling call over this socket. The reply carries the same `id`. */
  | { t: "sfu"; id: number; op: VoiceOp; body: Record<string, unknown> };

export interface ChatLine {
  id: string;
  from: Member;
  text: string;
  at: number;
}

/** Server → client */
export type ServerMessage =
  | (RoomOptions & {
      t: "welcome";
      v: number;
      watchTogether: boolean;
      /** Who made the room. They can end it, and nobody can remove them. */
      creator: string | null;
      /** The server understands "hold"; older servers omit this. */
      holds: true;
      /** The server answers "sfu" calls; older servers omit this. */
      sfu: true;
      /** The server understands "match"; older servers omit this. */
      matches: true;
      /** This person was here before: a "missed" message follows with all chat since then. */
      chatSince?: number;
      you: Member;
      host: string | null;
      state: PlaybackState;
      members: Member[];
      voice: VoicePeer[];
      now: number;
    })
  | { t: "pong"; c: number; s: number }
  | { t: "state"; state: PlaybackState; by: string }
  | { t: "members"; members: Member[]; host: string | null }
  | ({ t: "chat" } & ChatLine)
  /** Recent chat for someone returning, oldest first. Their phone may already have some of it. */
  | { t: "missed"; messages: ChatLine[] }
  | { t: "voice"; peers: VoicePeer[] }
  /** The answer to this connection's "sfu" call `id`, with an HTTP-style status. */
  | { t: "sfu"; id: number; status: number; body: Record<string, unknown> }
  /** A reaction from user `from`, sent to everyone (the sender too). Not kept in history. */
  | { t: "react"; from: string; e: Reaction; at: number }
  /** A member's self-reported position `pos`, as of server time `at`. */
  | { t: "at"; from: string; pos: number; at: number; version?: number }
  | WatchSnapshot
  /** How far behind each screen runs in a live match. */
  | MatchSnapshot
  /** Who the room is waiting for, while the state has this `version`. */
  | { t: "hold"; version: number; from: string[] }
  | { t: "err"; code: ErrorCode; msg: string };

export type ErrorCode = "bad_message" | "not_host" | "rate_limited" | "too_long" | "not_your_session" | "room_full" | "chat_disabled" | "voice_disabled" | TurnedAway;

/** Why the server closed a socket for good. Sent as an `err`, then as the close code. */
export type TurnedAway = "removed" | "party_ended" | "unavailable";
export const TURNED_AWAY_CLOSE_CODES: Record<TurnedAway, number> = { removed: 4003, party_ended: 4004, unavailable: 4005 };

export const MAX_CHAT_LENGTH = 500;
export const MIN_RATE = 0.25;
export const MAX_RATE = 2;
/** A host heartbeat only corrects the room if it disagrees by more than this. */
export const HEARTBEAT_TOLERANCE_S = 0.5;
/** Most network delay we credit to a host report; guards against bad clocks. */
export const MAX_LAG_MS = 5000;
/** How long a disconnected host keeps the role before a guest takes over. */
export const HOST_GRACE_MS = 20_000;
/** WebSocket close code a client sends when it leaves on purpose (no grace period). */
export const LEAVE_CLOSE_CODE = 4000;
/**
 * WebSocket close code the server uses to turn a member away from a full room (after an "err" room_full),
 * and for an account's oldest socket past MAX_SOCKETS_PER_USER. The app stops on it; it retries unknown codes.
 */
export const ROOM_FULL_CLOSE_CODE = 4002;
/** Most distinct people (user ids) in one party; one person on two devices counts once. */
export const MAX_MEMBERS = 8;
/** Most sockets one account may have in a room; the oldest makes way. */
export const MAX_SOCKETS_PER_USER = 5;

/** The reactions anyone can send. Anything else is a bad message. */
export const REACTIONS = ["❤️", "😂", "😮", "😢", "🔥", "👏", "🎉", "👍"] as const;
export type Reaction = (typeof REACTIONS)[number];
export const isReaction = (x: unknown): x is Reaction => (REACTIONS as readonly unknown[]).includes(x);
/** Per-connection reaction budget: bursts of 10, then 3 a second. Over it, reactions are dropped silently. */
export const REACT_BURST = 10;
export const REACT_PER_SEC = 3;

/**
 * May `userId` open a socket in a room where `presentUserIds` are already
 * connected? Someone already there (another device, a reconnect) always may.
 */
export function canJoin(presentUserIds: readonly string[], userId: string, max = MAX_MEMBERS): boolean {
  if (presentUserIds.includes(userId)) return true;
  return new Set(presentUserIds).size < max;
}

/** A countdown starts playback this long after the server accepts it (3-2-1 plus slack). */
export const COUNTDOWN_MS = 3500;
export const MAX_TITLE_LENGTH = 100;
/** Largest self-reported position we accept (48 hours). */
export const MAX_REPORT_POS = 48 * 3600;

export function initialState(now: number): PlaybackState {
  return { mediaId: null, playing: false, position: 0, refTime: now, rate: 1, version: 0, mediaTitle: null };
}

/**
 * Where playback should be at server time `now`. A `refTime` in the future is
 * a pending countdown: playback holds at `position` until then.
 */
export function expectedPosition(s: PlaybackState, now: number): number {
  if (!s.playing) return s.position;
  return Math.max(0, s.position + (Math.max(0, now - s.refTime) / 1000) * s.rate);
}

/** Milliseconds until a pending countdown starts playback; 0 when none is pending. */
export function countdownRemaining(s: PlaybackState, now: number): number {
  return s.playing ? Math.max(0, s.refTime - now) : 0;
}

const clampPos = (p: number) => (Number.isFinite(p) && p > 0 ? p : 0);

/**
 * A host reports `pos` as read at server time `at`; by `now` a playing
 * player has moved on. Without `at` (older clients) the report is taken as-is.
 */
export function catchUp(pos: number, at: number | undefined, now: number, playing: boolean, rate: number): number {
  if (at === undefined || !playing) return pos;
  const lagMs = Math.min(MAX_LAG_MS, Math.max(0, now - at));
  return pos + (lagMs / 1000) * rate;
}

/**
 * Apply a control op at server time `now`. Last writer wins: the server's
 * arrival order is the order of truth, and every accepted op bumps `version`.
 */
export function applyControl(s: PlaybackState, ctl: ControlOp, now: number): PlaybackState {
  const here = expectedPosition(s, now);
  // Seeking or changing rate during a countdown keeps the countdown.
  const keepRef = countdownRemaining(s, now) > 0 ? s.refTime : now;
  const next = (patch: Partial<PlaybackState>): PlaybackState => ({
    ...s,
    position: here,
    refTime: now,
    ...patch,
    version: s.version + 1,
  });
  switch (ctl.op) {
    case "play":
      return next({
        playing: true,
        position: ctl.pos === undefined ? here : clampPos(catchUp(ctl.pos, ctl.at, now, true, s.rate)),
      });
    case "pause":
      return next({ playing: false, position: ctl.pos === undefined ? here : clampPos(ctl.pos) });
    case "seek":
      if (keepRef !== now) return next({ position: clampPos(ctl.pos), refTime: keepRef });
      return next({ position: clampPos(catchUp(ctl.pos, ctl.at, now, s.playing, s.rate)) });
    case "load":
      return next({
        mediaId: ctl.mediaId,
        mediaTitle: ctl.title ?? null,
        playing: false,
        position: clampPos(ctl.pos ?? 0),
        rate: 1,
      });
    case "rate":
      return next({ rate: Math.min(MAX_RATE, Math.max(MIN_RATE, ctl.rate)), refTime: keepRef });
    case "countdown":
      return next({ playing: true, position: ctl.pos === undefined ? here : clampPos(ctl.pos), refTime: now + (ctl.delayMs ?? COUNTDOWN_MS) });
  }
}

/**
 * The host's player reports where it really is every few seconds. Buffering
 * or an ad can leave the host behind the room's clock; if so, re-anchor the
 * room to the host so everyone follows the host rather than a phantom.
 * Returns null when no correction is needed.
 */
export function applyHeartbeat(
  s: PlaybackState,
  hb: { pos: number; playing: boolean; at?: number },
  now: number,
): PlaybackState | null {
  if (s.mediaId === null) return null;
  // Read before the last change (an ad hold that just ended, say): it describes the old state.
  if (hb.at !== undefined && hb.at < s.refTime) return null;
  // The host's player is still waiting for the countdown; it must not cancel it.
  if (countdownRemaining(s, now) > 0) return null;
  const reported = catchUp(hb.pos, hb.at, now, hb.playing, s.rate);
  const drift = Math.abs(expectedPosition(s, now) - reported);
  if (hb.playing === s.playing && drift <= HEARTBEAT_TOLERANCE_S) return null;
  return { ...s, playing: hb.playing, position: clampPos(reported), refTime: now, version: s.version + 1 };
}

const isNum = (x: unknown): x is number => typeof x === "number" && Number.isFinite(x);
const isStr = (x: unknown): x is string => typeof x === "string";
/** Copy an optional numeric `at`; undefined means absent, null means malformed. */
const optAt = (m: any): { at?: number } | null =>
  m.at === undefined ? {} : isNum(m.at) ? { at: m.at } : null;
/** YouTube ids are 11 chars of [A-Za-z0-9_-]; companion ids are prefixed, e.g. "nf:80100172". */
const MEDIA_ID = /^[A-Za-z0-9_:\-]{1,64}$/;
/**
 * Everyone opens their own copy of a video file, and the room only shares the
 * timing: `file:<length in ms>-<token>`. The length lets a phone notice a
 * different cut; nothing else in the id describes the file.
 */
const FILE_ID = /^file:[1-9]\d{0,8}-[a-z0-9]{1,16}$/;
export const isFileId = (mediaId: string): boolean => FILE_ID.test(mediaId);
const TRACK_NAME = /^[A-Za-z0-9_\-]{1,64}$/;
const isMediaId = (x: unknown): x is string =>
  isStr(x) && MEDIA_ID.test(x) && (!x.includes(":") || isFileId(x) || isValidCompanionId(x));

const isVersion = (x: unknown): x is number => isNum(x) && Number.isSafeInteger(x) && x >= 0;
const isReportPos = (x: unknown): x is number => isNum(x) && x >= 0 && x <= MAX_REPORT_POS;

function parseWatch(m: Record<string, unknown>): WatchAction | null {
  const { version, op, pos, id, status, delayMs, host } = m;
  if (!isVersion(version)) return null;
  switch (op) {
    case "ready":
      return status === "ready" || status === "wait" || status === "clear" ? { t: "watch", version, op, status } : null;
    case "ask":
      return isStr(host) && host.length > 0 && host.length <= 128 ? { t: "watch", version, op, host } : null;
    case "withdraw":
    case "accept":
    case "decline":
      return isStr(id) && /^[a-zA-Z0-9_-]{1,64}$/.test(id) ? { t: "watch", version, op, id } : null;
    case "countdown":
      return isReportPos(pos) && (delayMs === COUNTDOWN_MS || delayMs === LONG_COUNTDOWN_MS)
        ? { t: "watch", version, op, pos, delayMs } : null;
    case "pause":
      if (pos === undefined) return { t: "watch", version, op };
      return isReportPos(pos) ? { t: "watch", version, op, pos } : null;
    default:
      return null;
  }
}

/** Validate untrusted input. Returns null for anything malformed. */
export function parseClientMessage(raw: unknown): ClientMessage | null {
  let m: any;
  try {
    m = typeof raw === "string" ? JSON.parse(raw) : null;
  } catch {
    return null;
  }
  if (!m || typeof m !== "object") return null;
  switch (m.t) {
    case "ping":
      return isNum(m.c) ? { t: "ping", c: m.c } : null;
    case "hb": {
      const at = optAt(m);
      return isNum(m.pos) && typeof m.playing === "boolean" && at
        ? { t: "hb", pos: m.pos, playing: m.playing, ...at }
        : null;
    }
    case "chat":
      return isStr(m.text) ? { t: "chat", text: m.text } : null;
    case "host":
      return isStr(m.to) ? { t: "host", to: m.to } : null;
    case "react":
      return isReaction(m.e) ? { t: "react", e: m.e } : null;
    case "at":
      if (!isReportPos(m.pos) || (m.version !== undefined && !isVersion(m.version))) return null;
      return { t: "at", pos: m.pos, ...(m.version !== undefined ? { version: m.version } : {}) };
    case "watch":
      return parseWatch(m);
    case "match":
      return parseMatch(m);
    case "hold": {
      if (m.pos !== undefined && !isReportPos(m.pos)) return null;
      const pos = m.pos !== undefined ? { pos: m.pos as number } : {};
      if (m.on === true) return isVersion(m.version) ? { t: "hold", on: true, version: m.version, ...pos } : null;
      const at = optAt(m);
      return m.on === false && at ? { t: "hold", on: false, ...pos, ...at } : null;
    }
    case "voice":
      if (m.leave === true) return { t: "voice", leave: true };
      if (!isStr(m.sessionId) || !isStr(m.track) || typeof m.muted !== "boolean") return null;
      if (m.sessionId.length > 128 || !TRACK_NAME.test(m.track)) return null;
      return { t: "voice", sessionId: m.sessionId, track: m.track, muted: m.muted };
    case "sfu":
      if ((raw as string).length > MAX_VOICE_BODY || !isVersion(m.id) || !VOICE_OPS.includes(m.op)) return null;
      if (!m.body || typeof m.body !== "object" || Array.isArray(m.body)) return null;
      return { t: "sfu", id: m.id, op: m.op, body: m.body };
    case "ctl":
      switch (m.op) {
        case "play":
        case "pause": {
          const at = optAt(m);
          if ((m.pos !== undefined && !isNum(m.pos)) || !at) return null;
          return { t: "ctl", op: m.op, ...(m.pos !== undefined ? { pos: m.pos } : {}), ...at };
        }
        case "seek": {
          const at = optAt(m);
          return isNum(m.pos) && at ? { t: "ctl", op: "seek", pos: m.pos, ...at } : null;
        }
        case "load": {
          if (!isMediaId(m.mediaId)) return null;
          if (m.pos !== undefined && !isNum(m.pos)) return null;
          if (m.title !== undefined && !isStr(m.title)) return null;
          const title = isStr(m.title) ? m.title.trim() : "";
          if (title.length > MAX_TITLE_LENGTH) return null;
          return {
            t: "ctl",
            op: "load",
            mediaId: m.mediaId,
            ...(m.pos !== undefined ? { pos: m.pos } : {}),
            ...(title ? { title } : {}),
          };
        }
        case "countdown":
          if (m.pos !== undefined && !isNum(m.pos)) return null;
          // Never silently downgrade an attempted extended start to the legacy delay.
          if (m.delayMs !== undefined && m.delayMs !== COUNTDOWN_MS) return null;
          if (m.version !== undefined && !isVersion(m.version)) return null;
          return {
            t: "ctl", op: "countdown",
            ...(m.pos !== undefined ? { pos: m.pos } : {}),
            ...(m.version !== undefined ? { version: m.version } : {}),
          };
        case "rate":
          return isNum(m.rate) ? { t: "ctl", op: "rate", rate: m.rate } : null;
      }
      return null;
  }
  return null;
}

/** Simple token bucket for per-connection chat limits. */
export interface Bucket {
  tokens: number;
  at: number;
}
export function takeToken(b: Bucket, now: number, capacity = 5, refillPerSec = 1): [boolean, Bucket] {
  const tokens = Math.min(capacity, b.tokens + ((now - b.at) / 1000) * refillPerSec);
  if (tokens < 1) return [false, { tokens, at: now }];
  return [true, { tokens: tokens - 1, at: now }];
}

/**
 * Host succession with a grace period. A host who drops off (a phone app
 * going to the background, a network switch) keeps the role for `graceMs`;
 * only after that does the role move on via `pickHost`.
 * `awaySince` is when the current host was first seen absent (null if present).
 */
export function nextHost(
  current: string | null,
  awaySince: number | null,
  presentInJoinOrder: string[],
  preferred: string | null | undefined,
  now: number,
  graceMs = HOST_GRACE_MS,
): { host: string | null; awaySince: number | null } {
  if (current && presentInJoinOrder.includes(current)) return { host: current, awaySince: null };
  if (current && graceMs > 0) {
    const since = awaySince ?? now;
    if (now - since < graceMs) return { host: current, awaySince: since };
  }
  return { host: pickHost(current, presentInJoinOrder, preferred), awaySince: null };
}

/** Host succession: keep the host while present, else the preferred user (the creator) if present, else the earliest joiner. */
export function pickHost(current: string | null, presentInJoinOrder: string[], preferred?: string | null): string | null {
  if (current && presentInJoinOrder.includes(current)) return current;
  if (preferred && presentInJoinOrder.includes(preferred)) return preferred;
  return presentInJoinOrder[0] ?? null;
}
