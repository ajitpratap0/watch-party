import { expect, it } from "vitest";
import { Sfu } from "../src/sfu";

const config = { appId: "test-app", token: "test-app-token", turnKeyId: "test-turn-key", turnToken: "test-turn-token" };
const stun = [{ urls: ["stun:stun.cloudflare.com:3478", "stun:stun.cloudflare.com:53"] }];
const relay = { urls: ["turn:turn.cloudflare.com:3478?transport=udp", "turns:turn.cloudflare.com:5349?transport=tcp"], username: "test-user", credential: "test-credential" };

it("does not request TURN when either credential setting is absent", async () => {
  for (const partial of [{ turnKeyId: undefined }, { turnToken: undefined }]) {
    let calls = 0;
    const sfu = new Sfu({ ...config, ...partial }, async () => { calls++; throw new Error("unexpected request"); });
    expect(await sfu.iceServers()).toEqual(stun);
    expect(calls).toBe(0);
  }
});

it("falls back to STUN after a rejected TURN fetch with no retry", async () => {
  let calls = 0;
  const sfu = new Sfu(config, async () => { calls++; throw new Error("private connection diagnostics"); });
  expect(await sfu.iceServers()).toEqual(stun);
  expect(calls).toBe(1);
});

it("falls back after an interrupted response stream", async () => {
  const sfu = new Sfu(config, async () => new Response(new ReadableStream({
    start(controller) { controller.error(new Error("private stream diagnostics")); },
  })));
  expect(await sfu.iceServers()).toEqual(stun);
});

it("cancels a failed HTTP response and uses STUN", async () => {
  let cancelled = false;
  const sfu = new Sfu(config, async () => new Response(new ReadableStream({ cancel() { cancelled = true; } }), { status: 503 }));
  expect(await sfu.iceServers()).toEqual(stun);
  expect(cancelled).toBe(true);
});

for (const value of ["{malformed", "null", '[]', 'true', '{}', '{"iceServers":null}', '{"iceServers":42}']) {
  it(`uses STUN for an invalid TURN response ${value}`, async () => {
    const sfu = new Sfu(config, async () => new Response(value));
    expect(await sfu.iceServers()).toEqual(stun);
  });
}

for (const entry of [
  null, {}, { urls: [] }, { urls: ["turn:relay.test", 42] },
  { urls: "https://relay.test", username: "u", credential: "c" },
  { urls: "turn:", username: "u", credential: "c" },
  { urls: "turn:relay.test/path", username: "u", credential: "c" },
  { urls: "turn:relay.test:99999", username: "u", credential: "c" },
  { urls: "turn:relay.test", username: "", credential: "c" },
  { urls: "turn:relay.test", username: "u", credential: 42 },
  { urls: "turn:relay.test", credential: "c" },
  { urls: "stun:relay.test", username: 42 },
]) {
  it(`uses STUN when a supplied ICE entry has invalid fields ${JSON.stringify(entry)}`, async () => {
    const sfu = new Sfu(config, async () => Response.json({ iceServers: [entry] }));
    expect(await sfu.iceServers()).toEqual(stun);
  });
}

for (const entry of [relay, { ...relay, urls: "turn:relay.test:3478?transport=tcp" }, { urls: "stun:stun.cloudflare.com:3478" }, { ...relay, urls: "turn:[2001:db8::1]:3478" }]) {
  for (const single of [true, false]) {
    it(`retains valid ${single ? "single" : "array"} ICE configuration ${JSON.stringify(entry.urls)}`, async () => {
      let calls = 0;
      const sfu = new Sfu(config, async (input, init) => {
        calls++;
        expect(String(input)).toBe("https://rtc.live.cloudflare.com/v1/turn/keys/test-turn-key/credentials/generate-ice-servers");
        expect(init?.method).toBe("POST");
        expect(new Headers(init?.headers).get("authorization")).toBe("Bearer test-turn-token");
        expect(JSON.parse(String(init?.body))).toEqual({ ttl: 6 * 3600 });
        return Response.json({ iceServers: single ? entry : [entry] });
      });
      expect(await sfu.iceServers()).toEqual([...stun, entry]);
      expect(calls).toBe(1);
    });
  }
}

it("rejects the response as a whole if one entry could break peer creation", async () => {
  const sfu = new Sfu(config, async () => Response.json({ iceServers: [relay, { urls: 42 }] }));
  expect(await sfu.iceServers()).toEqual(stun);
});

it("retains each entry in a valid Cloudflare mixed STUN and TURN array", async () => {
  const servers = [{ urls: "stun:stun.cloudflare.com:3478" }, relay];
  const sfu = new Sfu(config, async () => Response.json({ iceServers: servers }));
  expect(await sfu.iceServers()).toEqual([...stun, ...servers]);
});

it("a failure to cancel the rejected response still permits STUN", async () => {
  const sfu = new Sfu(config, async () => new Response(new ReadableStream({
    cancel() { throw new Error("private cancellation error"); },
  }), { status: 503 }));
  expect(await sfu.iceServers()).toEqual(stun);
});

for (const url of [42, "turn:other.test", null]) {
  for (const single of [true, false]) {
    it(`drops legacy url and unknown provider fields from a ${single ? "single" : "array"} reply (${url})`, async () => {
      const supplied = { ...relay, url, diagnostics: "private provider text", metadata: { ignored: true } };
      const sfu = new Sfu(config, async () => Response.json({ iceServers: single ? supplied : [supplied] }));
      expect(await sfu.iceServers()).toEqual([...stun, relay]);
    });
  }
}

it("omits unset username and credential fields from a sanitized STUN entry", async () => {
  const entry = { urls: "stun:stun.cloudflare.com:3478" };
  const sfu = new Sfu(config, async () => Response.json({ iceServers: { ...entry, url: 42, trace: "provider info" } }));
  const servers = await sfu.iceServers();
  expect(servers).toEqual([...stun, entry]);
  expect(Object.keys(servers[1] as object)).toEqual(["urls"]);
});

for (const urls of ["turn:relay.test\\path", "turn:relay.test\\@other.test", "turn:@relay.test", "turn:relay.test:", "turn:relay%2etest", "turn:relay.test/path"]) {
  it(`uses STUN instead of normalizing malformed ICE authority ${urls}`, async () => {
    const sfu = new Sfu(config, async () => Response.json({ iceServers: { ...relay, urls } }));
    expect(await sfu.iceServers()).toEqual(stun);
  });
}
