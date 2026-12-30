import { SignJWT, createLocalJWKSet, exportJWK, generateKeyPair } from "jose";
import { beforeAll, describe, expect, it } from "vitest";
import { AuthError, verifyEmulatorIdToken, verifyFirebaseIdToken } from "../src/firebase";

const PROJECT = "demo-watch-party";
let keys: ReturnType<typeof createLocalJWKSet>;
let sign: (claims?: Record<string, unknown>, opts?: { kid?: string; iss?: string; aud?: string; exp?: number }) => Promise<string>;

beforeAll(async () => {
  const good = await generateKeyPair("RS256", { extractable: true });
  const rogue = await generateKeyPair("RS256", { extractable: true });
  keys = createLocalJWKSet({ keys: [{ ...(await exportJWK(good.publicKey)), kid: "k1", alg: "RS256" }] });
  sign = async (claims = {}, o = {}) => {
    const now = Math.floor(Date.now() / 1000);
    return new SignJWT({ auth_time: now, firebase: { sign_in_provider: "google.com" }, name: "Asha", ...claims })
      .setProtectedHeader({ alg: "RS256", kid: o.kid ?? "k1" })
      .setIssuer(o.iss ?? `https://securetoken.google.com/${PROJECT}`)
      .setAudience(o.aud ?? PROJECT)
      .setSubject("uid-1")
      .setIssuedAt(now)
      .setExpirationTime(o.exp ?? now + 3600)
      .sign(o.kid === "rogue" ? rogue.privateKey : good.privateKey);
  };
});

describe("verifyFirebaseIdToken", () => {
  it("accepts a valid token and maps the user", async () => {
    const u = await verifyFirebaseIdToken(await sign({ auth_time: 1_700_000_000 }), PROJECT, keys);
    expect(u).toEqual({ uid: "uid-1", name: "Asha", picture: null, email: null, provider: "google.com", authTime: 1_700_000_000_000 });
  });

  it.each([
    ["another project", { aud: "other" }],
    ["a different issuer", { iss: "https://evil.example" }],
    ["an expired token", { exp: Math.floor(Date.now() / 1000) - 120 }],
    ["an unknown signing key", { kid: "rogue" }],
  ])("rejects %s", async (_label, opts) => {
    await expect(verifyFirebaseIdToken(await sign({}, opts), PROJECT, keys)).rejects.toBeInstanceOf(AuthError);
  });

  it("rejects auth_time in the future", async () => {
    const t = await sign({ auth_time: Math.floor(Date.now() / 1000) + 3600 });
    await expect(verifyFirebaseIdToken(t, PROJECT, keys)).rejects.toBeInstanceOf(AuthError);
  });

  it("rejects unsigned (alg none) tokens", async () => {
    const unsigned = (await sign()).split(".").slice(0, 2).join(".") + ".";
    await expect(verifyFirebaseIdToken(unsigned, PROJECT, keys)).rejects.toBeInstanceOf(AuthError);
  });

  it("refuses to run without a project id", async () => {
    await expect(verifyFirebaseIdToken(await sign(), "", keys)).rejects.toBeInstanceOf(AuthError);
  });
});

describe("verifyEmulatorIdToken", () => {
  it("checks audience and issuer even for emulator tokens", async () => {
    const t = await sign({}, { aud: "other" });
    expect(() => verifyEmulatorIdToken(t, PROJECT)).toThrow(AuthError);
  });
});
