import { Server, type Connection, type ConnectionContext, type WSMessage } from "partyserver";
import {
  PROTOCOL_VERSION,
  MAX_CHAT_LENGTH,
  HOST_GRACE_MS,
  LEAVE_CLOSE_CODE,
  REACT_BURST,
  REACT_PER_SEC,
  ROOM_FULL_CLOSE_CODE,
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
  type VoicePeer,
} from "./protocol";
import type { Env } from "./env";

/** Header the Worker sets after verifying the session; never trusted from clients. */
export const USER_HEADER = "x-wp-user";

interface ConnState {
  user: Member;
  joinedAt: number;
  chat: Bucket;
  /** All messages from this connection; caps pings, control and heartbeats. */
  msgs: Bucket;
  /** When we last told this connection to slow down (one notice a second). */
  warnedAt?: number;
  /** Reactions from this connection; dropped silently when empty. */
  react?: Bucket;
  /** Where this connection's mic is published, while in voice. */
  voice?: { session: string; track: string };
}

/** Per-connection message budget: bursts of 40, then 10 a second. */
const MSG_BURST = 40;
const MSG_PER_SEC = 10;

interface RoomMeta {
  hostUserId: string;
  title: string;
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

  async onStart() {
    const [state, host, hostAwaySince, meta] = await Promise.all([
      this.ctx.storage.get<PlaybackState>("state"),
      this.ctx.storage.get<string>("host"),
      this.ctx.storage.get<number>("hostAwaySince"),
      this.ctx.storage.get<RoomMeta>("meta"),
    ]);
    this.state = state ?? initialState(Date.now());
    this.host = host ?? null;
    this.hostAwaySince = hostAwaySince ?? null;
    this.meta = meta ?? null;
  }

  /** Fires when a disconnected host's grace period runs out. */
  async onAlarm() {
    if (this.refreshHost()) this.broadcastMembers();
    // An alarm can fire a moment early; if the host is still inside the
    // grace period, check again when it ends.
    if (this.hostAwaySince !== null) {
      await this.ctx.storage.setAlarm(this.hostAwaySince + this.hostGraceMs);
    }
  }

  /** Called by the Worker (RPC) right after the party row is created in D1. */
  async init(meta: RoomMeta) {
    this.meta = meta;
    await this.ctx.storage.put("meta", meta);
  }

  /** Called by the Worker (RPC): Realtime sessions announced in voice right now. */
  async voiceSessionIds(): Promise<string[]> {
    return this.voicePeers().map((p) => p.session);
  }

  /** Called by the Worker (RPC) for the lobby preview. */
  async snapshot() {
    return { state: this.state, host: this.host, members: this.members(), now: Date.now() };
  }

  onConnect(conn: Connection, ctx: ConnectionContext) {
    const raw = ctx.request.headers.get(USER_HEADER);
    if (!raw) {
      conn.close(4001, "unauthenticated");
      return;
    }
    const user = JSON.parse(raw) as Member;
    if (!canJoin(this.presentUserIds(conn.id), user.id)) {
      // No state is set, so this socket never counts as a member.
      this.send(conn, { t: "err", code: "room_full", msg: "This party is full" });
      conn.close(ROOM_FULL_CLOSE_CODE, "room full");
      return;
    }
    const now = Date.now();
    conn.setState({ user, joinedAt: now, chat: { tokens: 5, at: now }, msgs: { tokens: MSG_BURST, at: now } });

    this.refreshHost();
    this.send(conn, {
      t: "welcome",
      v: PROTOCOL_VERSION,
      you: user,
      host: this.host,
      state: this.state,
      members: this.members(),
      now,
    });
    this.broadcastMembers(conn.id);
    // Always send it, so a reconnecting client drops anyone who left meanwhile.
    this.send(conn, { t: "voice", peers: this.voicePeers() });
  }

  onClose(conn: Connection, code: number) {
    // Turned away before joining (unauthenticated, room full): nothing changed.
    if (!conn.state) return;
    // The closing socket may still be listed; exclude it explicitly.
    // A host who leaves on purpose hands over at once; a dropped one gets the grace period.
    // Only the host's own deliberate leave skips the grace period; a guest
    // leaving must not cut short an absent host's grace.
    const user = (conn.state as ConnState | null)?.user.id;
    this.refreshHost(conn.id, code === LEAVE_CLOSE_CODE && user === this.host);
    this.broadcastMembers(undefined, conn.id);
    if ((conn.state as ConnState | null)?.voice) {
      this.broadcastMsg({ t: "voice", peers: this.voicePeers(conn.id) }, [conn.id]);
    }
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
        await this.setState(applyControl(this.state, msg, now), me.user.id);
        return;
      }

