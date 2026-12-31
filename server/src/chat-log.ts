import type { ChatLine } from "./protocol";

/**
 * Recent chat, so someone whose phone dropped out can catch up. The room
 * hibernates, so this lives in storage. The privacy page promises that
 * messages are gone after ten minutes: change both together.
 */
export const CHAT_KEEP_MS = 10 * 60_000;
/** Each sweep also takes what would expire within the next minute, so a busy chat needs one a minute. */
const SWEEP_MS = 60_000;
/** Newest messages replayed, as many as a phone keeps. */
export const MAX_REPLAY = 200;
/** Most keys that one storage delete accepts. */
const DELETE_BATCH = 128;

const PREFIX = "chat:";
const AWAY = "away";
/** Keys sort by time. */
const after = (at: number) => `${PREFIX}${String(at).padStart(15, "0")}:`;

export interface Missed {
  /** Everything said from this moment on is in `messages`. */
  since: number;
  messages: ChatLine[];
}

export class ChatLog {
  /** When the oldest kept message was sent; null when none is kept. */
  private oldest: number | null = null;
  /** When people first joined, and when they dropped out if they are away. */
  private away: Record<string, { from: number; left?: number }> = {};

  constructor(private storage: DurableObjectStorage) {}

  async load(present: readonly string[], now: number) {
    this.away = (await this.storage.get<typeof this.away>(AWAY)) ?? {};
    await this.findOldest();
    // A restart closes every socket without telling the room.
    const lost = Object.entries(this.away).filter(([user, { left }]) => left === undefined && !present.includes(user));
    if (lost.length) await this.setAway({ ...this.away, ...Object.fromEntries(lost.map(([user, { from }]) => [user, { from, left: now }])) }, now);
  }

  private async findOldest() {
    const [first] = (await this.storage.list<ChatLine>({ prefix: PREFIX, limit: 1 })).values();
    this.oldest = first?.at ?? null;
  }

  /** When the next sweep is due; Infinity when nothing is kept. */
  get deadline(): number {
    return this.oldest === null ? Infinity : this.oldest + CHAT_KEEP_MS;
  }

  async add(line: ChatLine) {
    this.oldest ??= line.at;
    await this.storage.put(after(line.at) + line.id, line);
  }

  async sweep(now: number) {
    if (now < this.deadline) return;
    await this.drop([...(await this.storage.list({ prefix: PREFIX, end: after(now - CHAT_KEEP_MS + SWEEP_MS) })).keys()]);
    await this.setAway(this.away, now);
  }

  /** Someone is here. Kept from the start, in case the room restarts. */
  async joined(user: string, from: number, now: number) {
    const entry = Object.hasOwn(this.away, user) ? this.away[user] : undefined;
    if (entry?.from === from && entry.left === undefined) return;
    await this.setAway({ ...this.away, [user]: { from } }, now);
  }

  /** Someone's socket dropped. They may read what is said until they return. */
  async dropped(user: string, from: number, now: number) {
    await this.setAway({ ...this.away, [user]: { from, left: now } }, now);
  }

  /** When someone returning first joined; undefined for a new or departed person. */
  joinedBefore(user: string, now: number): number | undefined {
    const entry = Object.hasOwn(this.away, user) ? this.away[user] : undefined;
    return entry && (entry.left === undefined || now - entry.left < CHAT_KEEP_MS) ? entry.from : undefined;
  }

  /** Someone left on purpose. */
  async left(user: string, now: number) {
    if (!Object.hasOwn(this.away, user)) return;
    const { [user]: _, ...rest } = this.away;
    await this.setAway(rest, now);
  }

  private async setAway(away: typeof this.away, now: number) {
    const kept = Object.entries(away).filter(([, { left }]) => left === undefined || now - left < CHAT_KEEP_MS);
    if (!kept.length && !Object.keys(this.away).length) return;
    this.away = Object.fromEntries(kept);
    if (kept.length) await this.storage.put(AWAY, this.away);
    else await this.storage.delete(AWAY);
  }

  /** What someone who first joined at `from` may see again. */
  async missed(from: number, now: number): Promise<Missed> {
    const since = Math.max(from, now - CHAT_KEEP_MS + SWEEP_MS);
    const found = await this.storage.list<ChatLine>({ prefix: PREFIX, start: after(since), reverse: true, limit: MAX_REPLAY });
    const messages = [...found.values()].reverse();
    return { since: messages.length < MAX_REPLAY ? since : messages[0].at, messages };
  }

  /** Forget someone who was removed or whose account is gone. */
  async forget(user: string, now: number) {
    await this.left(user, now);
    const lines = await this.storage.list<ChatLine>({ prefix: PREFIX });
    await this.drop([...lines].filter(([, line]) => line.from.id === user).map(([key]) => key));
  }

  private async drop(keys: string[]) {
    for (let i = 0; i < keys.length; i += DELETE_BATCH) await this.storage.delete(keys.slice(i, i + DELETE_BATCH));
    await this.findOldest();
  }

  /** The room has ended and its storage is already wiped. */
  clear() {
    this.oldest = null;
    this.away = {};
  }
}
