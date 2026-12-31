import { env } from "cloudflare:workers";
import { createExecutionContext, createScheduledController, runInDurableObject } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { APP_NAME } from "../src/links";
import { accountPages, dailyCleanup, eraseAccount } from "../src/account";
import worker from "../src/index";
import { KEPT_AFTER_DELETION, policy } from "../src/policy";
import type { PartyRoom } from "../src/party";
import { api, emulatorToken, join, openSocket, ticketFor } from "./helpers";

type Joined = Awaited<ReturnType<typeof join>>;
let n = 0;
/** Fresh ids per test, because the database is shared. */
let [host, bob, eve] = ["", "", ""];
const token = (id: string) => emulatorToken(id, { name: `Name ${id}` });
const post = (path: string, id: string, body: unknown = {}) => api(path, token(id), { method: "POST", body: JSON.stringify(body) });
const block = (by: string, id: string, body: unknown = {}) => api(`/api/blocks/${id}`, token(by), { method: "PUT", body: JSON.stringify(body) });
const count = async (sql: string, ...args: unknown[]) => (await env.DB.prepare(`SELECT COUNT(*) AS n FROM ${sql}`).bind(...args).first<{ n: number }>())!.n;
const stub = (code: string) => env.PartyRoom.get(env.PartyRoom.idFromName(code));

async function newParty(id: string) {
  const res = await post("/api/parties", id);
  return (await res.json<{ id: string }>()).id;
}
async function enter(code: string, id: string) {
  const socket = await join(code, token(id));
  const closed = new Promise<number>((resolve) => socket.ws.addEventListener("close", (e) => resolve(e.code)));
  return { ...socket, closed, welcome: await socket.next("welcome") };
}
/** Skip membership updates until one has exactly these people. */
async function membersBecome(s: Joined, ids: string[]) {
  for (;;) {
    const m = await s.next("members");
    if (m.members.map((x) => x.id).join() === ids.join()) return m;
  }
}
async function makeFriends(a: string, b: string) {
  const { friendCode } = await (await api("/api/me", token(b))).json<{ friendCode: string }>();
  await post("/api/friends", a, { code: friendCode });
  expect((await post(`/api/friends/${a}/accept`, b)).status).toBe(200);
  return friendCode;
}

beforeEach(async () => {
  n++;
  [host, bob, eve] = ["host", "bob", "eve"].map((x) => `${x}-${n}`);
  for (const id of [host, bob, eve]) await api("/api/me", token(id));
});