      case "hb": {
        if (!this.isHost(me.user.id)) return;
        const corrected = applyHeartbeat(this.state, msg, now);
        if (corrected) await this.setState(corrected, me.user.id);
        return;
      }

      case "chat": {
        const text = msg.text.trim();
        if (!text) return;
        if (text.length > MAX_CHAT_LENGTH) return this.send(conn, { t: "err", code: "too_long", msg: `max ${MAX_CHAT_LENGTH} characters` });
        const [ok, bucket] = takeToken(me.chat, now);
        conn.setState({ ...me, chat: bucket });
        if (!ok) return this.send(conn, { t: "err", code: "rate_limited", msg: "slow down" });
        this.broadcastMsg({ t: "chat", id: crypto.randomUUID(), from: me.user, text, at: now });
        return;
      }

      case "react": {
        const [ok, react] = takeToken(me.react ?? { tokens: REACT_BURST, at: now }, now, REACT_BURST, REACT_PER_SEC);
        conn.setState({ ...me, react });
        if (!ok) return;
        this.broadcastMsg({ t: "react", from: me.user.id, e: msg.e, at: now });
        return;
      }

      case "voice": {
        let voice: ConnState["voice"];
        if (msg.session && msg.track) {
          // Only a session this member opened for this party, with their own mic track name.
          const owned = await this.env.DB.prepare("SELECT 1 FROM voice_session WHERE id = ? AND user_id = ? AND party_id = ?")
            .bind(msg.session, me.user.id, this.name)
            .first();
          if (!owned || msg.track !== `mic-${me.user.id}`) {
            return this.send(conn, { t: "err", code: "voice_rejected", msg: "unknown voice session" });
          }
          voice = { session: msg.session, track: msg.track };
        }
        conn.setState({ ...me, voice });
        this.broadcastMsg({ t: "voice", peers: this.voicePeers() });
        return;
      }

      case "host": {
        if (!this.isHost(me.user.id)) return this.send(conn, { t: "err", code: "not_host", msg: "only the host can hand over" });
        if (!this.presentUserIds().includes(msg.to)) return;
        this.host = msg.to;
        this.hostAwaySince = null;
        await this.ctx.storage.put({ host: this.host, hostAwaySince: null });
        this.broadcastMembers();
        return;
      }
    }
  }

  // --- helpers -------------------------------------------------------------

  private isHost(userId: string) {
    return this.host === userId;
  }

  private async setState(next: PlaybackState, by: string) {
    this.state = next;
    await this.ctx.storage.put("state", next);
    this.broadcastMsg({ t: "state", state: next, by });
  }

  /** User ids present, in join order, de-duplicated (one user may use two devices). */
  private presentUserIds(excludeConn?: string): string[] {
    const conns = ([...this.getConnections<ConnState>()] as Connection<ConnState>[])
      .filter((c) => c.id !== excludeConn && c.state)
      .sort((a, b) => a.state!.joinedAt - b.state!.joinedAt);
    return [...new Set(conns.map((c) => c.state!.user.id))];
  }

  /** Everyone in voice, one entry per connection that published a mic. */
  private voicePeers(excludeConn?: string): VoicePeer[] {
    const peers: VoicePeer[] = [];
    for (const c of this.getConnections<ConnState>()) {
      if (c.id === excludeConn || !c.state?.voice) continue;
      peers.push({ userId: c.state.user.id, ...c.state.voice });
    }
    return peers;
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
   * Keep the host while present, and for a grace period after they drop off;
   * then the creator if present; else the earliest joiner.
   * Returns true when the host changed.
   */
  private refreshHost(excludeConn?: string, leftOnPurpose = false): boolean {
    const now = Date.now();
    const grace = leftOnPurpose ? 0 : this.hostGraceMs;
    const next = nextHost(this.host, this.hostAwaySince, this.presentUserIds(excludeConn), this.meta?.hostUserId, now, grace);
    const changed = next.host !== this.host;
    if (next.awaySince !== null && this.hostAwaySince === null && grace > 0) {
      // The host just dropped off: re-check once the grace period is over.
      void this.ctx.storage.setAlarm(next.awaySince + grace);
    }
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

  private broadcastMembers(skipConn?: string, excludeConn?: string) {
    this.broadcastMsg(
      { t: "members", members: this.members(excludeConn), host: this.host },
      [skipConn, excludeConn].filter((x): x is string => !!x),
    );
  }
}
