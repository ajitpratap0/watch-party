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
          // A disposable legacy-schema database, deliberately excluded from setup migrations.
          d1Databases: { UPGRADE_DB: "migration-upgrade-test" },
          bindings: {
            TEST_MIGRATIONS: migrations,
            FIREBASE_PROJECT_ID: "demo-watch-party",
            FIREBASE_AUTH_EMULATOR_HOST: "127.0.0.1:9099",
            // Hand the host role over at once so succession tests don't wait.
            HOST_GRACE_MS: "0",
            REALTIME_APP_ID: "test-app",
            REALTIME_APP_TOKEN: "test-token",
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
