// Bindings and vars come from `wrangler types` (worker-configuration.d.ts).
export type Env = Cloudflare.Env & {
  /** Firebase project id; ID tokens must be issued for it. */
  FIREBASE_PROJECT_ID: string;
  /** Set (e.g. "127.0.0.1:9099") only in local dev / CI to accept Auth emulator tokens on localhost. */
  FIREBASE_AUTH_EMULATOR_HOST?: string;
  /** Optional override (ms) of how long a disconnected host keeps the role. Tests set "0". */
  HOST_GRACE_MS?: string;
  /** Set "false" to disable Netflix shared signals and extended countdowns. */
  WATCH_TOGETHER?: string;
  /** Cloudflare Realtime SFU app; voice is off (503) until both are set. The token is a secret. */
  REALTIME_APP_ID?: string;
  REALTIME_APP_TOKEN?: string;
  /** Override the SFU API base (tests). */
  REALTIME_API_BASE?: string;
  /** Optional Cloudflare TURN key for clients behind strict NATs. The token is a secret. */
  REALTIME_TURN_KEY_ID?: string;
  REALTIME_TURN_TOKEN?: string;
  /** Set to "true" on the Android beta Worker only. Omit in production. */
  WP_ANDROID_BETA?: string;
  /** Android beta signing cert SHA-256 fingerprints. Never fall back to production. */
  ANDROID_BETA_CERT_SHA256?: string;
  /** Production Android signing cert SHA-256 fingerprints (comma-separated) for assetlinks.json. */
  ANDROID_CERT_SHA256?: string;
  /** Name shown as the owner of /privacy, /terms and /child-safety. The pages answer 503 until this and SUPPORT_EMAIL are set. */
  POLICY_PUBLISHER?: string;
  /** Public contact address on the policy pages and /delete-account. */
  SUPPORT_EMAIL?: string;
  /** Apple developer team id for apple-app-site-association. */
  APPLE_TEAM_ID?: string;
  /**
   * Firebase service account JSON (secret) for FCM push. Unset: every push is
   * a silent no-op (logged once) and the rest of the API works as before.
   */
  FCM_SERVICE_ACCOUNT?: string;
  /** Sentry client address for unexpected server errors (src/report.ts). It can only submit reports. Unset: nothing is sent. */
  SENTRY_DSN?: string;
  /** "true" pushes "<friend> started a watch party" to the host's friends (throttled). */
  NOTIFY_FRIENDS_ON_START?: string;
};
