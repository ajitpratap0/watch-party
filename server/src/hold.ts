import { catchUp, countdownRemaining, expectedPosition, type PlaybackState } from "./protocol";

/**
 * Ad holds. YouTube shows each viewer their own ads, so one phone can stop
 * while the rest play on. That phone asks for a hold: the room pauses, and
 * plays again when the last waiting phone is ready.
 *
 * A hold belongs to the exact paused state it created. Any other change to
 * playback (the host presses play, pauses or picks another video) ends it.
 */
export interface Hold {
  /** `version` of the paused state this hold created. */
  version: number;
  /** Waiting phones by connection id. */
  waiting: Record<string, { user: string; until: number }>;
}

/** Longest the room waits for one phone, even if it never reports back. */
export const HOLD_MAX_MS = 90_000;
/** The phone notices an ad a few seconds late; the room steps back this far at most. */
export const HOLD_REWIND_S = 10;
/** A finished phone may already be this far past the held position. */
export const HOLD_LEAD_S = 5;
/** Per-connection budget, so a weak connection can't keep stopping the room. */
export const HOLD_BURST = 3;
export const HOLD_PER_SEC = 1 / 120;

/** The hold, if it still describes the room. */
export function activeHold(hold: Hold | null, s: PlaybackState): Hold | null {
  return hold && hold.version === s.version && !s.playing ? hold : null;
}

/** Only a YouTube video that is playing right now can start a hold. */
export function canStartHold(s: PlaybackState, now: number): boolean {
  return s.mediaId !== null && !s.mediaId.includes(":") && s.playing && countdownRemaining(s, now) === 0;
}

/** Pause for a waiting phone, stepping back to `pos` so nobody gets ahead of it. */
export function pauseForHold(s: PlaybackState, pos: number | undefined, now: number): PlaybackState {
  const here = expectedPosition(s, now);
  const back = pos === undefined ? 0 : here - pos;
  return {
    ...s,
    playing: false,
    position: back > 0 && back <= HOLD_REWIND_S ? Math.max(0, pos!) : here,
    refTime: now,
    version: s.version + 1,
  };
}

/** Play again. `done` is where the last phone already is; the host's own position always counts. */
export function resumeFromHold(s: PlaybackState, now: number, done: { pos?: number; at?: number } = {}, byHost = false): PlaybackState {
  const there = done.pos === undefined ? s.position : catchUp(done.pos, done.at, now, true, s.rate);
  const near = byHost || Math.abs(there - s.position) <= HOLD_LEAD_S;
  return { ...s, playing: true, position: near ? Math.max(0, there) : s.position, refTime: now, version: s.version + 1 };
}

/** Drop phones that `gone` picks. */
export function withoutWaiting(hold: Hold, gone: (conn: string, until: number) => boolean): Hold {
  return { ...hold, waiting: Object.fromEntries(Object.entries(hold.waiting).filter(([conn, w]) => !gone(conn, w.until))) };
}

/** User ids still waiting, without repeats. */
export const holdUsers = (hold: Hold): string[] => [...new Set(Object.values(hold.waiting).map((w) => w.user))];

export const holdDeadline = (hold: Hold): number => Math.min(...Object.values(hold.waiting).map((w) => w.until));
