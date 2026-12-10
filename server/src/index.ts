import type { Context, Next } from "hono";
import { Hono } from "hono";
import { getServerByName, routePartykitRequest } from "partyserver";
import type { Env } from "./env";
import { AuthError, isLocalRequest, verifyEmulatorIdToken, verifyFirebaseIdToken, type FirebaseUser } from "./firebase";
import { ensureFriendCode, friends } from "./friends";
import { PartyRoom, USER_HEADER } from "./party";
import type { Member } from "./protocol";

export { PartyRoom };

type Vars = { user: Member };
type Ctx = Context<{ Bindings: Env; Variables: Vars }>;
const app = new Hono<{ Bindings: Env; Variables: Vars }>();

app.get("/health", (c) => c.json({ ok: true }));

const MAX_NAME = 40;
const cleanName = (n: unknown) => (typeof n === "string" ? n.trim().slice(0, MAX_NAME) : "");

/**
 * Verify the Firebase ID token from `Authorization: Bearer`. Tokens are never
 * read from the URL: sockets use one-time tickets (see /api/parties/:id/ticket).
 */
async function verify(req: Request, env: Env): Promise<FirebaseUser | null> {
  const header = req.headers.get("authorization");
  const token = header?.toLowerCase().startsWith("bearer ") ? header.slice(7).trim() : null;
  if (!token) return null;
  try {
    if (env.FIREBASE_AUTH_EMULATOR_HOST && isLocalRequest(req)) {
      return verifyEmulatorIdToken(token, env.FIREBASE_PROJECT_ID);
    }
    return await verifyFirebaseIdToken(token, env.FIREBASE_PROJECT_ID);
  } catch (e) {
    if (e instanceof AuthError) return null;
    throw e;
  }
}

/**
 * Upsert the user row on each authenticated call. The token's name/picture
 * (Google, Apple) win; guests set their name via PUT /api/me.
 */
async function currentUser(req: Request, env: Env): Promise<Member | null> {
  const fb = await verify(req, env);
  if (!fb) return null;
  const row = await env.DB.prepare(
    `INSERT INTO user (id, name, image, provider, created_at, updated_at)
     VALUES (?1, ?2, ?3, ?4, ?5, ?5)
     ON CONFLICT(id) DO UPDATE SET
       name = CASE WHEN ?2 <> '' THEN ?2 ELSE user.name END,
       image = COALESCE(?3, user.image),
       provider = ?4,
       updated_at = ?5
     RETURNING id, name, image`,
  )
    .bind(fb.uid, cleanName(fb.name), fb.picture, fb.provider, Date.now())
    .first<{ id: string; name: string; image: string | null }>();
  if (!row) return null;
  return { id: row.id, name: row.name || "Guest", image: row.image };
}

async function requireUser(c: Ctx, next: Next) {
  const user = await currentUser(c.req.raw, c.env);
  if (!user) return c.json({ error: "unauthenticated" }, 401);
  c.set("user", user);
  await next();
}
app.use("/api/me", requireUser);
app.use("/api/parties", requireUser);
app.use("/api/parties/*", requireUser);
app.use("/api/friends", requireUser);
app.use("/api/friends/*", requireUser);
app.route("/api/friends", friends);

app.get("/api/me", async (c) => c.json({ ...c.get("user"), friendCode: await ensureFriendCode(c.env.DB, c.get("user").id) }));

/** Guests pick a display name; signed-in users can change theirs. */
app.put("/api/me", async (c) => {
  const body = await c.req.json<{ name?: string }>().catch(() => ({}) as { name?: string });
  const name = cleanName(body.name);
  if (!name) return c.json({ error: "name_required" }, 400);
  await c.env.DB.prepare("UPDATE user SET name = ?, updated_at = ? WHERE id = ?")
    .bind(name, Date.now(), c.get("user").id)
    .run();
  return c.json({ ...c.get("user"), name });
});

/** Party codes: 8 chars, no look-alikes (0/O, 1/I/L), easy to read out loud. */
const ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";
function partyCode(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(8));
  return [...bytes].map((b) => ALPHABET[b % ALPHABET.length]).join("");
}

/** Parties one user may create per rolling hour. */
const MAX_PARTIES_PER_HOUR = 20;
/** How long a socket ticket stays valid. */
const TICKET_TTL_MS = 60_000;

