import { importPKCS8, SignJWT } from "jose";

/**
 * Firebase Cloud Messaging (HTTP v1) from a Worker, without the Admin SDK.
 *
 * The service account JSON comes from the FCM_SERVICE_ACCOUNT secret. We sign
 * a short-lived RS256 JWT with its private key, trade it at Google's OAuth
 * endpoint for an access token (cached in module memory until ~5 min before
 * it expires), then POST one message per device token. Tokens FCM reports as
 * gone are deleted from D1.
 *
 * Invites reject missing or unusable local signing configuration before
 * reserving quota; optional start alerts skip it before claiming an interval.
 * Disabled configuration is logged once. Provider validation and delivery
 * still happen asynchronously and can fail after an invite is accepted.
 */

export const FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging";
export const GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token";
/** Refresh the cached access token this long before Google says it expires. */
export const TOKEN_REFRESH_MARGIN_MS = 5 * 60_000;
/** Android notification channel the app creates (and names in its manifest). */
export const ANDROID_CHANNEL_ID = "party_invites";

export type Fetch = (input: RequestInfo | URL, init?: RequestInit) => Promise<Response>;

export interface ServiceAccount {
  project_id: string;
  client_email: string;
  private_key: string;
  token_uri?: string;
}

export interface PushMessage {
  title: string;
  body: string;
  /** FCM data values must be strings. */
  data: { type: string; partyId: string; url: string };
  /** Same key replaces an older undelivered message (one per party). */
  collapseKey?: string;
}

export type SendResult = "ok" | "invalid_token" | "error";

/** Parsed FCM_SERVICE_ACCOUNT, or null when unset or unusable. */
export function parseServiceAccount(raw: string | undefined): ServiceAccount | null {
  if (!raw?.trim()) return null;
  try {
    const sa = JSON.parse(raw) as Partial<ServiceAccount>;
    if (
      typeof sa.project_id !== "string" || !sa.project_id.trim() ||
      typeof sa.client_email !== "string" || !sa.client_email.trim() ||
      typeof sa.private_key !== "string" || !sa.private_key.trim()
    ) {
      return null;
    }
    return { project_id: sa.project_id, client_email: sa.client_email, private_key: sa.private_key, token_uri: sa.token_uri };
  } catch {
    return null;
  }
}

let warned = false;
/** Log once per isolate that push is off, then stay quiet. */
export function warnPushDisabledOnce(reason: string) {
  if (warned) return;
  warned = true;
  console.log(`push notifications disabled: ${reason}`);
}

interface CachedToken {
  token: string;
  expiresAt: number;
}
const tokenCache = new Map<string, CachedToken>();
const inflight = new Map<string, Promise<CachedToken>>();

/** Tests only. */
export function resetFcmState() {
  tokenCache.clear();
  inflight.clear();
  warned = false;
}

/** A self-signed assertion for the OAuth JWT-bearer grant. */
export async function signAssertion(sa: ServiceAccount, nowMs = Date.now()): Promise<string> {
  const key = await importPKCS8(sa.private_key, "RS256");
  const iat = Math.floor(nowMs / 1000);
  return new SignJWT({ scope: FCM_SCOPE })
    .setProtectedHeader({ alg: "RS256", typ: "JWT" })
    .setIssuer(sa.client_email)
    .setSubject(sa.client_email)
    .setAudience(sa.token_uri ?? GOOGLE_TOKEN_URL)
    .setIssuedAt(iat)
    .setExpirationTime(iat + 3600)
    .sign(key);
}

/**
 * An OAuth access token for FCM, from the cache while it has more than
 * TOKEN_REFRESH_MARGIN_MS left. Concurrent callers share one request.
 */
export async function getAccessToken(sa: ServiceAccount, fetcher: Fetch = fetch, nowMs = Date.now()): Promise<string> {
  const cached = tokenCache.get(sa.client_email);
  if (cached && cached.expiresAt - TOKEN_REFRESH_MARGIN_MS > nowMs) return cached.token;
  let pending = inflight.get(sa.client_email);
  if (!pending) {
    pending = (async () => {
      const assertion = await signAssertion(sa, nowMs);
      const res = await fetcher(sa.token_uri ?? GOOGLE_TOKEN_URL, {
        method: "POST",
        headers: { "content-type": "application/x-www-form-urlencoded" },
        body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion }).toString(),
      }).catch(() => { throw new Error("oauth token request failed: request rejected"); });
      if (!res.ok) throw new Error(`oauth token request failed: ${res.status}`);
      const json = await res.json<{ access_token?: string; expires_in?: number }>()
        .catch(() => { throw new Error("oauth token response invalid"); });
      if (!json.access_token) throw new Error("oauth token response had no access_token");
      const entry = { token: json.access_token, expiresAt: nowMs + (json.expires_in ?? 3600) * 1000 };
      tokenCache.set(sa.client_email, entry);
      return entry;
    })().finally(() => inflight.delete(sa.client_email));
    inflight.set(sa.client_email, pending);
  }
  return (await pending).token;
}

/** The FCM v1 request body for one device. */
export function buildMessage(token: string, msg: PushMessage) {
  return {
    message: {
      token,
      notification: { title: msg.title, body: msg.body },
      data: msg.data,
      android: {
        priority: "high",
        ...(msg.collapseKey ? { collapse_key: msg.collapseKey } : {}),
        notification: { channel_id: ANDROID_CHANNEL_ID, ...(msg.collapseKey ? { tag: msg.collapseKey } : {}) },
      },
      apns: msg.collapseKey ? { headers: { "apns-collapse-id": msg.collapseKey } } : undefined,
    },
  };
}

