/**
 * Thin client for the Cloudflare Realtime SFU HTTPS API.
 *
 * The app secret never leaves the Worker: phones talk to our party server,
 * which checks who they are and which sessions they own, then forwards the
 * call here. Docs: https://developers.cloudflare.com/realtime/sfu/https-api
 */

export const DEFAULT_SFU_BASE = "https://rtc.live.cloudflare.com/v1";

export interface SessionDescription {
  type: "offer" | "answer";
  sdp: string;
}

export interface TrackObject {
  location: "local" | "remote";
  mid?: string;
  sessionId?: string;
  trackName?: string;
}

export interface SfuConfig {
  appId: string;
  token: string;
  base?: string;
  /** Cloudflare TURN key; when set, clients get short-lived TURN credentials. */
  turnKeyId?: string;
  turnToken?: string;
}

export class SfuError extends Error {
  constructor(
    readonly status: number,
    message: string,
  ) {
    super(message);
  }
}

export class Sfu {
  // One instance serves one voice operation, including combined session + tracks.
  private deadline: number | undefined;

  private async exchange(url: string, init: RequestInit): Promise<{ res: Response; text: string }> {
    this.deadline ??= performance.now() + 6000;
    const remaining = this.deadline - performance.now();
    if (remaining <= 0) throw new SfuError(502, "SFU unavailable");
    const controller = new AbortController();
    let reader: ReadableStreamDefaultReader<Uint8Array> | undefined;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const cancel = () => {
      controller.abort();
      // A provider stream can ignore cancellation. Do not await its acknowledgement.
      void reader?.cancel().catch(() => {});
    };
    const expired = new Promise<never>((_, reject) => {
      timer = setTimeout(() => {
        cancel();
        reject(new SfuError(502, "SFU unavailable"));
      }, remaining);
    });
    const request = (async () => {
      const res = await this.fetcher(url, { ...init, signal: controller.signal });
      if (controller.signal.aborted) {
        void res.body?.cancel().catch(() => {});
        throw new SfuError(502, "SFU unavailable");
      }
      if (!res.ok) {
        void res.body?.cancel().catch(() => {});
        return { res, text: "" };
      }
      let text = "";
      if (res.body) {
        reader = res.body.getReader();
        const decoder = new TextDecoder();
        for (;;) {
          let chunk: ReadableStreamReadResult<Uint8Array>;
          try {
            chunk = await reader.read();
          } catch {
            throw new SfuError(502, "Invalid SFU response");
          }
          if (controller.signal.aborted) throw new SfuError(502, "SFU unavailable");
          if (chunk.done) break;
          text += decoder.decode(chunk.value, { stream: true });
        }
        text += decoder.decode();
        reader.releaseLock();
        reader = undefined;
      }
      return { res, text };
    })();
    try {
      return await Promise.race([request, expired]);
    } finally {
      if (timer !== undefined) clearTimeout(timer);
      if (reader) cancel();
    }
  }
  constructor(
    private readonly cfg: SfuConfig,
    private readonly fetcher: typeof fetch = fetch,
  ) {}

  private async call<T>(method: string, path: string, body?: unknown, emptyAcknowledgement = false): Promise<T> {
    const base = this.cfg.base ?? DEFAULT_SFU_BASE;
    let res: Response;
    let text: string;
    try {
      ({ res, text } = await this.exchange(`${base}/apps/${this.cfg.appId}${path}`, {
        method,
        headers: { authorization: `Bearer ${this.cfg.token}`, "content-type": "application/json" },
        body: body === undefined ? undefined : JSON.stringify(body),
      }));
    } catch (error) {
      if (error instanceof SfuError) throw error;
      throw new SfuError(502, "SFU unavailable");
    }
    if (!res.ok) {
      throw new SfuError(res.status, "SFU request failed");
    }
    try {
      // Renegotiation and closure can acknowledge without a JSON body.
      if (emptyAcknowledgement && text.trim() === "") return {} as T;
      const json: unknown = JSON.parse(text);
      if (typeof json !== "object" || json === null || Array.isArray(json)) {
        throw new Error("invalid response object");
      }
      return json as T;
    } catch {
      throw new SfuError(502, "Invalid SFU response");
    }
  }

  async newSession() {
    const response = await this.call<{ sessionId: unknown }>("POST", "/sessions/new");
    if (typeof response.sessionId !== "string" || !/^[A-Za-z0-9_-]{1,256}$/.test(response.sessionId)) {
      throw new SfuError(502, "Invalid SFU response");
    }
    return { ...response, sessionId: response.sessionId };
  }

  newTracks(sessionId: string, body: { sessionDescription?: SessionDescription; tracks: TrackObject[] }) {
    return this.call<Record<string, unknown>>("POST", `/sessions/${sessionId}/tracks/new`, body);
  }

