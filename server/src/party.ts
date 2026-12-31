import { Server, type Connection, type ConnectionContext, type WSMessage } from "partyserver";
import {
  PROTOCOL_VERSION,
  MAX_CHAT_LENGTH,
  MAX_MEMBERS,
  MAX_SOCKETS_PER_USER,
  HOST_GRACE_MS,
  LEAVE_CLOSE_CODE,
  REACT_BURST,
  REACT_PER_SEC,
  ROOM_FULL_CLOSE_CODE,
  TURNED_AWAY_CLOSE_CODES,
  canJoin,
  applyControl,
  applyHeartbeat,
  initialState,
  nextHost,
  parseClientMessage,
  takeToken,
  type Bucket,
  type Member,
  type PlaybackState,
  type ServerMessage,
  type TurnedAway,
  type VoiceOp,
  type VoicePeer,
} from "./protocol";
import { ChatLog } from "./chat-log";
import type { Env } from "./env";
import {
  HOLD_BURST, HOLD_MAX_MS, HOLD_PER_SEC, activeHold, canStartHold, holdDeadline, holdUsers,
  pauseForHold, resumeFromHold, withoutWaiting, type Hold,
} from "./hold";
import { applyMatch, emptyMatch, isLiveMatch, matchSnapshot, withoutAbsent, withoutPerson, type MatchRoom } from "./match";
import { applyWatch, liveSignal, watchSnapshot, type WatchMember } from "./watch";
import { Sfu, SfuError, parseSessionDescription, parseTracks } from "./sfu";
import { presenceJoin, presenceLeave, presenceSafely } from "./presence";
import { report } from "./report";
import { roomOptions, type RoomOptions } from "./room-options";
import { reserveVoiceSession, voiceRetryAfterSeconds } from "./voice-session-limit";

/** Header the Worker sets after verifying the session; never trusted from clients. */
export const USER_HEADER = "x-wp-user";

interface ConnState {
  user: Member;
  /** The app's id for one stay in a room, the same across its reconnects. Older apps send none. */
  client?: string;
  joinedAt: number;
  /** Since when this person has been here, across dropped connections. */
  since?: number;
  chat: Bucket;
  /** All messages from this connection; caps pings, control and heartbeats. */
  msgs: Bucket;
  /** When we last told this connection to slow down (one notice a second). */
  warnedAt?: number;
  /** Reactions from this connection; dropped silently when empty. */
  react?: Bucket;
  /** Companion-mode "I'm at" reports (see AT_BURST). */
  reports?: Bucket;
  /** Ad holds this connection may still start (see HOLD_BURST). */
  holds?: Bucket;
  watch?: WatchMember;
  voice?: { sessionId: string; track: string; muted: boolean };
}

/** Per-connection message budget: bursts of 40, then 10 a second. */
/** How long guests in a YouTube room wait for its creator to take the remote. */
const CREATOR_WAIT_MS = 5 * 60_000;
const MSG_BURST = 40;
const MSG_PER_SEC = 10;
/** "I'm at" reports: bursts of 3, then one every 2 seconds. */
const AT_BURST = 3;
const AT_PER_SEC = 0.5;

export interface VoiceResult {
  status: number;
  body: Record<string, unknown>;
}
/** RPC-friendly form: the body travels as a JSON string. */
export interface VoiceReply {
  status: number;
  json: string;
}

/** SFU sessions are remembered per party so members can only pull each other's tracks. */
const SFU_KEY = (sessionId: string) => `sfu:${sessionId}`;

/** Removed people remembered per room; past this the oldest may return. */
const MAX_REMOVED = 200;
/** Voice sessions stopped at once; each costs two calls to the SFU. */
const MAX_STOPPED_SESSIONS = 20;
const CLIENT_ID = /^[A-Za-z0-9_-]{16,64}$/;

interface RoomMeta extends Partial<RoomOptions> {
  hostUserId: string;
  title: string;
  /** New rooms reserve initial control and one seat until their creator arrives. */
  creatorPending?: boolean;
  /** When guests waiting in a YouTube room get the remote without its creator. */
  creatorBy?: number;
}

/**
 * One Durable Object per party. Holds the authoritative playback state,
 * relays chat, tracks presence and host. Hibernates between messages, so
 * all state that must survive lives in storage or in connection state.
 */
export class PartyRoom extends Server<Env> {
  static options = { hibernate: true };

  private state!: PlaybackState;
  private host: string | null = null;
  /** When the host was first seen absent; null while the host is present. */
  private hostAwaySince: number | null = null;
  private meta: RoomMeta | null = null;
  /** People the host removed. They stay out until the room ends. */
  private removed: string[] = [];
  /** Set for good once the creator ends the room; nothing else is kept. */
  private ended = false;

  /** Phones the paused room is waiting for; stale once the state moves on. */
  private hold: Hold | null = null;

  /** How far behind each screen runs, for live matches. */
  private match: MatchRoom = emptyMatch();