describe("remove from room", () => {
  it("disconnects every device, tells the room, and keeps the person out", async () => {
    const code = await newParty(host);
    const h = await enter(code, host);
    const b1 = await enter(code, bob);
    const b2 = await enter(code, bob);
    expect(b1.welcome.creator).toBe(host);
    const waiting = await ticketFor(code, token(bob));
    expect((await post(`/api/parties/${code}/remove`, host, { userId: bob })).status).toBe(204);
    for (const b of [b1, b2]) {
      expect((await b.next("err")).code).toBe("removed");
      expect(await b.closed).toBe(4003);
    }
    await membersBecome(h, [host]);
    // A ticket issued earlier and a new one are both useless.
    for (const ticket of [waiting, await ticketFor(code, token(bob))]) {
      const ws = (await openSocket(code, `ticket=${ticket}`)).webSocket!;
      const code_ = new Promise<number>((resolve) => ws.addEventListener("close", (e) => resolve(e.code)));
      ws.accept();
      expect(await code_).toBe(4003);
    }
    h.ws.close();
  });

  it("lets only the creator or a present host remove people, never the creator", async () => {
    const code = await newParty(host);
    const h = await enter(code, host);
    const b = await enter(code, bob);
    const e = await enter(code, eve);
    const remove = async (by: string, userId: unknown) => (await post(`/api/parties/${code}/remove`, by, { userId })).status;
    expect(await remove(bob, eve)).toBe(403);
    expect(await remove(host, host)).toBe(403);
    expect(await remove(host, 7)).toBe(400);
    h.send({ t: "host", to: bob });
    while ((await b.next("members")).host !== bob);
    expect(await remove(bob, host)).toBe(403);
    expect(await remove(bob, eve)).toBe(204);
    expect(await e.closed).toBe(4003);
    // The creator keeps the power after passing the remote, and takes it back.
    expect(await remove(host, bob)).toBe(204);
    expect(await b.closed).toBe(4003);
    while ((await h.next("members")).host !== host);
    h.ws.close();
  });

  it("stops the removed person's voice sessions at the media service", async () => {
    const code = await newParty(host);
    const h = await enter(code, host);
    const b = await enter(code, bob);
    const calls: string[] = [];
    await runInDurableObject(stub(code), async (room: PartyRoom, state) => {
      await state.storage.put({ "sfu:bobs": bob, "sfu:hosts": host });
      (room as any).sfuFetch = async (url: string, init: RequestInit) => {
        calls.push(`${init.method} ${url.split("/sessions/")[1]} ${init.body ?? ""}`.trim());
        return Response.json(init.method === "GET" ? { tracks: [{ mid: "0" }, { mid: "1" }] } : {});
      };
    });
    b.send({ t: "voice", sessionId: "bobs", track: "mic", muted: false });
    while (!(await h.next("voice")).peers.length);
    await post(`/api/parties/${code}/remove`, host, { userId: bob });
    expect((await h.next("voice")).peers).toEqual([]);
    await expect.poll(() => calls).toEqual(["GET bobs", 'PUT bobs/tracks/close {"tracks":[{"mid":"0"},{"mid":"1"}],"force":true}']);
    const owners = await runInDurableObject(stub(code), async (_, state) => [...(await state.storage.list({ prefix: "sfu:" })).keys()]);
    expect(owners).toEqual(["sfu:hosts"]);
    h.ws.close();
  });

  it("stops waiting for the ad on a removed person's phone", async () => {
    const code = await newParty(host);
    const h = await enter(code, host);
    const b = await enter(code, bob);
    h.send({ t: "ctl", op: "load", mediaId: "dQw4w9WgXcQ" });
    h.send({ t: "ctl", op: "play" });
    let state = (await b.next("state")).state;
    while (!state.playing) state = (await b.next("state")).state;
    b.send({ t: "hold", on: true, version: state.version });
    while ((await h.next("state")).state.version <= state.version);
    await post(`/api/parties/${code}/remove`, host, { userId: bob });
    expect((await h.next("state")).state.playing).toBe(true);
    h.ws.close();
  });
});