  renegotiate(sessionId: string, sessionDescription: SessionDescription) {
    return this.call<Record<string, unknown>>("PUT", `/sessions/${sessionId}/renegotiate`, { sessionDescription }, true);
  }

  closeTracks(sessionId: string, body: { tracks: { mid: string }[]; force: boolean; sessionDescription?: SessionDescription }) {
    return this.call<Record<string, unknown>>("PUT", `/sessions/${sessionId}/tracks/close`, body, true);
  }

  /** Stop all media sent and received by a session, without its owner's help. */
  async stopSession(sessionId: string) {
    const { tracks } = await this.call<{ tracks?: unknown }>("GET", `/sessions/${sessionId}`);
    const mids = Array.isArray(tracks) ? tracks.map((t) => t?.mid).filter((mid) => typeof mid === "string" && mid) : [];
    if (mids.length) await this.closeTracks(sessionId, { tracks: mids.map((mid: string) => ({ mid })), force: true });
  }

  /** STUN always; TURN too when a TURN key is configured. */
  async iceServers(): Promise<unknown[]> {
    const stun = [{ urls: ["stun:stun.cloudflare.com:3478", "stun:stun.cloudflare.com:53"] }];
    if (!this.cfg.turnKeyId || !this.cfg.turnToken) return stun;
    const base = this.cfg.base ?? DEFAULT_SFU_BASE;
    try {
      const { res, text } = await this.exchange(`${base}/turn/keys/${this.cfg.turnKeyId}/credentials/generate-ice-servers`, {
        method: "POST",
        headers: { authorization: `Bearer ${this.cfg.turnToken}`, "content-type": "application/json" },
        body: JSON.stringify({ ttl: 6 * 3600 }),
      });
      if (!res.ok) {
        return stun;
      }
      const json: unknown = JSON.parse(text);
      if (!json || typeof json !== "object" || Array.isArray(json) || !("iceServers" in json)) return stun;
      const servers = Array.isArray(json.iceServers) ? json.iceServers : [json.iceServers];
      const valid: Record<string, unknown>[] = [];
      for (const server of servers) {
        if (!server || typeof server !== "object" || Array.isArray(server)) return stun;
        const { urls, username, credential } = server as Record<string, unknown>;
        const addresses = Array.isArray(urls) ? urls : [urls];
        if (addresses.length === 0 ||
            (username !== undefined && typeof username !== "string") ||
            (credential !== undefined && typeof credential !== "string")) return stun;
        for (const address of addresses) {
          if (typeof address !== "string") return stun;
          const match = /^(stuns?|turns?):([^/?#\\@%\s]+)(?:\?transport=(udp|tcp))?$/i.exec(address);
          if (!match) return stun;
          if (!/^(?:\[[0-9a-f:.]+\]|[^:[\]]+)(?::[0-9]+)?$/i.test(match[2])) return stun;
          // Parse only the authority so malformed ports and user info cannot
          // turn a provider response into invalid native ICE configuration.
          const parsed = new URL(`https://${match[2]}`);
          if (!parsed.hostname || parsed.username || parsed.password || parsed.pathname !== "/") return stun;
          if (/^turn/i.test(address) &&
              (typeof username !== "string" || !username || typeof credential !== "string" || !credential)) return stun;
        }
        // Native Android accepts a legacy `url` alias before `urls`.
        // Return only the fields validated here so provider metadata cannot
        // override the selected addresses or reach the client.
        valid.push({ urls, ...(username === undefined ? {} : { username }), ...(credential === undefined ? {} : { credential }) });
      }
      return [...stun, ...valid];
    } catch {
      // A relay service failure should not disable a direct STUN connection.
      return stun;
    }
  }
}

const isStr = (x: unknown): x is string => typeof x === "string" && x.length > 0 && x.length <= 256;

export function parseSessionDescription(x: unknown): SessionDescription | undefined | null {
  if (x === undefined) return undefined;
  const d = x as SessionDescription;
  if (!d || (d.type !== "offer" && d.type !== "answer") || typeof d.sdp !== "string" || d.sdp.length > 64_000) return null;
  return { type: d.type, sdp: d.sdp };
}

/** Validate a client's track list: all local or all remote, sane strings only. */
export function parseTracks(x: unknown): TrackObject[] | null {
  if (!Array.isArray(x) || x.length === 0 || x.length > 32) return null;
  const out: TrackObject[] = [];
  for (const t of x) {
    if (!t || (t.location !== "local" && t.location !== "remote")) return null;
    if (t.location === "local") {
      if (!isStr(t.mid) || !isStr(t.trackName)) return null;
      out.push({ location: "local", mid: t.mid, trackName: t.trackName });
    } else {
      if (!isStr(t.sessionId) || !isStr(t.trackName)) return null;
      out.push({ location: "remote", sessionId: t.sessionId, trackName: t.trackName });
    }
  }
  if (new Set(out.map((t) => t.location)).size !== 1) return null;
  return out;
}
