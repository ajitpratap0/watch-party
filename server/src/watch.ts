import {
  applyControl, countdownRemaining, takeToken,
  type Bucket, type PlaybackState, type WatchAction, type WatchSnapshot, type WatchStatus,
} from "./protocol";

/** Mirrored in the hibernating attachments of this account's live sockets only. */
export interface WatchMember {
  readiness?: Bucket;
  asks?: Bucket;
  signal?: { version: number; expiresAt: number } & (
    | { status: WatchStatus }
    | { id: string; host: string }
  );
}

type Accounts = ReadonlyMap<string, WatchMember>;
type Result =
  | { error: "not_host" | "bad_message" | "rate_limited" }
  | { playback: PlaybackState }
  | { from: string; member: WatchMember }
  | null;

const invalid = { error: "bad_message" } as const;
const limited = { error: "rate_limited" } as const;

export function liveSignal(member: WatchMember, state: PlaybackState, host: string | null, now: number) {
  const s = member.signal;
  if (!s || s.version !== state.version || s.expiresAt <= now) return;
  if ("id" in s && s.host !== host) return;
  return s;
}

/** Only the host and a request's author see its id, identity and expiry. */
export function watchSnapshot(accounts: Accounts, version: number, host: string | null, viewer: string): WatchSnapshot {
  const snapshot: WatchSnapshot = { t: "watch", version, host, ready: [], requests: [] };
  for (const [from, { signal }] of accounts) {
    if (!signal) continue;
    const { expiresAt } = signal;
    if ("status" in signal) snapshot.ready.push({ from, status: signal.status, expiresAt });
    else if (viewer === host || viewer === from) snapshot.requests.push({ from, id: signal.id, expiresAt });
  }
  return snapshot;
}

/** No awaits between authorization and applying the result in the room. */
export function applyWatch(
  action: WatchAction, state: PlaybackState, user: string, host: string | null, accounts: Accounts, now: number,
): Result {
  const me = accounts.get(user);
  if (!me || !state.mediaId?.startsWith("nf:") || action.version !== state.version) return invalid;
  const { version } = action;
  const current = liveSignal(me, state, host, now);
  switch (action.op) {
    case "ready": {
      if (state.playing) return invalid;
      if (action.status === "clear") return current ? { from: user, member: { ...me, signal: undefined } } : null;
      if (current && "status" in current && current.status === action.status) return null;
      const [ok, readiness] = takeToken(me.readiness ?? { tokens: 5, at: now }, now);
      if (!ok) return limited;
      const signal = { version, status: action.status, expiresAt: now + 120_000 };
      return { from: user, member: { ...me, signal, readiness } };
    }
    case "ask":
    case "withdraw": {
      if (!state.playing || countdownRemaining(state, now) || !host || user === host || !accounts.has(host)) return invalid;
      if (action.op === "withdraw") {
        if (!current || !("id" in current) || action.id !== current.id) return invalid;
        return { from: user, member: { ...me, signal: undefined } };
      }
      if (action.host !== host) return invalid;
      if (current) return null;
      // Two immediate asks, then one per 15 seconds. Withdrawal is always free.
      const [ok, asks] = takeToken(me.asks ?? { tokens: 2, at: now }, now, 2, 1 / 15);
      if (!ok) return limited;
      const signal = { version, id: crypto.randomUUID(), host, expiresAt: now + 30_000 };
      return { from: user, member: { ...me, signal, asks } };
    }
    case "accept":
    case "decline":
      if (user !== host) return { error: "not_host" };
      for (const [from, member] of accounts) {
        const s = liveSignal(member, state, host, now);
        if (!s || !("id" in s) || s.id !== action.id) continue;
        if (action.op === "decline") return { from, member: { ...member, signal: undefined } };
        return { playback: applyControl(state, { op: "pause" }, now) };
      }
      return invalid;
    case "pause":
    case "countdown":
      if (user !== host) return { error: "not_host" };
      if (action.op === "countdown" && countdownRemaining(state, now)) return invalid;
      return { playback: applyControl(state, action, now) };
  }
}
