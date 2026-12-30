import { createRemoteJWKSet, decodeJwt, jwtVerify, type JWTVerifyGetKey } from "jose";

/**
 * Firebase Auth ID-token verification on Workers (no Admin SDK needed).
 *
 * Rules from https://firebase.google.com/docs/auth/admin/verify-id-tokens:
 * RS256, signed by a key in Google's securetoken JWKS, aud = project id,
 * iss = https://securetoken.google.com/<project id>, non-empty sub,
 * auth_time in the past. `jose` checks exp/iat with a small clock tolerance.
 */
export const FIREBASE_JWKS_URL =
  "https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com";

/** Cached per isolate; jose refreshes on unknown `kid` and respects cache headers. */
let remoteJwks: JWTVerifyGetKey | null = null;
const googleKeys = (): JWTVerifyGetKey => (remoteJwks ??= createRemoteJWKSet(new URL(FIREBASE_JWKS_URL)));

export interface FirebaseUser {
  uid: string;
  name: string | null;
  picture: string | null;
  email: string | null;
  /** "anonymous", "google.com", "apple.com", ... */
  provider: string;
  /** When this person last signed in (ms since epoch). Refreshed tokens keep it. */
  authTime: number;
}

export class AuthError extends Error {}

function toUser(p: Record<string, unknown>): FirebaseUser {
  const fb = (p.firebase ?? {}) as { sign_in_provider?: string };
  return {
    uid: p.sub as string,
    name: typeof p.name === "string" ? p.name : null,
    picture: typeof p.picture === "string" ? p.picture : null,
    email: typeof p.email === "string" ? p.email : null,
    provider: fb.sign_in_provider ?? "unknown",
    authTime: typeof p.auth_time === "number" ? p.auth_time * 1000 : 0,
  };
}

export async function verifyFirebaseIdToken(
  token: string,
  projectId: string,
  keys: JWTVerifyGetKey = googleKeys(),
): Promise<FirebaseUser> {
  if (!projectId) throw new AuthError("FIREBASE_PROJECT_ID is not set");
  let payload: Record<string, unknown>;
  try {
    ({ payload } = await jwtVerify(token, keys, {
      algorithms: ["RS256"],
      audience: projectId,
      issuer: `https://securetoken.google.com/${projectId}`,
      clockTolerance: 30,
    }));
  } catch (e) {
    throw new AuthError(`invalid token: ${(e as Error).message}`);
  }
  if (typeof payload.sub !== "string" || payload.sub.length === 0 || payload.sub.length > 128) {
    throw new AuthError("invalid token: bad sub");
  }
  if (typeof payload.auth_time !== "number" || payload.auth_time * 1000 > Date.now() + 30_000) {
    throw new AuthError("invalid token: bad auth_time");
  }
  return toUser(payload);
}

/**
 * Tokens from the local Firebase Auth emulator are unsigned (alg "none").
 * Accept them only when the emulator is explicitly configured AND the request
 * is to localhost, so a stray setting can never open production.
 */
export function verifyEmulatorIdToken(token: string, projectId: string): FirebaseUser {
  const p = decodeJwt(token) as Record<string, unknown>;
  if (p.aud !== projectId || p.iss !== `https://securetoken.google.com/${projectId}`) {
    throw new AuthError("invalid emulator token");
  }
  if (typeof p.exp !== "number" || p.exp * 1000 < Date.now()) throw new AuthError("expired emulator token");
  if (typeof p.sub !== "string" || !p.sub) throw new AuthError("invalid emulator token");
  return toUser(p);
}

export function isLocalRequest(req: Request): boolean {
  const h = new URL(req.url).hostname;
  return h === "localhost" || h === "127.0.0.1" || h === "[::1]";
}
