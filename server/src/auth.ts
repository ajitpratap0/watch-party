import { betterAuth } from "better-auth";
import { anonymous, bearer } from "better-auth/plugins";

export interface AuthEnv {
  DB: D1Database;
  BETTER_AUTH_SECRET: string;
  BETTER_AUTH_URL: string;
  GOOGLE_CLIENT_ID?: string;
  GOOGLE_CLIENT_SECRET?: string;
  APPLE_CLIENT_ID?: string;
  APPLE_CLIENT_SECRET?: string;
  APPLE_APP_BUNDLE_IDENTIFIER?: string;
  /** "true" lets people join as a guest (name only). On in dev and for the spike. */
  ALLOW_GUESTS?: string;
}

/**
 * Better Auth on Workers + D1.
 *
 * The Flutter app signs in natively (google_sign_in / sign_in_with_apple),
 * then posts the provider ID token to `POST /api/auth/sign-in/social`
 * with `{ provider, idToken: { token } }`. The `bearer` plugin returns a
 * session token the app keeps in secure storage and sends as
 * `Authorization: Bearer <token>` on HTTP and on the party WebSocket.
 *
 * Guests: `POST /api/auth/sign-in/anonymous`, then `POST /api/auth/update-user`
 * with `{ name }`. Allowed only when ALLOW_GUESTS is "true".
 */
export function createAuth(env: AuthEnv) {
  const socialProviders: Record<string, unknown> = {};
  if (env.GOOGLE_CLIENT_ID) {
    socialProviders.google = {
      clientId: env.GOOGLE_CLIENT_ID,
      clientSecret: env.GOOGLE_CLIENT_SECRET ?? "",
    };
  }
  if (env.APPLE_CLIENT_ID) {
    socialProviders.apple = {
      clientId: env.APPLE_CLIENT_ID,
      clientSecret: env.APPLE_CLIENT_SECRET ?? "",
      appBundleIdentifier: env.APPLE_APP_BUNDLE_IDENTIFIER,
    };
  }
  return betterAuth({
    database: env.DB,
    secret: env.BETTER_AUTH_SECRET,
    baseURL: env.BETTER_AUTH_URL,
    basePath: "/api/auth",
    socialProviders,
    // anonymous() is always registered so the schema is stable; the Worker
    // refuses /sign-in/anonymous unless ALLOW_GUESTS is "true".
    plugins: [bearer(), anonymous({ emailDomainName: "guest.watchparty.app" })],
    session: {
      expiresIn: 60 * 60 * 24 * 30,
      updateAge: 60 * 60 * 24,
    },
  });
}

export type Auth = ReturnType<typeof createAuth>;
