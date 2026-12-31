import type { Context, Next } from "hono";
import { Hono } from "hono";
import { HTTPException } from "hono/http-exception";
import { routePath } from "hono/route";
import { getServerByName, routePartykitRequest } from "partyserver";
import { accountPages, dailyCleanup, eraseAccount } from "./account";
import type { Env } from "./env";
import { AuthError, isLocalRequest, verifyEmulatorIdToken, verifyFirebaseIdToken, type FirebaseUser } from "./firebase";
import { ensureFriendCode, friends } from "./friends";
import { links } from "./links";
import { policy } from "./policy";
import { PartyRoom, USER_HEADER } from "./party";
import { devices, inviteFriends, inviteUrl, notifyFriendsOfStart } from "./push";
import { MAX_VOICE_BODY, VOICE_OPS, type Member, type VoiceOp } from "./protocol";
import { report } from "./report";
import { parseRoomCreate } from "./room-options";
import { blockedByCreator, blocks, endRoom, removeFromRoom, reports } from "./safety";

export { PartyRoom };

type Vars = { user: Member };
type Ctx = Context<{ Bindings: Env; Variables: Vars }>;
const app = new Hono<{ Bindings: Env; Variables: Vars }>();

app.onError((e, c) => {
  if (e instanceof HTTPException) return e.getResponse();
  console.error(e);
  // The matched route, never the address: that holds room codes.
  report(c.env, c.executionCtx, `${c.req.method} ${routePath(c, -1)}`, e);
  return c.text("Internal Server Error", 500);
});

app.get("/health", (c) => c.json({ ok: true }));

/** Whether voice is configured, so the app can hide the voice controls when it isn't. */
app.get("/api/voice", (c) => c.json({ enabled: Boolean(c.env.REALTIME_APP_ID && c.env.REALTIME_APP_TOKEN) }));

// Invite links: App Links / Universal Links files and /j/:code landing pages.
app.route("/", links);
app.route("/", accountPages);
// Public privacy, terms and child safety pages (off until their owner is configured).
app.route("/", policy);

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
 * Upsert profiles on authenticated calls outside voice signalling. The token's
 * name/picture (Google, Apple) win; guests set their name via PUT /api/me.
 */
