import { applyD1Migrations, type D1Migration } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { expect, it } from "vitest";

// These bindings exist only in vitest.config.ts, never in the deployed Worker.
const { UPGRADE_DB: db, TEST_MIGRATIONS } = env as typeof env & {
  UPGRADE_DB: D1Database;
  TEST_MIGRATIONS: D1Migration[];
};

const legacyTables = [
  "user", "socket_ticket", "friendship", "presence", "device_token",
  "invite_log", "push_throttle", "voice_session_log",
] as const;

async function legacyRows() {
  return Promise.all(legacyTables.map(async (table) => {
    // Table names are a fixed test-owned allowlist, not external input.
    const { results } = await db.prepare(`SELECT * FROM ${table} ORDER BY rowid`).all();
    return { table, rows: results };
  }));
}

async function rooms() {
  return (await db.prepare(
    "SELECT id, host_user_id, title, created_at, ended_at FROM party ORDER BY id",
  ).all()).results;
}

it("upgrades a populated 0001–0006 D1 database without losing rows or weakening creation keys", async () => {
  // Keep this rehearsal scoped to the creation-key upgrade as later SQL lands.
  const migrations = TEST_MIGRATIONS.slice(0, 7);
  expect(migrations.map(({ name }) => name)).toEqual([
    "0001_user.sql", "0002_party.sql", "0003_socket_ticket.sql", "0004_friends.sql",
    "0005_push.sql", "0006_voice_session_log.sql", "0007_party_creation_key.sql",
  ]);
  await applyD1Migrations(db, migrations.slice(0, 6));
  const columns = await db.prepare("PRAGMA table_info(party)").all<{ name: string }>();
  expect(columns.results.map(({ name }) => name)).not.toContain("creation_key");
  expect(columns.results.map(({ name }) => name)).not.toContain("creation_options");

  await db.batch([
    db.prepare(`INSERT INTO user (id, name, image, provider, created_at, updated_at, friend_code)
      VALUES (?, ?, ?, ?, ?, ?, ?), (?, ?, ?, ?, ?, ?, ?)`)
      .bind("alice", "Alice", "https://example.com/alice.png", "google.com", 100, 101, "ALICE001",
        "bob", "Bob", null, "anonymous", 102, 103, "BOB00001"),
    // Multiple rooms for the same owner must survive building the unique index.
    db.prepare(`INSERT INTO party (id, host_user_id, title, created_at, ended_at)
      VALUES (?, ?, ?, ?, ?), (?, ?, ?, ?, ?), (?, ?, ?, ?, ?)`)
      .bind("LEGACY01", "alice", "Movie night", 110, null,
        "LEGACY02", "alice", "Finished show", 111, 120,
        "LEGACY03", "bob", "Bob's room", 112, null),
    db.prepare("INSERT INTO socket_ticket VALUES (?, ?, ?, ?)")
      .bind("legacy-ticket", "alice", "LEGACY01", 500),
    db.prepare("INSERT INTO friendship VALUES (?, ?, ?, ?, ?, ?)")
      .bind("alice", "bob", "accepted", "alice", 121, 122),
    db.prepare("INSERT INTO presence VALUES (?, ?, ?, ?)")
      .bind("alice", "LEGACY01", 123, 124),
    db.prepare("INSERT INTO device_token VALUES (?, ?, ?, ?)")
      .bind("disposable-device", "bob", "android", 125),
    db.prepare("INSERT INTO invite_log VALUES (?, ?, ?, ?)")
      .bind("alice", "bob", "LEGACY01", 126),
    db.prepare("INSERT INTO push_throttle VALUES (?, ?, ?)")
      .bind("alice", "party_start", 127),
    db.prepare("INSERT INTO voice_session_log VALUES (?, ?, ?)")
      .bind(1, "alice", 128),
  ]);
  const before = await legacyRows();
  const beforeRooms = await rooms();
  expect(beforeRooms).toHaveLength(3);

  await applyD1Migrations(db, migrations);
  expect(await legacyRows()).toEqual(before);
  expect(await rooms()).toEqual(beforeRooms);
  expect((await db.prepare(
    "SELECT creation_key, creation_options FROM party ORDER BY id",
  ).all()).results).toEqual(Array.from({ length: 3 }, () => ({
    creation_key: null, creation_options: null,
  })));

  // Old clients may keep creating independent rooms after the upgrade.
  for (const id of ["UNKEYED1", "UNKEYED2"]) {
    await db.prepare("INSERT INTO party (id, host_user_id, title, created_at) VALUES (?, ?, ?, ?)")
      .bind(id, "alice", "Old client", 130).run();
  }
  const key = "disposable-creation-key";
  const options = JSON.stringify(["netflix", true, false]);
  const insertKeyed = (id: string, owner: string, requestKey = key) => db.prepare(
    `INSERT INTO party (id, host_user_id, title, created_at, creation_key, creation_options)
     VALUES (?, ?, ?, ?, ?, ?)`,
  ).bind(id, owner, "Retry settings", 140, requestKey, options).run();
  await insertKeyed("KEYED001", "alice");
  await expect(insertKeyed("REJECT01", "alice")).rejects.toThrow(/UNIQUE constraint failed/);
  await insertKeyed("KEYED002", "bob");
  await insertKeyed("KEYED003", "alice", "another-disposable-key");

  // Re-running the migration helper must skip applied SQL and keep constraints intact.
  await applyD1Migrations(db, migrations);
  expect((await db.prepare("SELECT name FROM d1_migrations ORDER BY id").all()).results)
    .toEqual(migrations.map(({ name }) => ({ name })));
  await expect(insertKeyed("REJECT02", "alice")).rejects.toThrow(/UNIQUE constraint failed/);
  await expect(db.prepare("UPDATE party SET creation_key = ? WHERE id = ?")
    .bind(key, "UNKEYED1").run()).rejects.toThrow(/UNIQUE constraint failed/);
  expect(await db.prepare("SELECT id FROM party WHERE id IN (?, ?)")
    .bind("REJECT01", "REJECT02").all()).toMatchObject({ results: [] });
  expect((await db.prepare(
    "SELECT id, host_user_id, creation_key, creation_options FROM party WHERE creation_key IS NOT NULL ORDER BY id",
  ).all()).results).toEqual([
    { id: "KEYED001", host_user_id: "alice", creation_key: key, creation_options: options },
    { id: "KEYED002", host_user_id: "bob", creation_key: key, creation_options: options },
    { id: "KEYED003", host_user_id: "alice", creation_key: "another-disposable-key", creation_options: options },
  ]);
  expect(await legacyRows()).toEqual(before);
  expect((await rooms()).filter((row) => String(row.id).startsWith("LEGACY"))).toEqual(beforeRooms);
  expect((await db.prepare("SELECT id FROM party WHERE creation_key IS NULL ORDER BY id").all()).results)
    .toEqual(["LEGACY01", "LEGACY02", "LEGACY03", "UNKEYED1", "UNKEYED2"].map((id) => ({ id })));
});
