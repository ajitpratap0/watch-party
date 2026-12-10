import path from "node:path";
import { cloudflareTest, readD1Migrations } from "@cloudflare/vitest-plugin";
import { defineConfig } from "vitest/config";

export default defineConfig(async () => {
  const migrations = await readD1Migrations(path.join(import.meta.dirname, "migrations"));
  return {
    plugins: [
      cloudflareTest({
        remoteBindings: false,
        wrangler: { configPath: "./wrangler.jsonc" },
        miniflare: {
          bindings: {
            TEST_MIGRATIONS: migrations,
            FIREBASE_PROJECT_ID: "demo-watch-party",
            FIREBASE_AUTH_EMULATOR_HOST: "127.0.0.1:9099",
            // Hand the host role over at once so succession tests don't wait.
            HOST_GRACE_MS: "0",
            // Voice tests stub the Realtime API with a fetch spy; these are not real.
            CF_REALTIME_APP_ID: "test-app",
            CF_REALTIME_APP_SECRET: "test-secret",
            // Invite link tests: a made-up cert (hex without colons, normalised) and team id.
            ANDROID_CERT_SHA256: `${"ab".repeat(32)}, not-a-cert`,
            APPLE_TEAM_ID: "ABCDE12345",
          },
        },
      }),
    ],
    test: { setupFiles: ["./test/apply-migrations.ts"] },
  };
});
