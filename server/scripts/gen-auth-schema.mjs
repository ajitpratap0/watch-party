// Prints the SQL Better Auth needs, for a D1 migration.
// Usage: node scripts/gen-auth-schema.mjs > migrations/0001_auth.sql
import { DatabaseSync } from "node:sqlite";
import { getMigrations } from "better-auth/db/migration";
import { anonymous, bearer } from "better-auth/plugins";

const db = new DatabaseSync(":memory:");
const { compileMigrations } = await getMigrations({
  database: db,
  secret: "x".repeat(32),
  plugins: [bearer(), anonymous()],
});
process.stdout.write(await compileMigrations());