async function currentUser(req: Request, env: Env): Promise<Member | null> {
  const fb = await verify(req, env);
  if (!fb) return null;
  const row = await env.DB.prepare(
    `INSERT INTO user (id, name, image, provider, created_at, updated_at)
     SELECT ?1, ?2, ?3, ?4, ?5, ?5
     -- A sign-in from before the account was deleted must not bring it back.
     WHERE NOT EXISTS (SELECT 1 FROM deleted_account WHERE id = ?1 AND deleted_at >= ?6)
     ON CONFLICT(id) DO UPDATE SET
       name = CASE WHEN ?2 <> '' THEN ?2 ELSE user.name END,
       image = COALESCE(?3, user.image),
       provider = ?4,
       updated_at = ?5
     RETURNING id, name, image`,
  )
    .bind(fb.uid, cleanName(fb.name), fb.picture, fb.provider, Date.now(), fb.authTime)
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

// Register these self-authenticating routes before profile-updating middleware.

/** Delete the caller's account. Repeating it succeeds; 202 means call again to continue. */
app.delete("/api/me", async (c) => {
  const user = await verify(c.req.raw, c.env);
  if (!user) return c.json({ error: "unauthenticated" }, 401);
  return c.body(null, (await eraseAccount(c.env, user.uid)) ? 204 : 202);
});

/** Verify every voice request without writing a profile. The party enforces membership. */
app.post("/api/parties/:id/voice/:op", async (c) => {
  const started = performance.now();
  const user = await verify(c.req.raw, c.env);
  const authenticated = performance.now();
  if (!user) return c.json({ error: "unauthenticated" }, 401);
  const id = c.req.param("id").toUpperCase();
  const op = c.req.param("op");
  if (!(VOICE_OPS as readonly string[]).includes(op)) return c.json({ error: "unknown_op" }, 404);
  const lookupStarted = performance.now();
  const exists = await c.env.DB.prepare("SELECT 1 FROM party WHERE id = ?").bind(id).first();
  const lookedUp = performance.now();
  if (!exists) return c.json({ error: "not_found" }, 404);
  const body = await c.req.text();
  if (body.length > MAX_VOICE_BODY) return c.json({ error: "too_large" }, 413);
  const roomStarted = performance.now();
  const room = await getServerByName<Env, PartyRoom>(c.env.PartyRoom, id);
  const res = await room.voice(user.uid, op as VoiceOp, body);
  const roomFinished = performance.now();
  if ((op === "ice" || op === "publish") && res.status === 200) {
    const response: Record<string, unknown> = JSON.parse(res.json);
    return c.json({
      ...response,
      [op === "ice" ? "iceTimingMs" : "publishRouteTimingMs"]: {
        authMs: Math.max(0, Math.round(authenticated - started)),
        lookupMs: Math.max(0, Math.round(lookedUp - lookupStarted)),
        roomMs: Math.max(0, Math.round(roomFinished - roomStarted)),
      },
    });
  }
  return c.body(res.json, res.status as 200, { "content-type": "application/json" });
});

app.use("/api/me", requireUser);
app.use("/api/parties", requireUser);
app.use("/api/parties/*", requireUser);
app.use("/api/friends", requireUser);
app.use("/api/friends/*", requireUser);
app.route("/api/friends", friends);
app.use("/api/devices", requireUser);
app.use("/api/devices/*", requireUser);
app.route("/api/devices", devices);
app.use("/api/blocks", requireUser);
app.use("/api/blocks/*", requireUser);
app.route("/api/blocks", blocks);
app.use("/api/reports", requireUser);
app.route("/api/reports", reports);

app.get("/api/me", async (c) => c.json({ ...c.get("user"), friendCode: await ensureFriendCode(c.env.DB, c.get("user").id) }));

/** Guests pick a display name; signed-in users can change theirs. */
app.put("/api/me", async (c) => {
  const body = await c.req.json<{ name?: string }>().catch(() => ({}) as { name?: string });
  const name = cleanName(body.name);
  if (!name) return c.json({ error: "name_required" }, 400);
  // requireUser has set updated_at. Setting it again could undo the mark of a
  // deletion that began meanwhile (see eraseAccount).
  await c.env.DB.prepare("UPDATE user SET name = ? WHERE id = ?").bind(name, c.get("user").id).run();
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
  const body = parseRoomCreate(await c.req.text(), `${user.name}'s party`);
  if (!body) return c.json({ error: "bad_request" }, 400);
  const key = c.req.header("Idempotency-Key") ?? null;
  if (key !== null && !/^[a-zA-Z0-9_-]{16,64}$/.test(key)) return c.json({ error: "bad_request" }, 400);
  const { title, ...options } = body;
  const originalOptions = key === null ? null : JSON.stringify([options.appId, options.chatOn, options.voiceOn]);
  let id = partyCode();
  const now = Date.now();
  // Enforce the quota and claim the key in one statement, even for parallel retries.
  const inserted = await c.env.DB.prepare(
    `INSERT INTO party (id, host_user_id, title, created_at, creation_key, creation_options)
     SELECT ?1, ?2, ?3, ?4, ?5, ?6
     WHERE (SELECT COUNT(*) FROM party WHERE host_user_id = ?2 AND created_at > ?7) < ?8
     ON CONFLICT(host_user_id, creation_key) DO NOTHING`,
  )
    .bind(id, user.id, title, now, key, originalOptions, now - 3_600_000, MAX_PARTIES_PER_HOUR)
    .run();
  const created = inserted.meta.changes > 0;
  if (!created) {
    // A retry still works when the first request took the last available slot.
    const prior = key === null ? null : await c.env.DB.prepare(
      "SELECT id, title, creation_options FROM party WHERE host_user_id = ? AND creation_key = ?",
    ).bind(user.id, key).first<{ id: string; title: string; creation_options: string }>();
    if (!prior) return c.json({ error: "rate_limited" }, 429);
    if (prior.title !== title || prior.creation_options !== originalOptions) {
      return c.json({ error: "idempotency_conflict" }, 409);
    }
    id = prior.id;
  }
  const room = await getServerByName<Env, PartyRoom>(c.env.PartyRoom, id);
  // Also finish a previous attempt interrupted between D1 and the room RPC.
  await room.init({ hostUserId: user.id, title, ...options });
  if (created && c.env.NOTIFY_FRIENDS_ON_START === "true") {
    c.executionCtx.waitUntil(notifyFriendsOfStart(c.env, { id: user.id }, { id, url: inviteUrl(c.req.url, id) }));
  }
  return c.json({ id, title, hostUserId: user.id, ...options }, 201);
});

app.get("/api/parties/:id", async (c) => {
  const id = c.req.param("id").toUpperCase();
  c.header("Cache-Control", "private, no-store");
  const row = await c.env.DB.prepare(`SELECT id, title, ended_at FROM party WHERE id = ?1 AND NOT ${blockedByCreator("?2")}`)
    .bind(id, c.get("user").id)
    .first<{ id: string; title: string; ended_at: number | null }>();
  if (!row) return c.json({ error: "not_found" }, 404);
  if (row.ended_at !== null) return c.json({ error: "party_ended" }, 410);
  const room = await getServerByName<Env, PartyRoom>(c.env.PartyRoom, id);
  const { appId, chatOn, voiceOn } = await room.preview();
  // Older clients require a string here. The current host arrives in the joined welcome.
  return c.json({ id: row.id, title: row.title, hostUserId: "", appId, chatOn, voiceOn });
});

/**
 * Trade the caller's ID token (in the header) for a one-time, short-lived
 * ticket to open this party's WebSocket.
 */
app.post("/api/parties/:id/ticket", async (c) => {
  const id = c.req.param("id").toUpperCase();
  const party = await c.env.DB.prepare(`SELECT ended_at FROM party WHERE id = ?1 AND NOT ${blockedByCreator("?2")}`)
    .bind(id, c.get("user").id)
    .first<{ ended_at: number | null }>();
  if (!party) return c.json({ error: "not_found" }, 404);
  if (party.ended_at !== null) return c.json({ error: "party_ended" }, 410);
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

/** Redeem a socket ticket once; returns the member it was issued to. */
async function redeemTicket(ticket: string, partyId: string, env: Env): Promise<Member | null> {
  const used = await env.DB.prepare("DELETE FROM socket_ticket WHERE id = ? AND party_id = ? AND expires_at > ? RETURNING user_id")
    .bind(ticket, partyId, Date.now())
    .first<{ user_id: string }>();
  if (!used) return null;
  const row = await env.DB.prepare(
    `SELECT id, name, image FROM user WHERE id = ?1
       AND NOT EXISTS (SELECT 1 FROM party WHERE party.id = ?2 AND ${blockedByCreator("?1")})`,
  )
    .bind(used.user_id, partyId)
    .first<{ id: string; name: string; image: string | null }>();
  return row ? { id: row.id, name: row.name || "Guest", image: row.image } : null;
}

/** Push an invite to accepted friends (see push.ts). */
app.post("/api/parties/:id/invite", inviteFriends);

app.post("/api/parties/:id/remove", removeFromRoom);
app.post("/api/parties/:id/end", endRoom);

export default {
  async fetch(req: Request, env: Env, ctx: ExecutionContext) {
    // WebSocket: /parties/party-room/<code>?ticket=<one-time ticket>
    const party = await routePartykitRequest(req, env, {
      onBeforeConnect: async (r, lobby) => {
        const ticket = new URL(r.url).searchParams.get("ticket");
        // The ticket is tied to this party, so an unknown party fails here too.
        const user = ticket ? await redeemTicket(ticket, lobby.name, env).catch((e) => {
          report(env, ctx, "redeem ticket", e);
          throw e;
        }) : null;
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
  async scheduled(_event: ScheduledController, env: Env, ctx: ExecutionContext) {
    try {
      await dailyCleanup(env);
    } catch (e) {
      report(env, ctx, "daily cleanup", e);
      throw e;
    }
  },
} satisfies ExportedHandler<Env>;
