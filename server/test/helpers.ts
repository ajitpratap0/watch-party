import { exports } from "cloudflare:workers";
import { expect } from "vitest";
import type { ServerMessage } from "../src/protocol";

export const BASE = "http://localhost";
const PROJECT = "demo-watch-party";

/** An unsigned token shaped like the Firebase Auth emulator's. */
export function emulatorToken(uid: string, claims: Record<string, unknown> = {}) {
  const now = Math.floor(Date.now() / 1000);
  const enc = (o: unknown) => btoa(JSON.stringify(o)).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
  return `${enc({ alg: "none", typ: "JWT" })}.${enc({
    iss: `https://securetoken.google.com/${PROJECT}`,
    aud: PROJECT,
    sub: uid,
    user_id: uid,
    auth_time: now,
    iat: now,
    exp: now + 3600,
    firebase: { sign_in_provider: "anonymous", identities: {} },
    ...claims,
  })}.`;
}

export const api = (path: string, token?: string, init: RequestInit = {}, base = BASE) =>
  exports.default.fetch(`${base}${path}`, {
    ...init,
    headers: { ...(token ? { authorization: `Bearer ${token}` } : {}), "content-type": "application/json", ...(init.headers ?? {}) },
  });

export async function ticketFor(code: string, token: string): Promise<string> {
  const res = await api(`/api/parties/${code}/ticket`, token, { method: "POST" });
  expect(res.status).toBe(201);
  return (await res.json<{ ticket: string }>()).ticket;
}

export const openSocket = (code: string, query: string) =>
  exports.default.fetch(`${BASE}/parties/party-room/${code}?${query}`, { headers: { upgrade: "websocket" } });

/** Open a party socket (with a fresh ticket) and collect messages. */
export async function join(code: string, token: string, client?: string) {
  const res = await openSocket(code, `ticket=${await ticketFor(code, token)}${client ? `&client=${client}` : ""}`);
  expect(res.status).toBe(101);
  const ws = res.webSocket!;
  const inbox: ServerMessage[] = [];
  const waiters: Array<() => void> = [];
  ws.accept();
  ws.addEventListener("message", (e) => {
    inbox.push(JSON.parse(e.data as string));
    waiters.splice(0).forEach((w) => w());
  });
  const next = async <T extends ServerMessage["t"]>(t: T): Promise<Extract<ServerMessage, { t: T }>> => {
    for (;;) {
      const i = inbox.findIndex((m) => m.t === t);
      if (i >= 0) return inbox.splice(i, 1)[0] as any;
      await new Promise<void>((r) => waiters.push(r));
    }
  };
  const hasPending = (t: ServerMessage["t"]) => inbox.some((message) => message.t === t);
  return { ws, next, hasPending, send: (m: unknown) => ws.send(JSON.stringify(m)) };
}

