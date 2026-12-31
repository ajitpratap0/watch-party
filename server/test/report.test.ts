import { env } from "cloudflare:workers";
import { createExecutionContext, runInDurableObject, waitOnExecutionContext } from "cloudflare:test";
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import type { Env } from "../src/env";
import worker from "../src/index";
import type { PartyRoom } from "../src/party";
import { report } from "../src/report";
import { api, BASE, emulatorToken, join } from "./helpers";

const DSN = "https://key@o1.ingest.de.sentry.io/2";
const realFetch = globalThis.fetch;
let sent: { url: string; body: string }[];
let clock = Date.now();

beforeEach(() => {
  sent = [];
  clock += 120_000; // Past the repeat limit of the previous test.
  vi.spyOn(Date, "now").mockImplementation(() => clock);
  vi.stubGlobal("fetch", async (input: RequestInfo | URL, init?: RequestInit) => {
    if (!String(input).includes("sentry.io")) return realFetch(input as RequestInfo, init);
    sent.push({ url: String(input), body: typeof init?.body === "string" ? init.body : new TextDecoder().decode(init?.body as Uint8Array) });
    return new Response("{}");
  });
});
afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

const eventIn = (body: string) => JSON.parse(body.split("\n")[2]);

async function reported(error: unknown, dsn: string | undefined = DSN) {
  const ctx = createExecutionContext();
  report({ SENTRY_DSN: dsn, WP_ANDROID_BETA: undefined }, ctx, "test", error);
  await waitOnExecutionContext(ctx);
}

it("sends the type, place and code locations, never the message", async () => {
  await reported(new TypeError("Unexpected token in\n    at Asha said hello (room ABCD2345)"));
  expect(sent).toHaveLength(1);
  const { exception, tags, environment } = eventIn(sent[0].body);
  expect(tags).toEqual({ where: "test" });
  expect(environment).toBe("production");
  expect(exception.values[0].type).toBe("TypeError");
  expect(exception.values[0].stacktrace.frames.length).toBeGreaterThan(0);
  expect(sent[0].body).not.toMatch(/Asha|hello|ABCD2345|Unexpected/);
});

it("keeps D1's own error text, which holds no values", async () => {
  await reported(new Error("D1_ERROR: no such column: nickname"));
  expect(eventIn(sent[0].body).exception.values[0].value).toBe("D1_ERROR: no such column: nickname");
});

it("sends nothing without a client address", async () => {
  await reported(new Error("x"), "");
  expect(sent).toHaveLength(0);
});

it("sends a repeated error once a minute", async () => {
  for (let i = 0; i < 5; i++) await reported(new Error("x"));
  expect(sent).toHaveLength(1);
  clock += 60_000;
  await reported(new Error("x"));
  expect(sent).toHaveLength(2);
});

it("names a failed request by its route, not its address", async () => {
  const broken = { ...env, SENTRY_DSN: DSN, DB: { prepare: () => { throw new Error("Asha"); } } } as unknown as Env;
  const ctx = createExecutionContext();
  const req = new Request(`${BASE}/api/parties/ABCD2345`, { headers: { authorization: `Bearer ${emulatorToken("asha-uid")}` } });
  const res = await worker.fetch(req, broken, ctx);
  await waitOnExecutionContext(ctx);
  expect(res.status).toBe(500);
  expect(await res.text()).toBe("Internal Server Error");
  expect(eventIn(sent[0].body).tags.where).toMatch(/^GET \/api\/parties\//);
  expect(sent[0].body).not.toMatch(/ABCD2345|asha/i);
});

it("reports a failed room event and still lets it fail", async () => {
  const token = emulatorToken("report-host", { name: "Asha" });
  const { id } = await (await api("/api/parties", token, { method: "POST", body: "{}" })).json<{ id: string }>();
  const { ws, next } = await join(id, token);
  await next("welcome");
  await runInDurableObject(env.PartyRoom.get(env.PartyRoom.idFromName(id)), async (room: PartyRoom) => {
    const inner = room as any;
    const original = inner.env;
    inner.env = { ...original, SENTRY_DSN: DSN };
    inner.onAlarm = async () => { throw new RangeError(`Asha in ${id}`); };
    inner.reportErrors();
    await expect(inner.onAlarm()).rejects.toThrow(RangeError);
    await vi.waitFor(() => expect(sent).toHaveLength(1));
    inner.env = original;
  });
  expect(eventIn(sent[0].body).tags.where).toBe("room onAlarm");
  expect(sent[0].body).not.toMatch(new RegExp(`Asha|${id}`));
  ws.close();
});
