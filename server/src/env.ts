// Bindings and vars come from `wrangler types` (worker-configuration.d.ts).
export type Env = Cloudflare.Env & {
  /** Firebase project id; ID tokens must be issued for it. */
  FIREBASE_PROJECT_ID: string;
  /** Set (e.g. "127.0.0.1:9099") only in local dev / CI to accept Auth emulator tokens on localhost. */
  FIREBASE_AUTH_EMULATOR_HOST?: string;
  /** Optional override (ms) of how long a disconnected host keeps the role. Tests set "0". */
  HOST_GRACE_MS?: string;
};