  private readonly chatLog = new ChatLog(this.ctx.storage);

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    if (env.SENTRY_DSN) this.reportErrors();
  }

  /** Report what fails in a room event. RPC failures reach the Worker, which reports them. */
  private reportErrors() {
    for (const event of ["onStart", "onConnect", "onMessage", "onClose", "onAlarm"] as const) {
      const handle = this[event].bind(this) as (...args: unknown[]) => unknown;
      const failed = (e: unknown): never => {
        report(this.env, this.ctx, `room ${event}`, e);
        throw e;
      };
      Object.assign(this, {
        [event]: (...args: unknown[]) => {
          try {
            const result = handle(...args);
            return result instanceof Promise ? result.catch(failed) : result;
          } catch (e) {
            return failed(e);
          }
        },
      });
    }
  }

  async onStart() {
    const [state, host, hostAwaySince, meta, hold, removed, ended, match] = await Promise.all([
      this.ctx.storage.get<PlaybackState>("state"),
      this.ctx.storage.get<string>("host"),
      this.ctx.storage.get<number>("hostAwaySince"),
      this.ctx.storage.get<RoomMeta>("meta"),
      this.ctx.storage.get<Hold>("hold"),
      this.ctx.storage.get<string[]>("removed"),
      this.ctx.storage.get<boolean>("ended"),
      this.ctx.storage.get<MatchRoom>("match"),
      this.chatLog.load(this.presentUserIds(), Date.now()),
    ]);
    // States stored before `mediaTitle` existed lack it.
    this.state = state ? { ...state, mediaTitle: state.mediaTitle ?? null } : initialState(Date.now());
    this.host = host ?? null;
    this.hostAwaySince = hostAwaySince ?? null;
    this.meta = meta ?? null;
    this.hold = hold ?? null;
    this.removed = removed ?? [];
    this.ended = ended ?? false;
    this.match = match ?? emptyMatch();
  }

  /** The single alarm covers host succession, live signal expiry, ad holds, line-ups and old chat. */
  async onAlarm() {
    const now = Date.now();
    await this.chatLog.sweep(now);
    await this.endHold((_, until) => until <= now);
    if ((this.match.line?.recheck ?? Infinity) <= now) {
      const { recheck: _, ...line } = this.match.line!;
      this.match = { ...this.match, line };
      await this.ctx.storage.put("match", this.match);
      await this.finishLineUp();
    }
    const hostChanged = this.refreshHost();
    if (hostChanged) this.broadcastMembers();
    this.syncWatch({ hostChanged });
  }

  /** Called by the Worker (RPC) right after the party row is created in D1. */
  async init(meta: RoomMeta) {
    // A retried create must never re-reserve the creator's seat or reset control.
    if (this.meta || this.ended) return;
    this.meta = { ...meta, creatorPending: Boolean(meta.appId) };
    await this.ctx.storage.put("meta", this.meta);
  }

  /** Pre-join callers only need the effective service and participation modes. */
  async preview(): Promise<RoomOptions> {
    return this.options;
  }

  /** Internal room state for the Worker's push membership check. */
  async snapshot() {
    return { ...this.options, state: this.state, host: this.host, members: this.members(), now: Date.now() };
  }

  async onConnect(conn: Connection, ctx: ConnectionContext) {
    const raw = ctx.request.headers.get(USER_HEADER);
    if (!raw) {
      conn.close(4001, "unauthenticated");
      return;
    }
    const user = JSON.parse(raw) as Member;
    if (this.ended) return this.refuse(conn, "party_ended");
    if (this.removed.includes(user.id)) return this.refuse(conn, "removed");
    const maxMembers = this.meta?.creatorPending && user.id !== this.meta.hostUserId ? MAX_MEMBERS - 1 : MAX_MEMBERS;
    if (!canJoin(this.presentUserIds(conn.id), user.id, maxMembers)) {
      // No state is set, so this socket never counts as a member.
      this.send(conn, { t: "err", code: "room_full", msg: "This party is full" });
      conn.close(ROOM_FULL_CLOSE_CODE, "room full");
      return;
    }
    const now = Date.now();
    const accounts = this.watchAccounts(conn.id);
    // Someone new sees only what is said from now on.
    const since = this.hereSince(user.id, conn.id) ?? this.chatLog.joinedBefore(user.id, now);
    const client = new URL(ctx.request.url).searchParams.get("client") ?? "";
    conn.setState({ user, ...(CLIENT_ID.test(client) && { client }), joinedAt: now, since: since ?? now, chat: { tokens: 5, at: now }, msgs: { tokens: MSG_BURST, at: now }, watch: accounts.get(user.id) });
    if (!accounts.has(user.id)) {
      this.ctx.waitUntil(presenceSafely(presenceJoin(this.env.DB, user.id, this.name, now)));
    }
    const retired = this.retireSockets(conn as Connection<ConnState>);
    if (this.meta?.creatorPending && user.id === this.meta.hostUserId) {
      this.meta = { ...this.meta, creatorPending: false, creatorBy: undefined };
      await this.ctx.storage.put("meta", this.meta);
    }

    const missed = since !== undefined && this.options.chatOn ? await this.chatLog.missed(since, now) : undefined;
    if (this.options.chatOn) await this.chatLog.joined(user.id, since ?? now, now);

    const hostChanged = this.refreshHost();
    this.send(conn, {
      t: "welcome",
      watchTogether: this.watchTogether,
      holds: true,
      sfu: true,
      matches: true,
      ...(missed && { chatSince: missed.since }),
      ...this.options,
      creator: this.meta?.hostUserId ?? null,
      v: PROTOCOL_VERSION,
      you: user,
      host: this.host,
      state: this.state,
      members: this.members(),
      voice: this.voicePeers(),
      now,
    });
    const hold = activeHold(this.hold, this.state);
    if (hold) this.send(conn, { t: "hold", version: hold.version, from: holdUsers(hold) });
    if (isLiveMatch(this.state.mediaId)) this.send(conn, matchSnapshot(this.match, now));
    // After the delays, so a live match can hold these back too.
    if (missed?.messages.length) this.send(conn, { t: "missed", messages: missed.messages });
    this.broadcastMembers(conn.id);
    this.syncWatch({ joined: conn.id, hostChanged });
    if (retired.voice) this.broadcastVoice();
    if (retired.ids.size) this.ctx.waitUntil(this.endHold((id) => retired.ids.has(id)));
  }

  /**
   * Close sockets that a new one replaces: those the same app left behind on a
   * lost network, which can look open for minutes, and the account's oldest
   * past the limit. The person never left, so this is no departure.
   */
  private retireSockets(conn: Connection<ConnState>) {
    const { user, client } = conn.state!;
    const others = ([...this.getConnections<ConnState>()] as Connection<ConnState>[])
      .filter((c) => c.id !== conn.id && c.state?.user.id === user.id)
      .sort((a, b) => b.state!.joinedAt - a.state!.joinedAt);
    const same = others.filter((c) => client !== undefined && c.state!.client === client);
    const excess = others.filter((c) => !same.includes(c)).slice(MAX_SOCKETS_PER_USER - 1);
    const kept = new Set(others.filter((c) => !same.includes(c) && !excess.includes(c)).map((c) => c.state!.voice?.sessionId));
    const voice = [...same, ...excess].some((c) => c.state!.voice);
    // That app shows a full room, which doesn't end its call.
    const calls = excess.flatMap((c) => c.state!.voice?.sessionId ?? []).filter((id) => !kept.has(id));
    for (const c of same) this.retire(c, 1000, "replaced");
    for (const c of excess) this.retire(c, ROOM_FULL_CLOSE_CODE, "too many connections");
    if (calls.length) this.ctx.waitUntil(this.stopSessions(calls));
    return { voice, ids: new Set([...same, ...excess].map((c) => c.id)) };
  }

  /** Without state the socket is ignored from here on. */
  private retire(conn: Connection, code: number, reason: string) {
    conn.setState(null);
    conn.close(code, reason);
  }

  onClose(conn: Connection, code: number) {
    // Turned away before joining (unauthenticated, room full): nothing changed.
    if (!conn.state) return;
    // The closing socket may still be listed; exclude it explicitly.
    // A host who leaves on purpose hands over at once; a dropped one gets the grace period.
    // Only the host's own deliberate leave skips the grace period; a guest
    // leaving must not cut short an absent host's grace.
    const { user: { id: user }, watch, since, joinedAt } = conn.state as ConnState;
    const last = !this.hasOtherConnection(user, conn.id);
    if (last) {
      this.ctx.waitUntil(presenceSafely(presenceLeave(this.env.DB, user, this.name)));
      if (code !== LEAVE_CLOSE_CODE && this.options.chatOn) {
        this.ctx.waitUntil(this.chatLog.dropped(user, since ?? joinedAt, Date.now()));
      } else {
        this.ctx.waitUntil(this.chatLog.left(user, Date.now()));
      }
      this.leaveLineUp(conn.id, code === LEAVE_CLOSE_CODE);
    }
    const hostChanged = this.refreshHost(conn.id, code === LEAVE_CLOSE_CODE && user === this.host);
    this.broadcastMembers(undefined, conn.id);
    this.syncWatch({ exclude: conn.id, change: last ? { from: user, signal: watch?.signal } : undefined, hostChanged });
    if ((conn.state as ConnState | null)?.voice) this.broadcastVoice(conn.id);
    // Don't keep the room waiting for a phone that has gone.
    this.ctx.waitUntil(this.endHold((id) => id === conn.id));
  }

  /**
   * Called by the Worker (RPC) to proxy one SFU call for a member who is in
   * the room. Checks that the session belongs to the caller and that pulled
   * tracks come from sessions opened in this party.
   */
  async voice(userId: string, op: VoiceOp, bodyJson: string): Promise<VoiceReply> {
    let body: any;
    try {
      body = JSON.parse(bodyJson || "{}");
    } catch {
      body = {};
    }
    const res = await this.voiceCall(userId, op, body);
    return { status: res.status, json: JSON.stringify(res.body) };
  }

  private async voiceCall(userId: string, op: VoiceOp, body: any): Promise<VoiceResult> {
    if (!this.presentUserIds().includes(userId)) return { status: 403, body: { error: "not_in_party" } };
    if (!this.options.voiceOn) return { status: 403, body: { error: "voice_disabled" } };
    const sfu = this.sfu();
    if (!sfu) return { status: 503, body: { error: "voice_unavailable" } };
    try {
      if (op === "ice") return { status: 200, body: { iceServers: await sfu.iceServers(), supportsPublish: true } };
      if (op === "publish") {
        const offer = parseSessionDescription(body?.sessionDescription);
        const tracks = parseTracks(body?.tracks);
        if (!offer || offer.type !== "offer" || !tracks || tracks.length !== 1 ||
            tracks[0].location !== "local" || tracks[0].trackName !== "mic" ||
            Object.hasOwn(body, "sessionId")) {
          return { status: 400, body: { error: "bad_publication" } };
        }
        const started = performance.now();
        let reserved: boolean;
        try {
          reserved = await reserveVoiceSession(this.env.DB, userId);
        } catch {
          return { status: 503, body: { error: "voice_unavailable" } };
        }
        if (!reserved) {
          const retryAfterSeconds = await voiceRetryAfterSeconds(this.env.DB, userId);
          return { status: 429, body: { error: "rate_limited", ...(retryAfterSeconds === undefined ? {} : { retryAfterSeconds }) } };
        }
        const reservedAt = performance.now();
        const created = await sfu.newSession();
        const allocatedAt = performance.now();
        const sessionId = created?.sessionId;
        if (typeof sessionId !== "string" || !/^[A-Za-z0-9_-]{1,256}$/.test(sessionId)) {
          return { status: 502, body: { error: "sfu_error" } };
        }
        // Membership or room settings may change during allocation.
        if (!this.presentUserIds().includes(userId)) return { status: 403, body: { error: "not_in_party" } };
        if (!this.options.voiceOn) return { status: 403, body: { error: "voice_disabled" } };
        await this.ctx.storage.put(SFU_KEY(sessionId), userId);
        if (!this.presentUserIds().includes(userId)) return { status: 403, body: { error: "not_in_party" } };
        const ownedAt = performance.now();
        const result = await sfu.newTracks(sessionId, { sessionDescription: offer, tracks });
        const publishedAt = performance.now();
        if (!this.presentUserIds().includes(userId)) return { status: 403, body: { error: "not_in_party" } };
        // Elapsed phases only. Reserve this field after spreading upstream data
        // so the media service cannot substitute its own measurements.
        const publishTimingMs = {
          quota: Math.floor(reservedAt - started),
          session: Math.floor(allocatedAt - reservedAt),
          ownership: Math.floor(ownedAt - allocatedAt),
          tracks: Math.floor(publishedAt - ownedAt),
        };
        return { status: 200, body: { ...result, sessionId, publishTimingMs } };
      }
      if (op === "session") {
        let reserved: boolean;
        try {
          reserved = await reserveVoiceSession(this.env.DB, userId);
        } catch {
          return { status: 503, body: { error: "voice_unavailable" } };
        }
        if (!reserved) {
          const retryAfterSeconds = await voiceRetryAfterSeconds(this.env.DB, userId);
          return { status: 429, body: { error: "rate_limited", ...(retryAfterSeconds === undefined ? {} : { retryAfterSeconds }) } };
        }
        const { sessionId } = await sfu.newSession();
        // Match combined publication when membership ends during allocation.
        if (!this.presentUserIds().includes(userId)) return { status: 403, body: { error: "not_in_party" } };
        if (!this.options.voiceOn) return { status: 403, body: { error: "voice_disabled" } };
        await this.ctx.storage.put(SFU_KEY(sessionId), userId);
        if (!this.presentUserIds().includes(userId)) return { status: 403, body: { error: "not_in_party" } };
        return { status: 201, body: { sessionId } };
      }
      const sessionId = body?.sessionId;
      if (typeof sessionId !== "string" || (await this.ctx.storage.get<string>(SFU_KEY(sessionId))) !== userId) {
        return { status: 403, body: { error: "not_your_session" } };
      }
      const sdp = parseSessionDescription(body.sessionDescription);
      if (sdp === null) return { status: 400, body: { error: "bad_sdp" } };
      switch (op) {
        case "tracks": {
          const tracks = parseTracks(body.tracks);
          if (!tracks) return { status: 400, body: { error: "bad_tracks" } };
          if (tracks[0].location === "local" && !sdp) return { status: 400, body: { error: "offer_required" } };
          for (const t of tracks) {
            if (t.location === "remote" && !(await this.ctx.storage.get(SFU_KEY(t.sessionId!)))) {
              return { status: 403, body: { error: "unknown_session" } };
            }
          }
          const result = await sfu.newTracks(sessionId, { sessionDescription: sdp, tracks });
          if (!this.presentUserIds().includes(userId)) return { status: 403, body: { error: "not_in_party" } };
          return { status: 200, body: result };
        }
        case "renegotiate":
          if (!sdp) return { status: 400, body: { error: "answer_required" } };
          return { status: 200, body: (await sfu.renegotiate(sessionId, sdp)) };
        case "close": {
          const mids = Array.isArray(body.mids) ? body.mids.filter((m: unknown) => typeof m === "string").slice(0, 32) : [];
          if (!mids.length) return { status: 400, body: { error: "bad_tracks" } };
          return {
            status: 200,
            body: (await sfu.closeTracks(sessionId, {
              tracks: mids.map((mid: string) => ({ mid })),
              force: body.force === true,
              sessionDescription: sdp,
            })),
          };
        }
      }
    } catch (e) {
      if (e instanceof SfuError) return { status: 502, body: { error: "sfu_error" } };
      throw e;
    }
    return { status: 404, body: { error: "unknown_op" } };
  }

  /** Overridable in tests. */
  protected sfuFetch: typeof fetch = (input, init) => fetch(input, init);

  private sfu(): Sfu | null {
    const e = this.env;
    if (!e.REALTIME_APP_ID || !e.REALTIME_APP_TOKEN) return null;
    return new Sfu(
      {
        appId: e.REALTIME_APP_ID,
        token: e.REALTIME_APP_TOKEN,
        base: e.REALTIME_API_BASE || undefined,
        turnKeyId: e.REALTIME_TURN_KEY_ID,
        turnToken: e.REALTIME_TURN_TOKEN,
      },
      this.sfuFetch,
    );
  }

  async onMessage(conn: Connection, raw: WSMessage) {
    const state = conn.state as ConnState | null;
    if (!state) return;
    const now = Date.now();
    // Older connection state (before this limit existed) starts with a full budget.
    const [allowed, msgs] = takeToken(state.msgs ?? { tokens: MSG_BURST, at: now }, now, MSG_BURST, MSG_PER_SEC);
    if (!allowed) {
      // Drop it. Answer at most once a second, so a flood isn't echoed back 1:1.
      const warn = state.warnedAt === undefined || now - state.warnedAt >= 1000;
      conn.setState({ ...state, msgs, warnedAt: warn ? now : state.warnedAt });
      if (warn) this.send(conn, { t: "err", code: "rate_limited", msg: "slow down" });
      return;
    }
    const me: ConnState = { ...state, msgs };
    conn.setState(me);
    const msg = parseClientMessage(typeof raw === "string" ? raw : null);
    if (!msg) return this.send(conn, { t: "err", code: "bad_message", msg: "unrecognised message" });

    switch (msg.t) {
      case "ping":
        return this.send(conn, { t: "pong", c: msg.c, s: now });

      case "ctl": {
        if (!this.isHost(me.user.id)) return this.send(conn, { t: "err", code: "not_host", msg: "only the host controls playback" });
        if (msg.op === "countdown" && msg.version !== undefined && msg.version !== this.state.version) {
          return this.send(conn, { t: "err", code: "bad_message", msg: "playback changed" });
        }
        const held = activeHold(this.hold, this.state);
        const next = applyControl(this.state, msg, now);
        // Moving the held position keeps the room waiting; anything else ends the hold.
        if (held && (msg.op === "seek" || msg.op === "rate")) await this.setHold({ ...held, version: next.version });
        await this.setState(next, me.user.id);
        return;
      }

      case "hb": {
        // A report sent just before the hold must not start the room again.
        if (!this.isHost(me.user.id) || activeHold(this.hold, this.state)) return;
        const corrected = applyHeartbeat(this.state, msg, now);
        if (corrected) await this.setState(corrected, me.user.id);
        return;
      }

      case "chat": {
        if (!this.options.chatOn) return this.send(conn, { t: "err", code: "chat_disabled", msg: "chat is disabled in this party" });
        const text = msg.text.trim();
        if (!text) return;
        if (text.length > MAX_CHAT_LENGTH) return this.send(conn, { t: "err", code: "too_long", msg: `max ${MAX_CHAT_LENGTH} characters` });
        const [ok, bucket] = takeToken(me.chat, now);
        conn.setState({ ...me, chat: bucket });
        if (!ok) return this.send(conn, { t: "err", code: "rate_limited", msg: "slow down" });
        const line = { id: crypto.randomUUID(), from: me.user, text, at: now };
        this.broadcastMsg({ t: "chat", ...line });
        await this.chatLog.add(line);
        await this.wakeBy(this.chatLog.deadline);
        return;
      }

      case "react": {
        const [ok, react] = takeToken(me.react ?? { tokens: REACT_BURST, at: now }, now, REACT_BURST, REACT_PER_SEC);
        conn.setState({ ...me, react });
        if (!ok) return;
        this.broadcastMsg({ t: "react", from: me.user.id, e: msg.e, at: now });
        return;
      }

      case "watch": {
        const accounts = this.watchAccounts();
        const result = this.watchTogether
          ? applyWatch(msg, this.state, me.user.id, this.host, accounts, now)
          : { error: "bad_message" as const };
        if (!result) return;
        if ("error" in result) {
          const text = { bad_message: "watch action unavailable", rate_limited: "slow down", not_host: "only the host controls playback" };
          return this.send(conn, { t: "err", code: result.error, msg: text[result.error] });
        }
        if ("playback" in result) return this.setState(result.playback, me.user.id);
        this.setWatchMember(result.from, result.member);
        const signal = result.member.signal ?? accounts.get(result.from)?.signal;
        this.syncWatch({ change: { from: result.from, signal } });
        return;
      }

      case "match": {
        if (!isLiveMatch(this.state.mediaId)) return;
        const next = applyMatch(this.match, msg, me.user.id, this.host, this.presentUserIds(), now);
        if (next) await this.setMatch(next);
        return;
      }

      case "hold": {
        if (!msg.on) return this.endHold((id) => id === conn.id, msg, this.isHost(me.user.id));
        if (msg.version !== this.state.version) return;
        const held = activeHold(this.hold, this.state);
        if (held?.waiting[conn.id] || (!held && !canStartHold(this.state, now))) return;
        const [ok, holds] = takeToken(me.holds ?? { tokens: HOLD_BURST, at: now }, now, HOLD_BURST, HOLD_PER_SEC);
        conn.setState({ ...me, holds });
        if (!ok) return;
        const next = held ? null : pauseForHold(this.state, msg.pos, now);
        const until = now + HOLD_MAX_MS;
        // Named before the pause, so phones never show it as the host's.
        await this.setHold({
          version: next?.version ?? this.state.version,
          waiting: { ...held?.waiting, [conn.id]: { user: me.user.id, until } },
        });
        if (next) await this.setState(next, me.user.id);
        await this.wakeBy(until);
        return;
      }

      case "at": {
        if (msg.version !== undefined && this.state.version !== msg.version) return;
        const [ok, reports] = takeToken(me.reports ?? { tokens: AT_BURST, at: now }, now, AT_BURST, AT_PER_SEC);
        conn.setState({ ...me, reports });
        if (!ok) return this.send(conn, { t: "err", code: "rate_limited", msg: "slow down" });
        this.broadcastMsg({ ...msg, from: me.user.id, at: now });
        return;
      }

      case "host": {
        if (!this.isHost(me.user.id)) return this.send(conn, { t: "err", code: "not_host", msg: "only the host can hand over" });
        if (!this.presentUserIds().includes(msg.to)) return;
        const hostChanged = this.host !== msg.to;
        this.host = msg.to;
        this.hostAwaySince = null;
        await this.ctx.storage.put({ host: this.host, hostAwaySince: null });
        this.broadcastMembers();
        if (hostChanged) this.syncWatch({ hostChanged });
        return;
      }

      case "sfu": {
        const { id, op, body } = msg;
        const { status, body: reply } = await this.voiceCall(me.user.id, op, body).catch((e): VoiceResult => {
          console.error("voice call failed", e);
          report(this.env, this.ctx, "voice call", e);
          return { status: 500, body: { error: "voice_failed" } };
        });
        // They may have been removed while the media service was answering.
        if (conn.state) this.send(conn, { t: "sfu", id, status, body: reply });
        return;
      }

      case "voice": {
        if ("leave" in msg) {
          if (!me.voice) return;
          conn.setState({ ...me, voice: undefined });
        } else {
          if (!this.options.voiceOn) return this.send(conn, { t: "err", code: "voice_disabled", msg: "voice is disabled in this party" });
          if ((await this.ctx.storage.get<string>(SFU_KEY(msg.sessionId))) !== me.user.id) {
            return this.send(conn, { t: "err", code: "not_your_session", msg: "that voice session is not yours" });
          }
          // They may have been removed while ownership was being read.
          if (!conn.state) return;
          conn.setState({ ...me, voice: { sessionId: msg.sessionId, track: msg.track, muted: msg.muted } });
        }
        this.broadcastVoice();
        return;
      }
    }
  }

  // --- moderation (RPC, called by safety.ts and account.ts) ----------------

  /**
   * Remove someone and keep them out. The creator can remove anyone; whoever
   * holds the remote can remove anyone but the creator. False if not allowed.
   */
  async removeMember(by: string, target: string): Promise<boolean> {
    const creator = this.meta?.hostUserId;
    const allowed = by === creator || (this.isHost(by) && this.presentUserIds().includes(by));
    if (this.ended || !allowed || target === by || target === creator) return false;
    if (!this.removed.includes(target)) {
      this.removed = [...this.removed, target].slice(-MAX_REMOVED);
      await this.ctx.storage.put("removed", this.removed);
    }
    this.eject(target, "removed");
    await this.forgetPerson(target);
    return true;
  }

  /** Disconnect someone whose account is gone or whom the creator blocked. */
  async turnAway(target: string): Promise<void> {
    this.eject(target, "unavailable");
    await this.forgetPerson(target);
  }

  /** Close the room for good and forget everything about it. Safe to repeat. */
  async end(): Promise<void> {
    this.ended = true;
    const now = Date.now();
    const live = this.voicePeers().map((p) => p.sessionId);
    const sessions = [...(await this.ctx.storage.list({ prefix: SFU_KEY("") })).keys()].map((key) => key.slice(SFU_KEY("").length));
    for (const user of this.presentUserIds()) {
      this.ctx.waitUntil(presenceSafely(presenceLeave(this.env.DB, user, this.name, now)));
    }
    for (const conn of this.getConnections<ConnState>()) this.refuse(conn, "party_ended");
    this.state = initialState(now);
    this.host = null;
    this.hostAwaySince = null;
    this.meta = null;
    this.removed = [];
    this.hold = null;
    this.match = emptyMatch();
    await this.ctx.storage.deleteAlarm();
    await this.ctx.storage.deleteAll();
    this.chatLog.clear();
    await this.ctx.storage.put("ended", true);
    if (sessions.length) this.ctx.waitUntil(this.stopSessions([...new Set([...live, ...sessions])].slice(0, MAX_STOPPED_SESSIONS * MAX_MEMBERS)));
  }

  /** Say why, then close. */
  private refuse(conn: Connection, code: TurnedAway) {
    const msg = { removed: "you were removed from this party", party_ended: "this party has ended", unavailable: "this party is unavailable" };
    this.send(conn, { t: "err", code, msg: msg[code] });
    this.retire(conn, TURNED_AWAY_CLOSE_CODES[code], code);
  }

  /** The same bookkeeping as a deliberate leave, for every device they have here. */
  private eject(target: string, code: TurnedAway) {
    const conns = ([...this.getConnections<ConnState>()] as Connection<ConnState>[]).filter((c) => c.state?.user.id === target);
    const live = conns.flatMap((c) => c.state!.voice?.sessionId ?? []);
    const signal = conns[0]?.state!.watch?.signal;
    for (const conn of conns) this.refuse(conn, code);
    this.ctx.waitUntil(this.stopVoice(target, live));
    if (!conns.length) return;
    this.ctx.waitUntil(presenceSafely(presenceLeave(this.env.DB, target, this.name)));
    const hostChanged = this.refreshHost(undefined, target === this.host);
    this.broadcastMembers();
    this.syncWatch({ change: { from: target, signal }, hostChanged });
    if (live.length) this.broadcastVoice();
    const gone = new Set(conns.map((c) => c.id));
    this.ctx.waitUntil(this.endHold((id) => gone.has(id)));
  }

  /**
   * Media flows between a phone and the SFU, so closing the socket alone
   * would leave a modified app listening. Forget the sessions, then stop them.
   */
  private async stopVoice(userId: string, live: string[]) {
    try {
      const keys = await this.ctx.storage.list<string>({ prefix: SFU_KEY("") });
      const owned = [...keys].filter(([, owner]) => owner === userId).map(([key]) => key.slice(SFU_KEY("").length));
      for (const id of owned) void this.ctx.storage.delete(SFU_KEY(id));
      const ids = [...new Set([...live, ...owned])].slice(0, MAX_STOPPED_SESSIONS);
      await this.stopSessions(ids);
    } catch (e) {
      console.error("stopping voice failed", e);
      report(this.env, this.ctx, "stop voice", e);
    }
  }

  private async stopSessions(ids: string[]) {
    for (let i = 0; i < ids.length; i += MAX_STOPPED_SESSIONS) {
      await Promise.allSettled(ids.slice(i, i + MAX_STOPPED_SESSIONS).map((id) => this.sfu()?.stopSession(id)));
    }
  }

  // --- helpers -------------------------------------------------------------

  private get options(): RoomOptions {
    return roomOptions(this.meta, this.state.mediaId);
  }

  private isHost(userId: string) {
    return this.host === userId;
  }

  private async setState(next: PlaybackState, by: string) {
    const before = this.state.mediaId;
    const wasNetflix = before?.startsWith("nf:");
    this.state = next;
    await this.ctx.storage.put("state", next);
    this.broadcastMsg({ t: "state", state: next, by });
    // Screens keep their delays for the next match; a line-up is for one ball.
    if (next.mediaId !== before && (this.match.line || isLiveMatch(next.mediaId))) {
      await this.setMatch({ ...this.match, line: null });
    }
    if (wasNetflix) this.syncWatch();
  }

  private async setMatch(match: MatchRoom) {
    this.match = match;
    this.broadcastMsg(matchSnapshot(match, Date.now()));
    await this.ctx.storage.put("match", match);
  }

  private async forgetDelay(user: string) {
    if (this.match.delays[user] === undefined && !this.match.line) return;
    await this.setMatch(withoutAbsent(withoutPerson(this.match, user), this.presentUserIds(), Date.now()));
  }

  /** Don't keep a line-up waiting for someone who left. A dropped phone gets the host's grace period to return. */
  private leaveLineUp(conn: string, onPurpose: boolean) {
    if (!this.match.line) return;
    if (onPurpose) return this.ctx.waitUntil(this.finishLineUp(conn));
    this.match = { ...this.match, line: { ...this.match.line, recheck: Date.now() + this.hostGraceMs } };
    this.ctx.waitUntil(this.ctx.storage.put("match", this.match));
  }

  private async finishLineUp(exclude?: string) {
    if (!this.match.line) return;
    const next = withoutAbsent(this.match, this.presentUserIds(exclude), Date.now());
    if (next.line === null) await this.setMatch(next);
  }

  private async forgetPerson(user: string) {
    await this.forgetDelay(user);
    await this.chatLog.forget(user, Date.now());
  }

  /** Bring the alarm forward if it is later than `at`. */
  private async wakeBy(at: number) {
    const alarm = await this.ctx.storage.getAlarm();
    if (alarm === null || alarm > at) await this.ctx.storage.setAlarm(at);
  }

  private async setHold(hold: Hold) {
    this.hold = hold;
    this.broadcastMsg({ t: "hold", version: hold.version, from: holdUsers(hold) });
    await this.ctx.storage.put("hold", hold);
  }

  /** Stop waiting for some phones; the room plays again after the last one. */
  private async endHold(gone: (conn: string, until: number) => boolean, done?: { pos?: number; at?: number }, byHost = false) {
    const held = activeHold(this.hold, this.state);
    if (!held) return;
    const left = withoutWaiting(held, gone);
    const before = Object.keys(held.waiting).length;
    const after = Object.keys(left.waiting).length;
    if (after === before) return;
    if (after > 0) return this.setHold(left);
    this.hold = null;
    await this.ctx.storage.delete("hold");
    await this.setState(resumeFromHold(this.state, Date.now(), done, byHost), Object.values(held.waiting)[0].user);
  }

  private get watchTogether(): boolean {
    return this.env.WATCH_TOGETHER !== "false";
  }

  private watchAccounts(exclude?: string): Map<string, WatchMember> {
    const accounts = new Map<string, WatchMember>();
    for (const c of this.getConnections<ConnState>()) {
      if (c.id !== exclude && c.state) accounts.set(c.state.user.id, c.state.watch ?? {});
    }
    return accounts;
  }

  private setWatchMember(user: string, watch: WatchMember, exclude?: string) {
    for (const c of this.getConnections<ConnState>()) {
      if (c.id !== exclude && c.state?.user.id === user) c.setState({ ...c.state, watch });
    }
  }

  /** Filter before every delivery, including the first snapshot after a join.
   * A disconnected host can still hold the role in grace, but cannot receive asks. */
  private syncWatch({ joined, exclude, change, hostChanged = false }: {
    joined?: string; exclude?: string; change?: { from: string; signal: WatchMember["signal"] }; hostChanged?: boolean;
  } = {}) {
    const accounts = this.watchAccounts(exclude);
    const now = Date.now();
    const presentHost = this.host && accounts.has(this.host) ? this.host : null;
    let next = Math.min(
      this.hostAwaySince === null ? Infinity : this.hostAwaySince + this.hostGraceMs,
      this.chatLog.deadline,
      this.match.line?.recheck ?? Infinity,
      this.meta?.creatorBy ?? Infinity,
    );
    const held = activeHold(this.hold, this.state);
    if (held) next = Math.min(next, holdDeadline(held));
    // Restrict even empty clearing frames to viewers who could see the old
    // request. A bystander should learn nothing from the timing of these frames.
    const recipients = new Set<string>();
    let publicChange = false;
    const notify = (from: string, signal: NonNullable<WatchMember["signal"]>) => {
      if ("status" in signal) publicChange = true;
      else {
        recipients.add(signal.host);
        recipients.add(from);
      }
    };
    if (change?.signal) notify(change.from, change.signal);
    for (const [from, member] of accounts) {
      if (!member.signal) continue;
      if (!this.watchTogether || !liveSignal(member, this.state, presentHost, now)) {
        notify(from, member.signal);
        const cleared = { ...member, signal: undefined };
        this.setWatchMember(from, cleared, exclude);
        accounts.set(from, cleared);
      } else {
        if (hostChanged && "status" in member.signal) publicChange = true;
        next = Math.min(next, member.signal.expiresAt);
      }
    }
    if (Number.isFinite(next)) void this.ctx.storage.setAlarm(next);
    if (!this.watchTogether || (!joined && !publicChange && !recipients.size)) return;
    for (const c of this.getConnections<ConnState>()) {
      if (!c.state || c.id === exclude) continue;
      const viewer = c.state.user.id;
      if (c.id !== joined && !publicChange && !recipients.has(viewer)) continue;
      const snapshot = watchSnapshot(accounts, this.state.version, this.host, viewer);
      if (c.id === joined && !snapshot.ready.length && !snapshot.requests.length) continue;
      this.send(c, snapshot);
    }
  }

  /** User ids present, in join order, de-duplicated (one user may use two devices). */
  private presentUserIds(excludeConn?: string): string[] {
    const conns = ([...this.getConnections<ConnState>()] as Connection<ConnState>[])
      .filter((c) => c.id !== excludeConn && c.state)
      .sort((a, b) => a.state!.joinedAt - b.state!.joinedAt);
    return [...new Set(conns.map((c) => c.state!.user.id))];
  }

  /** Whether this user has a socket here besides `connId` (friends presence). */
  private hasOtherConnection(userId: string, connId: string): boolean {
    for (const c of this.getConnections<ConnState>()) {
      if (c.id !== connId && c.state?.user.id === userId) return true;
    }
    return false;
  }

  /** Since when someone has been here, from their other connections. */
  private hereSince(userId: string, connId: string): number | undefined {
    const since = [...this.getConnections<ConnState>()].flatMap((c) =>
      c.id !== connId && c.state?.user.id === userId ? [c.state.since ?? c.state.joinedAt] : [],
    );
    return since.length ? Math.min(...since) : undefined;
  }

  private members(excludeConn?: string): Member[] {
    const seen = new Map<string, Member>();
    for (const c of this.getConnections<ConnState>()) {
      if (c.id === excludeConn || !c.state) continue;
      seen.set(c.state.user.id, c.state.user);
    }
    const order = this.presentUserIds(excludeConn);
    return order.map((id) => seen.get(id)!);
  }

  private get hostGraceMs(): number {
    const raw = this.env.HOST_GRACE_MS;
    const v = raw === undefined || raw === "" ? NaN : Number(raw);
    return Number.isFinite(v) && v >= 0 ? v : HOST_GRACE_MS;
  }

  /**
   * Whether the remote is still kept for a creator who hasn't arrived. Guests
   * in a YouTube room can play something themselves, so they wait only so long.
   */
  private awaitingCreator(excludeConn: string | undefined, now: number): boolean {
    const meta = this.meta;
    if (!meta?.creatorPending) return false;
    if (meta.appId !== "youtube") return true;
    const waiting = this.presentUserIds(excludeConn).length > 0;
    const expired = waiting && meta.creatorBy !== undefined && now >= meta.creatorBy;
    const creatorBy = waiting && !expired ? (meta.creatorBy ?? now + CREATOR_WAIT_MS) : undefined;
    if (expired || creatorBy !== meta.creatorBy) {
      this.meta = { ...meta, creatorPending: !expired, creatorBy };
      void this.ctx.storage.put("meta", this.meta);
    }
    return !expired;
  }

  /**
   * Keep the host while present, and for a grace period after they drop off;
   * then the creator if present; else the earliest joiner.
   * Returns true when the host changed.
   */
  private refreshHost(excludeConn?: string, leftOnPurpose = false): boolean {
    const now = Date.now();
    if (this.awaitingCreator(excludeConn, now)) return false;
    const grace = leftOnPurpose ? 0 : this.hostGraceMs;
    const next = nextHost(this.host, this.hostAwaySince, this.presentUserIds(excludeConn), this.meta?.hostUserId, now, grace);
    const changed = next.host !== this.host;
    if (changed || next.awaySince !== this.hostAwaySince) {
      this.host = next.host;
      this.hostAwaySince = next.awaySince;
      void this.ctx.storage.put({ host: next.host, hostAwaySince: next.awaySince });
    }
    return changed;
  }

  private send(conn: Connection, msg: ServerMessage) {
    conn.send(JSON.stringify(msg));
  }

  private broadcastMsg(msg: ServerMessage, without: string[] = []) {
    this.broadcast(JSON.stringify(msg), without);
  }

  private voicePeers(excludeConn?: string): VoicePeer[] {
    const out: VoicePeer[] = [];
    for (const c of this.getConnections<ConnState>()) {
      const st = c.state;
      if (c.id === excludeConn || !st?.voice) continue;
      out.push({ conn: c.id, userId: st.user.id, ...st.voice });
    }
    return out;
  }

  private broadcastVoice(excludeConn?: string) {
    this.broadcastMsg({ t: "voice", peers: this.voicePeers(excludeConn) }, excludeConn ? [excludeConn] : []);
  }

  private broadcastMembers(skipConn?: string, excludeConn?: string) {
    this.broadcastMsg(
      { t: "members", members: this.members(excludeConn), host: this.host },
      [skipConn, excludeConn].filter((x): x is string => !!x),
    );
  }
}
