import { Hono } from "hono";
import { getServerByName, routePartykitRequest } from "partyserver";
import { createAuth } from "./auth";
import type { Env } from "./env";
import { PartyRoom, USER_HEADER } from "./party";
import type { Member } from "./protocol";

export { PartyRoom };

type Vars = { user: Member };
const app = new Hono<{ Bindings: Env; Variables: Vars }>();

app.get("/health", (c) => c.json({ ok: true }));

// Better Auth: sign-in (Google / Apple ID token, or guest), session, sign-out.
app.post("/api/auth/sign-in/anonymous", async (c, next) => {
  if (c.env.ALLOW_GUESTS !== "true") return c.json({ error: "guests_disabled" }, 403);
  await next();
});
app.on(["GET", "POST"], "/api/auth/*", (c) => createAuth(c.env).handler(c.req.raw));

/** Resolve the signed-in user from `Authorization: Bearer <token>` (or `?token=` for WebSockets). */
async function currentUser(req: Request, env: Env): Promise<Member | null> {
  const headers = new Headers(req.headers);
  const qp = new URL(req.url).searchParams.get("token");
  if (!headers.get("authorization") && qp) headers.set("authorization", `Bearer ${qp}`);
  const session = await createAuth(env).api.getSession({ headers });
  if (!session) return null;
  const u = session.user;
  return { id: u.id, name: u.name, image: u.image ?? null };
}

app.use("/api/parties/*", async (c, next) => {
  const user = await currentUser(c.req.raw, c.env);
  if (!user) return c.json({ error: "unauthenticated" }, 401);
  c.set("user", user);
  await next();
});
app.use("/api/parties", async (c, next) => {
  const user = await currentUser(c.req.raw, c.env);
  if (!user) return c.json({ error: "unauthenticated" }, 401);
  c.set("user", user);
  await next();
});

/** Party codes: 8 chars, no look-alikes (0/O, 1/I/L), easy to read out loud. */
const ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";
function partyCode(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(8));
  return [...bytes].map((b) => ALPHABET[b % ALPHABET.length]).join("");
}

app.post("/api/parties", async (c) => {
  const user = c.get("user");
  const body = await c.req.json<{ title?: string }>().catch(() => ({}) as { title?: string });
  const title = (body.title ?? `${user.name}'s party`).slice(0, 80);
  const id = partyCode();
  await c.env.DB.prepare("INSERT INTO party (id, host_user_id, title, created_at) VALUES (?, ?, ?, ?)")
    .bind(id, user.id, title, Date.now())
    .run();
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

export default {
  async fetch(req: Request, env: Env, ctx: ExecutionContext) {
    // WebSocket: /parties/party-room/<code>?token=...
    const party = await routePartykitRequest(req, env, {
      onBeforeConnect: async (r, lobby) => {
        const user = await currentUser(r, env);
        if (!user) return new Response("unauthenticated", { status: 401 });
        const exists = await env.DB.prepare("SELECT 1 FROM party WHERE id = ?").bind(lobby.name).first();
        if (!exists) return new Response("not found", { status: 404 });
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