describe("end room", () => {
  it("stops everyone's voice at the media service, people in the call first", async () => {
    const code = await newParty(host);
    const h = await enter(code, host);
    const b = await enter(code, bob);
    const calls: string[] = [];
    await runInDurableObject(stub(code), async (room: PartyRoom, state) => {
      const old = Object.fromEntries(Array.from({ length: 25 }, (_, i) => [`sfu:a${i}`, bob]));
      await state.storage.put({ ...old, "sfu:bobs": bob });
      (room as any).sfuFetch = async (url: string, init: RequestInit) => {
        calls.push(`${init.method} ${url.split("/sessions/")[1]}`);
        return Response.json(init.method === "GET" ? { tracks: [{ mid: "0" }] } : {});
      };
    });
    b.send({ t: "voice", sessionId: "bobs", track: "mic", muted: false });
    while (!(await h.next("voice")).peers.length);
    expect((await post(`/api/parties/${code}/end`, host)).status).toBe(204);
    await expect.poll(() => calls.filter((c) => c.startsWith("PUT"))).toHaveLength(26);
    expect(calls[0]).toBe("GET bobs");
  });

  it("closes the room for everyone, for good, and wipes its state", async () => {
    const code = await newParty(host);
    const h = await enter(code, host);
    const b = await enter(code, bob);
    h.send({ t: "ctl", op: "load", mediaId: "dQw4w9WgXcQ" });
    await b.next("state");
    const waiting = await ticketFor(code, token(bob));
    expect((await post(`/api/parties/${code}/end`, bob)).status).toBe(403);
    expect((await post(`/api/parties/${code}/end`, host)).status).toBe(204);
    for (const s of [h, b]) {
      expect((await s.next("err")).code).toBe("party_ended");
      expect(await s.closed).toBe(4004);
    }
    const late = (await openSocket(code, `ticket=${waiting}`)).webSocket;
    if (late) {
      const closed = new Promise<number>((resolve) => late.addEventListener("close", (e) => resolve(e.code)));
      late.accept();
      expect(await closed).toBe(4004);
    }
    expect((await api(`/api/parties/${code}`, token(bob))).status).toBe(410);
    expect((await post(`/api/parties/${code}/ticket`, host)).status).toBe(410);
    expect((await post(`/api/parties/${code}/end`, host)).status).toBe(204);
    expect((await post(`/api/parties/${code}/remove`, host, { userId: bob })).status).toBe(410);
    const kept = await runInDurableObject(stub(code), async (_, state) => [...(await state.storage.list()).keys()]);
    expect(kept.filter((k) => !k.startsWith("__"))).toEqual(["ended"]);
    await expect.poll(() => count("presence WHERE party_id = ?", code)).toBe(0);
  });
});

describe("blocks", () => {
  it("ends the friendship and hides the blocker from the blocked person", async () => {
    const bobCode = await makeFriends(host, bob);
    const { friendCode } = await (await api("/api/me", token(host))).json<{ friendCode: string }>();
    expect((await block(host, bob)).status).toBe(201);
    expect((await block(host, bob)).status).toBe(200);
    expect(await count("friendship WHERE user_a = ?1 OR user_b = ?1", bob)).toBe(0);
    expect((await post("/api/friends", bob, { code: friendCode })).status).toBe(404);
    expect((await post("/api/friends", host, { code: bobCode })).status).toBe(409);
    expect(await (await api("/api/blocks", token(host))).json()).toEqual({ blocked: [{ id: bob, name: `Name ${bob}`, image: null }] });
    // The blocked person is not told.
    expect(await (await api("/api/blocks", token(bob))).json()).toEqual({ blocked: [] });
    expect((await api(`/api/blocks/${bob}`, token(host), { method: "DELETE" })).status).toBe(204);
    expect((await post("/api/friends", bob, { code: friendCode })).status).toBe(201);
  });

  it("turns the blocked person away from the blocker's rooms only", async () => {
    const code = await newParty(host);
    const other = await newParty(eve);
    const h = await enter(code, host);
    const b = await enter(code, bob);
    const waiting = await ticketFor(code, token(bob));
    await block(host, bob, { partyId: code });
    expect((await b.next("err")).code).toBe("unavailable");
    expect(await b.closed).toBe(4005);
    await membersBecome(h, [host]);
    expect((await openSocket(code, `ticket=${waiting}`)).status).toBe(401);
    expect((await api(`/api/parties/${code}`, token(bob))).status).toBe(404);
    expect((await post(`/api/parties/${code}/ticket`, bob)).status).toBe(404);
    expect((await post(`/api/parties/${other}/ticket`, bob)).status).toBe(201);
    // Unblocking lets them back in.
    await api(`/api/blocks/${bob}`, token(host), { method: "DELETE" });
    expect((await post(`/api/parties/${code}/ticket`, bob)).status).toBe(201);
    h.ws.close();
  });

  it("turns them away from every open room of the blocker, without naming one", async () => {
    const code = await newParty(host);
    const other = await newParty(eve);
    const h = await enter(code, host);
    const first = await enter(code, bob);
    await expect.poll(() => count("presence WHERE user_id = ? AND party_id = ?", bob, code)).toBe(1);
    // A second phone in another room takes over the one presence row.
    const second = await enter(other, bob);
    await expect.poll(() => count("presence WHERE user_id = ? AND party_id = ?", bob, other)).toBe(1);
    expect((await block(host, bob)).status).toBe(201);
    await membersBecome(h, [host]);
    expect(await first.closed).toBe(4005);
    second.send({ t: "ping", c: 1 });
    await second.next("pong");
    h.ws.close();
    second.ws.close();
  });

  it("does not disturb a room the blocker did not create", async () => {
    const code = await newParty(eve);
    const e = await enter(code, eve);
    const b = await enter(code, bob);
    await block(host, bob, { partyId: code });
    b.send({ t: "ping", c: 1 });
    await b.next("pong");
    e.ws.close();
    b.ws.close();
  });

  it("rejects yourself and unknown people", async () => {
    expect((await block(host, host)).status).toBe(404);
    expect((await block(host, "nobody")).status).toBe(404);
  });
});