function randomId(bytes = 32): string {
  const b = crypto.getRandomValues(new Uint8Array(bytes));
  return btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

app.post("/api/parties", async (c) => {
  const user = c.get("user");
  const body = await c.req.json<{ title?: string }>().catch(() => ({}) as { title?: string });
  const title = (body.title ?? `${user.name}'s party`).slice(0, 80);
  const id = partyCode();
  const now = Date.now();
  // Count and insert in one statement, so parallel requests can't slip past the limit.
  const inserted = await c.env.DB.prepare(
    `INSERT INTO party (id, host_user_id, title, created_at)
     SELECT ?1, ?2, ?3, ?4
     WHERE (SELECT COUNT(*) FROM party WHERE host_user_id = ?2 AND created_at > ?5) < ?6`,
  )
    .bind(id, user.id, title, now, now - 3_600_000, MAX_PARTIES_PER_HOUR)
    .run();
  if (inserted.meta.changes === 0) return c.json({ error: "rate_limited" }, 429);
  const room = await getServerByName<Env, PartyRoom>(c.env.PartyRoom, id);
  await room.init({ hostUserId: user.id, title });
  return c.json({ id, title, hostUserId: user.id }, 201);
});

app.get("/api/parties/:id", async (c) => {
  const id = c.req.param("id").toUpperCase();
  const row = await c.env.DB.prepare("SELECT id, host_user_id AS hostUserId, title, created_at AS createdAt FROM party WHERE id = ?")
    .bind(id)
    .first();
  if (!row) return c.json({ error: "not_found" }, 404);
  const room = await getServerByName<Env, PartyRoom>(c.env.PartyRoom, id);
  return c.json({ ...row, live: await room.snapshot() });
});

/**
 * Trade the caller's ID token (in the header) for a one-time, short-lived
 * ticket to open this party's WebSocket.
 */
app.post("/api/parties/:id/ticket", async (c) => {
  const id = c.req.param("id").toUpperCase();
  const exists = await c.env.DB.prepare("SELECT 1 FROM party WHERE id = ?").bind(id).first();
  if (!exists) return c.json({ error: "not_found" }, 404);
  const now = Date.now();
  const ticket = randomId();
  await c.env.DB.batch([
    c.env.DB.prepare("DELETE FROM socket_ticket WHERE expires_at <= ?").bind(now),
    c.env.DB.prepare("INSERT INTO socket_ticket (id, user_id, party_id, expires_at) VALUES (?, ?, ?, ?)").bind(
      ticket,
      c.get("user").id,
      id,
      now + TICKET_TTL_MS,
    ),
  ]);
  return c.json({ ticket, expiresAt: now + TICKET_TTL_MS }, 201);
});

// --- Voice (prototype): Cloudflare Realtime SFU behind the Worker ------------
// The app never sees the Realtime secret. It asks the Worker to open a session
// and to push/pull audio tracks; the Worker forwards to the Realtime API after
// checking the caller owns the session. Off until CF_REALTIME_APP_ID and
// CF_REALTIME_APP_SECRET are set.

const REALTIME_API = "https://rtc.live.cloudflare.com/v1/apps";
const SESSION_ID = /^[A-Za-z0-9_-]{1,128}$/;

const voiceEnabled = (env: Env) => !!(env.CF_REALTIME_APP_ID && env.CF_REALTIME_APP_SECRET);
/** Realtime sessions one user may open per rolling hour (each costs on the app's account). */
const MAX_VOICE_SESSIONS_PER_HOUR = 30;

async function realtime(env: Env, path: string, method: string, body?: unknown): Promise<Response> {
  const res = await fetch(`${REALTIME_API}/${env.CF_REALTIME_APP_ID}${path}`, {
    method,
    headers: { authorization: `Bearer ${env.CF_REALTIME_APP_SECRET}`, "content-type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  // Pass through the API's JSON (session descriptions, track status) as is.
  return new Response(res.body, { status: res.status, headers: { "content-type": "application/json" } });
}

app.get("/api/voice", (c) => c.json({ enabled: voiceEnabled(c.env) }));

app.post("/api/parties/:id/voice/sessions", async (c) => {
  if (!voiceEnabled(c.env)) return c.json({ error: "voice_not_configured" }, 503);
  const id = c.req.param("id").toUpperCase();
  const exists = await c.env.DB.prepare("SELECT 1 FROM party WHERE id = ?").bind(id).first();
  if (!exists) return c.json({ error: "not_found" }, 404);
  const now = Date.now();
  const [, recent] = await c.env.DB.batch<{ n: number }>([
    c.env.DB.prepare("DELETE FROM voice_session WHERE created_at < ?").bind(now - 86_400_000),
    c.env.DB.prepare("SELECT COUNT(*) AS n FROM voice_session WHERE user_id = ? AND created_at > ?").bind(
      c.get("user").id,
      now - 3_600_000,
    ),
  ]);
  if ((recent.results[0]?.n ?? 0) >= MAX_VOICE_SESSIONS_PER_HOUR) return c.json({ error: "rate_limited" }, 429);
  const res = await fetch(`${REALTIME_API}/${c.env.CF_REALTIME_APP_ID}/sessions/new`, {
    method: "POST",
    headers: { authorization: `Bearer ${c.env.CF_REALTIME_APP_SECRET}` },
  });
  if (!res.ok) return c.json({ error: "realtime_error", status: res.status }, 502);
  const { sessionId } = await res.json<{ sessionId?: string }>();
  if (!sessionId || !SESSION_ID.test(sessionId)) return c.json({ error: "realtime_error" }, 502);
  await c.env.DB.prepare("INSERT INTO voice_session (id, user_id, party_id, created_at) VALUES (?, ?, ?, ?)")
    .bind(sessionId, c.get("user").id, id, Date.now())
    .run();
  return c.json({ sessionId }, 201);
});

/** The caller's own session in this party, or a response to return instead. */
async function ownVoiceSession(c: Ctx): Promise<string | Response> {
  if (!voiceEnabled(c.env)) return c.json({ error: "voice_not_configured" }, 503);
  const sid = c.req.param("sid") ?? "";
  if (!SESSION_ID.test(sid)) return c.json({ error: "not_found" }, 404);
  const row = await c.env.DB.prepare("SELECT 1 FROM voice_session WHERE id = ? AND user_id = ? AND party_id = ?")
    .bind(sid, c.get("user").id, (c.req.param("id") ?? "").toUpperCase())
    .first();
  return row ? sid : c.json({ error: "not_found" }, 404);
}

interface TrackRequest {
  sessionDescription?: { type: "offer" | "answer"; sdp: string };
  tracks: Array<{ location: "local" | "remote"; mid?: string; trackName: string; sessionId?: string }>;
}

/** Push this member's mic track, or pull others' tracks (by session + track name). */
app.post("/api/parties/:id/voice/sessions/:sid/tracks", async (c) => {
  const sid = await ownVoiceSession(c);
  if (sid instanceof Response) return sid;
  const body = await c.req.json<TrackRequest>().catch(() => null);
  const ok =
    body &&
    Array.isArray(body.tracks) &&
    body.tracks.length > 0 &&
    body.tracks.length <= 32 &&
    body.tracks.every(
      (t) =>
        typeof t === "object" &&
        t !== null &&
        (t.location === "local" || t.location === "remote") &&
        typeof t.trackName === "string" &&
        SESSION_ID.test(t.trackName) &&
        (t.mid === undefined || (typeof t.mid === "string" && t.mid.length <= 32)) &&
        (t.location === "local" || (typeof t.sessionId === "string" && SESSION_ID.test(t.sessionId))),
    );
  if (!ok || !body) return c.json({ error: "bad_request" }, 400);
  // Pulls only from members in voice in this same room, and only while the
  // caller is in voice there too: no listening in from outside or unseen.
  if (body.tracks.some((t) => t.location === "remote")) {
    const room = await getServerByName<Env, PartyRoom>(c.env.PartyRoom, c.req.param("id").toUpperCase());
    const live = new Set(await room.voiceSessionIds());
    if (!live.has(sid) || body.tracks.some((t) => t.location === "remote" && !live.has(t.sessionId!))) {
      return c.json({ error: "not_in_voice" }, 403);
    }
  }
  return realtime(c.env, `/sessions/${sid}/tracks/new`, "POST", {
    sessionDescription: body.sessionDescription,
    // Forward only the fields the Realtime API expects.
    tracks: body.tracks.map(({ location, mid, trackName, sessionId }) => ({ location, mid, trackName, sessionId })),
  });
});

/** Answer the SFU's offer after a pull that needs renegotiation. */
app.put("/api/parties/:id/voice/sessions/:sid/renegotiate", async (c) => {
  const sid = await ownVoiceSession(c);
  if (sid instanceof Response) return sid;
  const body = await c.req.json<{ sessionDescription?: { type: string; sdp: string } }>().catch(() => null);
  if (body?.sessionDescription?.type !== "answer" || typeof body.sessionDescription.sdp !== "string") {
    return c.json({ error: "bad_request" }, 400);
  }
  return realtime(c.env, `/sessions/${sid}/renegotiate`, "PUT", { sessionDescription: body.sessionDescription });
});

/** Redeem a socket ticket once; returns the member it was issued to. */
async function redeemTicket(ticket: string, partyId: string, env: Env): Promise<Member | null> {
  const used = await env.DB.prepare("DELETE FROM socket_ticket WHERE id = ? AND party_id = ? AND expires_at > ? RETURNING user_id")
    .bind(ticket, partyId, Date.now())
    .first<{ user_id: string }>();
  if (!used) return null;
  const row = await env.DB.prepare("SELECT id, name, image FROM user WHERE id = ?")
    .bind(used.user_id)
    .first<{ id: string; name: string; image: string | null }>();
  return row ? { id: row.id, name: row.name || "Guest", image: row.image } : null;
}

export default {
  async fetch(req: Request, env: Env, ctx: ExecutionContext) {
    // WebSocket: /parties/party-room/<code>?ticket=<one-time ticket>
    const party = await routePartykitRequest(req, env, {
      onBeforeConnect: async (r, lobby) => {
        const ticket = new URL(r.url).searchParams.get("ticket");
        // The ticket is tied to this party, so an unknown party fails here too.
        const user = ticket ? await redeemTicket(ticket, lobby.name, env) : null;
        if (!user) return new Response("unauthenticated", { status: 401 });
        const headers = new Headers(r.headers);
        headers.set(USER_HEADER, JSON.stringify(user));
        return new Request(r, { headers });
      },
      // Lobby HTTP to the DO is not exposed; only WebSockets.
      onBeforeRequest: () => new Response("not found", { status: 404 }),
    });
    if (party) return party;
    return app.fetch(req, env, ctx);
  },
} satisfies ExportedHandler<Env>;
