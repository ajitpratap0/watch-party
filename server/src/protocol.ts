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

export const PROTOCOL_VERSION = 1;

export interface PlaybackState {
  /** YouTube video id (or companion-mode title id); null before anything is loaded. */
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
  | { op: "load"; mediaId: string; pos?: number }
  | { op: "rate"; rate: number };

/** Client → server */
export type ClientMessage =
  | { t: "ping"; c: number }
  | ({ t: "ctl" } & ControlOp)
  | { t: "hb"; pos: number; playing: boolean; at?: number }
  | { t: "chat"; text: string }
  | { t: "host"; to: string }
  /** A quick emoji reaction; `e` must be one of REACTIONS. */
  | { t: "react"; e: Reaction }
  | { t: "voice"; sessionId: string; track: string; muted: boolean }
  | { t: "voice"; leave: true };

/** Server → client */
export type ServerMessage =
  | {
      t: "welcome";
      v: number;
      you: Member;
      host: string | null;
      state: PlaybackState;
      members: Member[];
      voice: VoicePeer[];
      now: number;
    }
  | { t: "pong"; c: number; s: number }
  | { t: "state"; state: PlaybackState; by: string }
  | { t: "members"; members: Member[]; host: string | null }
  | { t: "chat"; id: string; from: Member; text: string; at: number }
  | { t: "voice"; peers: VoicePeer[] }
  /** A reaction from user `from`, sent to everyone (the sender too). Not kept in history. */
  | { t: "react"; from: string; e: Reaction; at: number }
  | { t: "err"; code: ErrorCode; msg: string };

export type ErrorCode = "bad_message" | "not_host" | "rate_limited" | "too_long" | "not_your_session" | "room_full";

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
/** WebSocket close code the server uses to turn a member away from a full room (after an "err" room_full). */
export const ROOM_FULL_CLOSE_CODE = 4002;
/** Most distinct people (user ids) in one party; one person on two devices counts once. */
export const MAX_MEMBERS = 8;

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

export function initialState(now: number): PlaybackState {
  return { mediaId: null, playing: false, position: 0, refTime: now, rate: 1, version: 0 };
}

/** Where playback should be at server time `now`. */
export function expectedPosition(s: PlaybackState, now: number): number {
  if (!s.playing) return s.position;
  return Math.max(0, s.position + ((now - s.refTime) / 1000) * s.rate);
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
      return next({ position: clampPos(catchUp(ctl.pos, ctl.at, now, s.playing, s.rate)) });
    case "load":
      return next({ mediaId: ctl.mediaId, playing: false, position: clampPos(ctl.pos ?? 0), rate: 1 });
    case "rate":
      return next({ rate: Math.min(MAX_RATE, Math.max(MIN_RATE, ctl.rate)) });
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
const TRACK_NAME = /^[A-Za-z0-9_\-]{1,64}$/;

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
    case "voice":
      if (m.leave === true) return { t: "voice", leave: true };
      if (!isStr(m.sessionId) || !isStr(m.track) || typeof m.muted !== "boolean") return null;
      if (m.sessionId.length > 128 || !TRACK_NAME.test(m.track)) return null;
      return { t: "voice", sessionId: m.sessionId, track: m.track, muted: m.muted };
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
        case "load":
          if (!isStr(m.mediaId) || !MEDIA_ID.test(m.mediaId)) return null;
          if (m.pos !== undefined && !isNum(m.pos)) return null;
          return { t: "ctl", op: "load", mediaId: m.mediaId, ...(m.pos !== undefined ? { pos: m.pos } : {}) };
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