describe("reports", () => {
  it("stores what was reported, and drops an unknown room", async () => {
    const code = await newParty(host);
    const res = await post("/api/reports", host, { userId: bob, reason: "hate", details: " rude ", message: "bad words", partyId: code });
    expect(res.status).toBe(201);
    await post("/api/reports", host, { userId: bob, reason: "child_safety", partyId: "NOPE" });
    const { results } = await env.DB.prepare("SELECT * FROM report WHERE reported_id = ? ORDER BY reason DESC").bind(bob).all();
    expect(results).toMatchObject([
      { reporter_id: host, reported_name: `Name ${bob}`, party_id: code, reason: "hate", details: "rude", message: "bad words" },
      { party_id: null, reason: "child_safety", details: null, message: null },
    ]);
  });

  it.each([
    [{ reason: "nope" }, 400],
    [{ reason: "spam", details: "x".repeat(1001) }, 400],
    [{ reason: "spam", message: 5 }, 400],
    [{ reason: "spam", userId: "nobody" }, 404],
  ])("rejects %o with %i", async (body, status) => {
    expect((await post("/api/reports", host, { userId: bob, ...body })).status).toBe(status);
  });

  it("limits reports per day", async () => {
    const send = async () => (await post("/api/reports", host, { userId: bob, reason: "spam" })).status;
    for (let i = 0; i < 20; i++) expect(await send()).toBe(201);
    expect(await send()).toBe(429);
  });

  it("removes reports after 180 days", async () => {
    await post("/api/reports", host, { userId: bob, reason: "spam" });
    await post("/api/reports", host, { userId: eve, reason: "spam" });
    await env.DB.prepare("UPDATE report SET created_at = ? WHERE reported_id = ?").bind(Date.now() - 181 * 86_400_000, bob).run();
    await worker.scheduled(createScheduledController(), env as any, createExecutionContext());
    expect(await count("report WHERE reported_id = ?", bob)).toBe(0);
    expect(await count("report WHERE reported_id = ?", eve)).toBe(1);
  });
});

