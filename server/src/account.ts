import type { Context } from "hono";
import { Hono } from "hono";
import { getServerByName } from "partyserver";
import type { Env } from "./env";
import { HTML_HEADERS, STYLE, appName, escapeHtml } from "./links";
import type { PartyRoom } from "./party";
import { KEPT_AFTER_DELETION } from "./policy";
import { INVITE_WINDOW_MS } from "./push";
import { REPORT_RETENTION_MS, inRooms } from "./safety";
import { HOUR_MS } from "./voice-session-limit";

/** Rooms wiped per request, well inside the Worker's subrequest limit. */
const ROOMS_PER_PASS = 400;
/** ID tokens live for an hour; a day leaves plenty of room. */
const DELETED_ID_RETENTION_MS = 86_400_000;
/** Unfinished deletions the daily job continues, and rooms it wipes for each. */
const ACCOUNTS_PER_DAY = 5;
const ROOMS_PER_ACCOUNT = 80;

/**
 * Erase everything stored about one account. Safe to repeat after a failure.
 * Returns false when the account made so many rooms that another pass is needed.
 */
export async function eraseAccount(env: Env, userId: string, roomsPerPass = ROOMS_PER_PASS): Promise<boolean> {
  const now = Date.now();
  // First, so nothing below can be recreated by a request already on its way.
  await env.DB.batch([
    env.DB.prepare(
      "INSERT INTO deleted_account (id, deleted_at) VALUES (?1, ?2) ON CONFLICT(id) DO UPDATE SET deleted_at = ?2",
    ).bind(userId, now),
    env.DB.prepare("UPDATE user SET updated_at = 0 WHERE id = ?").bind(userId),
  ]);
  return erase(env, userId, roomsPerPass);
}

/**
 * Erase an account whose `updated_at` was set to 0 when its deletion began. Any
 * newer sign-in writes a real time there, and then the profile stays.
 */
async function erase(env: Env, userId: string, roomsPerPass: number): Promise<boolean> {
  const db = env.DB;
  // Rooms marked ended count too: ending one can stop before the room is wiped.
  const { results: rooms } = await db.prepare("SELECT id FROM party WHERE host_user_id = ? ORDER BY id LIMIT ?")
    .bind(userId, roomsPerPass)
    .all<{ id: string }>();
  await inRooms(env, rooms, (room) => room.end());
  if (rooms.length === roomsPerPass) {
    // Only wiped rooms lose their row, so the next pass starts after them.
    await db.prepare("DELETE FROM party WHERE id IN (SELECT value FROM json_each(?))")
      .bind(JSON.stringify(rooms.map((r) => r.id)))
      .run();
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
    db.prepare("DELETE FROM user WHERE id = ? AND updated_at = 0").bind(userId),
  ]);
  return true;
}

/** SQL condition: this deletion has not finished, and its owner has not signed in again since. */
const UNFINISHED = "EXISTS (SELECT 1 FROM user WHERE user.id = deleted_account.id AND user.updated_at <= deleted_account.deleted_at)";

/** Daily cleanup (see `triggers` in wrangler.jsonc). */
export async function dailyCleanup(env: Env, now = Date.now()) {
  const db = env.DB;
  // Continue deletions that stopped part-way and those asked for by email
  // (docs/deployment.md). Each attempt moves the account to the back of the queue.
  const { results: unfinished } = await db.prepare(
    `SELECT id FROM deleted_account WHERE ${UNFINISHED} ORDER BY deleted_at LIMIT ?`,
  ).bind(ACCOUNTS_PER_DAY).all<{ id: string }>();
  const failures: unknown[] = [];
  for (const { id } of unfinished) {
    try {
      // Claimed in one step: from here on only a newer sign-in is accepted.
      const [, claimed] = await db.batch([
        db.prepare("UPDATE user SET updated_at = 0 WHERE id = ?1 AND updated_at <= (SELECT deleted_at FROM deleted_account WHERE id = ?1)").bind(id),
        db.prepare(`UPDATE deleted_account SET deleted_at = ? WHERE id = ? AND ${UNFINISHED}`).bind(Date.now(), id),
      ]);
      if (claimed.meta.changes) await erase(env, id, ROOMS_PER_ACCOUNT);
    } catch (e) {
      failures.push(e);
    }
  }
  await db.batch([
    db.prepare("DELETE FROM invite_log WHERE sent_at <= ?").bind(now - INVITE_WINDOW_MS),
    db.prepare("DELETE FROM voice_session_log WHERE created_at <= ?").bind(now - HOUR_MS),
    db.prepare("DELETE FROM report WHERE created_at <= ?").bind(now - REPORT_RETENTION_MS),
    db.prepare(`DELETE FROM deleted_account WHERE deleted_at <= ? AND NOT ${UNFINISHED}`).bind(now - DELETED_ID_RETENTION_MS),
  ]);
  if (failures.length) throw failures[0];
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
<li>Notification token and invite records</li>
</ul>
<h2>What is kept</h2>
${KEPT_AFTER_DELETION}
</main>
</body>
</html>`,
    { headers: HTML_HEADERS },
  );
});
