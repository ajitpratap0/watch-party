import type { Context } from "hono";
import { Hono } from "hono";
import { getServerByName } from "partyserver";
import type { Env } from "./env";
import { HTML_HEADERS, STYLE, appName, escapeHtml } from "./links";
import type { PartyRoom } from "./party";
import { REPORT_RETENTION_DAYS, REPORT_RETENTION_MS } from "./safety";

/** Rooms wiped per request, well inside the Worker's subrequest limit. */
const ROOMS_PER_PASS = 400;
/** ID tokens live for an hour; a day leaves plenty of room. */
const DELETED_ID_RETENTION_MS = 86_400_000;

/**
 * Erase everything stored about one account. Safe to repeat after a failure.
 * Returns false when the account made so many rooms that another pass is needed.
 */
export async function eraseAccount(env: Env, userId: string, roomsPerPass = ROOMS_PER_PASS): Promise<boolean> {
  const db = env.DB;
  const now = Date.now();
  // First, so nothing below can be recreated by a request already on its way.
  await db.prepare(
    "INSERT INTO deleted_account (id, deleted_at) VALUES (?1, ?2) ON CONFLICT(id) DO UPDATE SET deleted_at = ?2",
  ).bind(userId, now).run();

  const page = "SELECT id FROM party WHERE host_user_id = ?1 AND ended_at IS NULL ORDER BY id LIMIT ?2";
  const { results: rooms } = await db.prepare(page).bind(userId, roomsPerPass).all<{ id: string }>();
  for (let i = 0; i < rooms.length; i += 20) {
    await Promise.all(
      rooms.slice(i, i + 20).map(async ({ id }) => {
        const room = await getServerByName<Env, PartyRoom>(env.PartyRoom, id);
        await room.end();
      }),
    );
  }
  if (rooms.length === roomsPerPass) {
    await db.prepare(`UPDATE party SET ended_at = ?3 WHERE id IN (${page})`).bind(userId, roomsPerPass, now).run();
    return false;
  }

  const visiting = await db.prepare("SELECT party_id FROM presence WHERE user_id = ? AND party_id IS NOT NULL")
    .bind(userId)
    .first<{ party_id: string }>();
  if (visiting) {
    const room = await getServerByName<Env, PartyRoom>(env.PartyRoom, visiting.party_id);
    await room.turnAway(userId);
  }
  await db.batch([
    db.prepare("DELETE FROM invite_log WHERE recipient_id = ?").bind(userId),
    // Rooms, friends, blocks, devices, presence, tickets and logs cascade.
    db.prepare("DELETE FROM user WHERE id = ?").bind(userId),
  ]);
  return true;
}

/** Daily cleanup (see `triggers` in wrangler.jsonc). */
export async function purgeExpired(db: D1Database, now = Date.now()) {
  await db.batch([
    db.prepare("DELETE FROM report WHERE created_at <= ?").bind(now - REPORT_RETENTION_MS),
    db.prepare("DELETE FROM deleted_account WHERE deleted_at <= ?").bind(now - DELETED_ID_RETENTION_MS),
  ]);
}

export const accountPages = new Hono<{ Bindings: Env }>();

/** Public page for people who no longer have the app (required by Google Play). */
accountPages.get("/delete-account", (c: Context<{ Bindings: Env }>) => {
  const name = escapeHtml(appName(c.env));
  const email = (c.env.SUPPORT_EMAIL ?? "").trim();
  const request = /^[^\s@<>"?&]+@[^\s@<>"?&]+$/.test(email)
    ? `<a class="btn" href="mailto:${escapeHtml(email)}?subject=${encodeURIComponent(`Delete my ${appName(c.env)} account`)}">Request deletion by email</a>
<p class="note">Write to <b>${escapeHtml(email)}</b>. If you signed in with Google, send it from that address. If you were a guest, include your guest name and friend code.</p>`
    : `<p class="note">Email requests aren’t available yet. Please use the steps in the app.</p>`;
  return new Response(
    `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>Delete your ${name} account</title>
<meta name="theme-color" content="#0f0d1b">
<style>${STYLE}h2{font-size:18px;margin:24px 0 8px}li{margin:0 0 6px;color:var(--muted)}ul,ol{padding-left:20px}</style>
</head>
<body>
<main>
<div class="brand"><span class="logo" aria-hidden="true">▶</span>${name}</div>
<h1>Delete your ${name} account</h1>
<h2>Without the app</h2>
${request}
<h2>In the app</h2>
<ol><li>Open your profile.</li><li>Tap <b>Delete account</b> and confirm.</li></ol>
<p>This works for guests and Google accounts, and takes effect straight away.</p>
<h2>What is deleted</h2>
<ul>
<li>Your name, picture and sign-in record</li>
<li>Rooms you created, which end for everyone in them</li>
<li>Friends, requests, blocked people and friend code</li>
<li>Notification registration and invite records</li>
</ul>
<h2>What is kept</h2>
<ul>
<li>Reports about you, with your name and any reported message, for up to ${REPORT_RETENTION_DAYS} days so that abuse can be handled. Reports you made stay for the same time without your account attached.</li>
<li>Your random account ID for up to two days, so an old sign-in can’t bring the account back. It can also remain in a room someone else created, without your name, until that room ends.</li>
</ul>
</main>
</body>
</html>`,
    { headers: HTML_HEADERS },
  );
});