describe("delete account", () => {
  const erase = (id: string) => api("/api/me", token(id), { method: "DELETE" });
  const daily = () => worker.scheduled(createScheduledController(), env as any, createExecutionContext());
  const roomKeys = (code: string) =>
    runInDurableObject(stub(code), async (_, state) => [...(await state.storage.list()).keys()].filter((k) => !k.startsWith("__")));
  /** What `/end` leaves behind when it stops between D1 and the room. */
  const halfEnd = (code: string) => env.DB.prepare("UPDATE party SET ended_at = 1 WHERE id = ?").bind(code).run();

  it("wipes a room whose ending had stopped half-way", async () => {
    const code = await newParty(host);
    const b = await enter(code, bob);
    await halfEnd(code);
    expect((await erase(host)).status).toBe(204);
    expect(await b.closed).toBe(4004);
    expect(await roomKeys(code)).toEqual(["ended"]);
  });

  it("keeps the rows of rooms it could not wipe, so a retry finds them", async () => {
    const codes = [await newParty(host), await newParty(host)].sort();
    await halfEnd(codes[1]);
    const broken = {
      ...env,
      PartyRoom: new Proxy(env.PartyRoom, {
        get(target, key) {
          if (key === "idFromName") return (name: string) => {
            if (name === codes[1]) throw new Error("room unavailable");
            return target.idFromName(name);
          };
          const value = Reflect.get(target, key);
          return typeof value === "function" ? value.bind(target) : value;
        },
      }),
    };
    await expect(eraseAccount(broken as any, host, 2)).rejects.toThrow("room unavailable");
    expect(await count("party WHERE host_user_id = ?", host)).toBe(2);
    expect(await eraseAccount(env as any, host, 2)).toBe(false);
    expect(await eraseAccount(env as any, host, 2)).toBe(true);
    for (const code of codes) expect(await roomKeys(code)).toEqual(["ended"]);
  });

  it("finishes a deletion that stopped or was asked for by email, once a day", async () => {
    const code = await newParty(host);
    const b = await enter(code, bob);
    const queue = (id: string, at: number) => env.DB.prepare("INSERT INTO deleted_account VALUES (?, ?)").bind(id, at).run();
    await queue(host, Date.now());
    // Eve signed in again after her request, so her new account stays.
    await queue(eve, Date.now() - 3_600_000);
    expect((await api("/api/me", token(host))).status).toBe(401);
    await daily();
    expect(await b.closed).toBe(4004);
    expect(await roomKeys(code)).toEqual(["ended"]);
    expect(await count("user WHERE id = ?", host)).toBe(0);
    expect(await count("user WHERE id = ?", eve)).toBe(1);
  });

  it("keeps the new profile of someone who signs in while the daily job runs", async () => {
    // Each came back at a different moment: before their turn, and during it.
    const queued = [host, bob];
    await newParty(host);
    await newParty(bob);
    for (const [i, id] of queued.entries()) {
      await env.DB.prepare("INSERT INTO deleted_account VALUES (?, ?)").bind(id, Date.now() + i).run();
    }
    const back = (id: string) => env.DB.prepare("UPDATE user SET updated_at = ? WHERE id = ?").bind(Date.now() + 60_000, id).run();
    let returned = false;
    const busy = {
      ...env,
      PartyRoom: new Proxy(env.PartyRoom, {
        get(target, key) {
          if (key === "get") return (id: DurableObjectId) => {
            const room = target.get(id);
            return new Proxy(room, {
              get(stub, method) {
                if (method === "end" && !returned) return async () => {
                  returned = true;
                  await back(host);
                  await back(bob);
                  return stub.end();
                };
                if (method === "then") return undefined;
                return (...args: unknown[]) => (stub as any)[method](...args);
              },
            });
          };
          const value = Reflect.get(target, key);
          return typeof value === "function" ? value.bind(target) : value;
        },
      }),
    };
    await dailyCleanup(busy as any);
    expect(returned).toBe(true);
    expect(await count("user WHERE id = ?", host)).toBe(1);
    expect(await count("user WHERE id = ?", bob)).toBe(1);
    expect(await count("party WHERE host_user_id = ?", bob)).toBe(1);
  });

  it("clears old invite and call logs every day, and keeps current ones", async () => {
    const now = Date.now();
    for (const at of [now, now - 2 * 3_600_000]) {
      await env.DB.prepare("INSERT INTO invite_log VALUES (?, ?, 'CODE', ?)").bind(host, bob, at).run();
      await env.DB.prepare("INSERT INTO voice_session_log (user_id, created_at) VALUES (?, ?)").bind(host, at).run();
    }
    await daily();
    expect(await count("invite_log WHERE sender_id = ?", host)).toBe(1);
    expect(await count("voice_session_log WHERE user_id = ?", host)).toBe(1);
  });

  it("removes every row about the person and ends their rooms", async () => {
    await makeFriends(host, bob);
    const code = await newParty(host);
    const b = await enter(code, bob);
    await block(eve, host);
    await api("/api/devices", token(host), { method: "PUT", body: JSON.stringify({ token: `device-token-${host}`, platform: "android" }) });
    await env.DB.prepare("INSERT INTO invite_log VALUES (?, ?, ?, ?)").bind(bob, host, code, Date.now()).run();
    await post("/api/reports", host, { userId: eve, reason: "spam" });
    await post("/api/reports", bob, { userId: host, reason: "spam" });
    const res = await erase(host);
    expect(res.status).toBe(204);
    expect(await b.closed).toBe(4004);

    // Check every column of every table, so a new table cannot be forgotten.
    const tables = await env.DB.prepare(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE '_cf_%' AND name NOT LIKE 'd1_%'",
    ).all<{ name: string }>();
    const found: string[] = [];
    for (const { name } of tables.results) {
      const { results } = await env.DB.prepare(`SELECT * FROM "${name}"`).all();
      for (const row of results) {
        for (const [column, value] of Object.entries(row)) if (String(value).includes(host)) found.push(`${name}.${column}`);
      }
    }
    // What the public page says is kept.
    expect(found.sort()).toEqual(["deleted_account.id", "report.reported_id", "report.reported_name"]);
    expect(await count("report WHERE reported_id = ? AND reporter_id IS NULL", eve)).toBe(1);
  });

  it("disconnects the person from someone else's room", async () => {
    const code = await newParty(host);
    const h = await enter(code, host);
    const b = await enter(code, bob);
    await expect.poll(() => count("presence WHERE user_id = ? AND party_id = ?", bob, code)).toBe(1);
    await erase(bob);
    expect(await b.closed).toBe(4005);
    await membersBecome(h, [host]);
    h.ws.close();
  });

  it("cannot be undone by an old sign-in, but a new one starts fresh", async () => {
    expect((await erase(bob)).status).toBe(204);
    expect((await api("/api/me", token(bob))).status).toBe(401);
    expect(await count("user WHERE id = ?", bob)).toBe(0);
    // A lost response can be retried.
    expect((await erase(bob)).status).toBe(204);
    const later = emulatorToken(bob, { name: "New Bob", auth_time: Math.floor(Date.now() / 1000) + 5 });
    expect(await (await api("/api/me", later)).json()).toMatchObject({ name: "New Bob" });
  });

  it("continues over several passes when there are many rooms", async () => {
    for (let i = 0; i < 3; i++) await newParty(host);
    expect(await eraseAccount(env as any, host, 2)).toBe(false);
    expect(await count("party WHERE host_user_id = ?", host)).toBe(1);
    expect(await eraseAccount(env as any, host, 2)).toBe(true);
    expect(await count("party WHERE host_user_id = ?", host)).toBe(0);
  });

  it("needs a signed-in caller", async () => {
    expect((await api("/api/me", undefined, { method: "DELETE" })).status).toBe(401);
  });

  it("explains deletion on a public page", async () => {
    const page = await (await api("/delete-account")).text();
    expect(page).toContain(`Delete your ${APP_NAME} account`);
    expect(page).not.toContain("mailto:");
    const privacy = await policy.request("/privacy", {}, { POLICY_PUBLISHER: "Studio", SUPPORT_EMAIL: "help@example.test" } as any);
    // Both pages must say the same about what is kept.
    for (const text of [page, await privacy.text()]) expect(text).toContain(KEPT_AFTER_DELETION);
    const configured = await accountPages.request("/delete-account", {}, { SUPPORT_EMAIL: "help@example.test" } as any);
    expect(await configured.text()).toContain('href="mailto:help@example.test?subject=');
  });
});