interface FcmError {
  error?: {
    code?: number;
    status?: string;
    message?: string;
    details?: Array<{ errorCode?: string; fieldViolations?: Array<{ field?: string }> }>;
  };
}

/** Whether an FCM error means this token will never work again. */
export function isDeadToken(status: number, body: FcmError): boolean {
  const err = body.error ?? {};
  const codes = (err.details ?? []).map((d) => d.errorCode);
  if (codes.includes("UNREGISTERED") || status === 404 || err.status === "NOT_FOUND") return true;
  if (status === 400 && (err.status === "INVALID_ARGUMENT" || codes.includes("INVALID_ARGUMENT"))) {
    // INVALID_ARGUMENT also covers bad payloads; only a bad token counts.
    const aboutToken =
      /registration token|message\.token/i.test(err.message ?? "") ||
      (err.details ?? []).some((d) => d.fieldViolations?.some((f) => f.field === "message.token"));
    return aboutToken;
  }
  return false;
}

export async function sendToToken(
  sa: ServiceAccount,
  token: string,
  msg: PushMessage,
  fetcher: Fetch = fetch,
): Promise<SendResult> {
  const access = await getAccessToken(sa, fetcher);
  const res = await fetcher(`https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`, {
    method: "POST",
    headers: { authorization: `Bearer ${access}`, "content-type": "application/json" },
    body: JSON.stringify(buildMessage(token, msg)),
  });
  if (res.ok) return "ok";
  const body = (await res.json().catch(() => ({}))) as FcmError;
  // A revoked/expired access token: drop it so the next send fetches a new one.
  if (res.status === 401) tokenCache.delete(sa.client_email);
  if (isDeadToken(res.status, body)) return "invalid_token";
  console.error("fcm send failed", res.status);
  return "error";
}

export interface PushEnv {
  DB: D1Database;
  FCM_SERVICE_ACCOUNT?: string;
}

/** Shared configuration check for explicit invites, automatic alerts and sends. */
function pushServiceAccount(env: Pick<PushEnv, "FCM_SERVICE_ACCOUNT">): ServiceAccount | null {
  const sa = parseServiceAccount(env.FCM_SERVICE_ACCOUNT);
  if (!sa) warnPushDisabledOnce("service account configuration unavailable");
  return sa;
}

/** Local key preflight only; successful import cannot establish provider acceptance. */
export async function hasPushSigningKey(env: Pick<PushEnv, "FCM_SERVICE_ACCOUNT">): Promise<boolean> {
  const sa = pushServiceAccount(env);
  if (!sa) return false;
  try {
    await importPKCS8(sa.private_key, "RS256");
    return true;
  } catch {
    warnPushDisabledOnce("service account configuration unavailable");
    return false;
  }
}

/**
 * Sends one push may make. Each is a subrequest, and Workers cap those per
 * invocation (50 on the free plan), so stay under with room for the OAuth call.
 */
export const MAX_SENDS_PER_PUSH = 40;
/** D1 allows 100 bound parameters per statement. */
const IN_CHUNK = 90;

/**
 * Device tokens of `userIds`, round-robin by user (everyone's newest device
 * first), capped at MAX_SENDS_PER_PUSH.
 */
export async function tokensFor(db: D1Database, userIds: string[]): Promise<string[]> {
  const rows: Array<{ token: string; user_id: string; updated_at: number }> = [];
  for (let i = 0; i < userIds.length; i += IN_CHUNK) {
    const chunk = userIds.slice(i, i + IN_CHUNK);
    const res = await db
      .prepare(`SELECT token, user_id, updated_at FROM device_token WHERE user_id IN (${chunk.map(() => "?").join(",")})`)
      .bind(...chunk)
      .all<{ token: string; user_id: string; updated_at: number }>();
    rows.push(...res.results);
  }
  rows.sort((a, b) => b.updated_at - a.updated_at);
  const seen = new Map<string, number>();
  const ranked = rows.map((r) => {
    const rank = seen.get(r.user_id) ?? 0;
    seen.set(r.user_id, rank + 1);
    return { token: r.token, rank, at: r.updated_at };
  });
  ranked.sort((a, b) => a.rank - b.rank || b.at - a.at);
  return ranked.slice(0, MAX_SENDS_PER_PUSH).map((r) => r.token);
}

export interface PushOutcome {
  sent: number;
  pruned: number;
  failed: number;
}

/**
 * Send `msg` to every device of `userIds`, in parallel, and delete tokens FCM
 * says are dead. Never throws; meant for ctx.waitUntil.
 */
export async function pushToUsers(env: PushEnv, userIds: string[], msg: PushMessage, fetcher: Fetch = fetch): Promise<PushOutcome> {
  const outcome: PushOutcome = { sent: 0, pruned: 0, failed: 0 };
  const sa = pushServiceAccount(env);
  if (!sa) return outcome;
  if (userIds.length === 0) return outcome;
  try {
    const tokens = await tokensFor(env.DB, userIds);
    const results = await Promise.allSettled(tokens.map((t) => sendToToken(sa, t, msg, fetcher)));
    const dead: string[] = [];
    results.forEach((r, i) => {
      if (r.status === "fulfilled" && r.value === "ok") outcome.sent++;
      else if (r.status === "fulfilled" && r.value === "invalid_token") dead.push(tokens[i]);
      else {
        outcome.failed++;
        if (r.status === "rejected") console.error("fcm send failed: request rejected");
      }
    });
    if (dead.length) {
      await env.DB.batch(dead.map((t) => env.DB.prepare("DELETE FROM device_token WHERE token = ?").bind(t)));
      outcome.pruned = dead.length;
    }
  } catch {
    console.error("push failed");
  }
  return outcome;
}
