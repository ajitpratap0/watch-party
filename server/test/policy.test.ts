import { createExecutionContext, waitOnExecutionContext } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import type { Env } from "../src/env";
import worker from "../src/index";
import { policyOwner } from "../src/policy";

const OWNER = { POLICY_PUBLISHER: "A & B <Studio>", SUPPORT_EMAIL: "help@example.com" };
const PATHS = ["/privacy", "/terms", "/child-safety"];

async function get(path: string, overrides: Partial<Env> = {}) {
  const ctx = createExecutionContext();
  const res = await worker.fetch(new Request(`https://watch-party.example${path}`), { ...env, ...overrides }, ctx);
  await waitOnExecutionContext(ctx);
  return res;
}

describe("policy pages", () => {
  it("stay unpublished until a publisher and a valid contact address are set", async () => {
    for (const path of PATHS) {
      for (const partial of [{}, { POLICY_PUBLISHER: "Studio" }, { ...OWNER, SUPPORT_EMAIL: "not-an-address" }]) {
        const res = await get(path, partial);
        expect(res.status).toBe(503);
        expect(res.headers.get("cache-control")).toBe("no-store");
      }
    }
    expect(policyOwner({ POLICY_PUBLISHER: " ", SUPPORT_EMAIL: "help@example.com" })).toBeUndefined();
  });

  it("name the publisher and contact on every page without a sign-in, and escape them", async () => {
    for (const path of PATHS) {
      const res = await get(path, OWNER);
      expect(res.status).toBe(200);
      expect(res.headers.get("content-type")).toContain("text/html");
      const html = await res.text();
      expect(html).toContain("A &amp; B &lt;Studio&gt;");
      expect(html).not.toContain("<Studio>");
      expect(html).toContain("mailto:help@example.com");
      expect(html).toContain("Yapcorn");
    }
  });

  it("carry the statements Google Play and YouTube ask for", async () => {
    const [privacy, terms, safety] = await Promise.all(PATHS.map(async (p) => (await get(p, OWNER)).text()));
    expect(privacy).toContain("https://policies.google.com/privacy");
    expect(privacy).toContain("Not recorded");
    expect(privacy).toContain("Notification access");
    expect(privacy).toContain("Functional Software, Inc.");
    expect(privacy).toContain("We do not read your notifications");
    expect(terms).toContain("https://www.youtube.com/t/terms");
    expect(terms).toContain("not affiliated with or endorsed by");
    expect(safety).toContain("Child safety contact");
  });
});
