import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { before, describe, it } from "node:test";
import { createFakeIssuer, type FakeIssuer } from "../dev/fake-identity.js";
import { verifyIdentityToken } from "../src/auth/providers.js";
import { ApiError } from "../src/errors.js";

// These run the real verification code against tokens signed by a throwaway
// key. Only the source of the signing keys is swapped; nothing is mocked.

const AUDIENCE = "app.fini.test";

async function rejects(promise: Promise<unknown>, status: number, code: string): Promise<void> {
  await assert.rejects(promise, (error: unknown) => {
    assert.ok(error instanceof ApiError, `expected an ApiError, got ${String(error)}`);
    assert.equal(error.status, status);
    assert.equal(error.code, code);
    return true;
  });
}

describe("identity token verification", () => {
  let issuer: FakeIssuer;
  let stranger: FakeIssuer;

  before(async () => {
    issuer = await createFakeIssuer();
    stranger = await createFakeIssuer();
  });

  const verify = (provider: "apple" | "google", token: string, extra: { nonce?: string; audiences?: string[] } = {}) =>
    verifyIdentityToken(provider, token, {
      keys: issuer.keys,
      audiences: extra.audiences ?? [AUDIENCE],
      ...(extra.nonce ? { nonce: extra.nonce } : {}),
    });

  it("accepts a good Apple token and reads its claims", async () => {
    const token = await issuer.mint("apple", { subject: "apple-1", audience: AUDIENCE, email: "Sam@Example.com" });
    const identity = await verify("apple", token);
    assert.deepEqual(identity, {
      provider: "apple",
      subject: "apple-1",
      email: "sam@example.com",
      emailVerified: true,
      name: null,
      audience: AUDIENCE,
    });
  });

  it("accepts a good Google token, including the bare issuer form", async () => {
    const token = await issuer.mint("google", {
      subject: "google-1",
      audience: AUDIENCE,
      email: "sam@example.com",
      name: "Sam",
      issuer: "accounts.google.com",
    });
    const identity = await verify("google", token);
    assert.equal(identity.subject, "google-1");
    assert.equal(identity.name, "Sam");
    assert.equal(identity.emailVerified, true);
  });

  it("refuses a token issued for another app", async () => {
    const token = await issuer.mint("apple", { subject: "apple-1", audience: "com.someone.else" });
    await rejects(verify("apple", token), 401, "invalid_identity_token");
  });

  it("refuses a token from the wrong issuer", async () => {
    const token = await issuer.mint("apple", { subject: "x", audience: AUDIENCE, issuer: "https://evil.example" });
    await rejects(verify("apple", token), 401, "invalid_identity_token");
  });

  it("refuses a Google token presented as an Apple one", async () => {
    const token = await issuer.mint("google", { subject: "google-1", audience: AUDIENCE });
    await rejects(verify("apple", token), 401, "invalid_identity_token");
  });

  it("refuses an expired token", async () => {
    const token = await issuer.mint("apple", { subject: "apple-1", audience: AUDIENCE, expiresIn: -120 });
    await rejects(verify("apple", token), 401, "invalid_identity_token");
  });

  it("refuses a token signed by a key the provider doesn't publish", async () => {
    const token = await stranger.mint("apple", { subject: "apple-1", audience: AUDIENCE });
    await rejects(verify("apple", token), 401, "invalid_identity_token");
  });

  it("refuses a token that has been altered", async () => {
    const token = await issuer.mint("apple", { subject: "apple-1", audience: AUDIENCE });
    const [header, payload, signature] = token.split(".");
    const forged = Buffer.from(JSON.stringify({ ...JSON.parse(Buffer.from(payload!, "base64url").toString()), sub: "apple-2" }));
    await rejects(verify("apple", `${header}.${forged.toString("base64url")}.${signature}`), 401, "invalid_identity_token");
  });

  it("refuses plain junk", async () => {
    await rejects(verify("apple", "not-a-token"), 401, "invalid_identity_token");
  });

  it("checks the nonce, raw or hashed", async () => {
    const raw = "one-time-value";
    const hashed = createHash("sha256").update(raw).digest("hex");

    const withHash = await issuer.mint("apple", { subject: "apple-1", audience: AUDIENCE, nonce: hashed });
    assert.equal((await verify("apple", withHash, { nonce: raw })).subject, "apple-1");

    const withRaw = await issuer.mint("google", { subject: "google-1", audience: AUDIENCE, nonce: raw });
    assert.equal((await verify("google", withRaw, { nonce: raw })).subject, "google-1");

    await rejects(verify("apple", withHash, { nonce: "something-else" }), 401, "invalid_identity_token");
    // A token carrying a nonce can't be used by a caller who doesn't know it.
    await rejects(verify("apple", withHash), 401, "invalid_identity_token");
    // And a caller expecting a nonce won't accept a token without one.
    const bare = await issuer.mint("apple", { subject: "apple-1", audience: AUDIENCE });
    await rejects(verify("apple", bare, { nonce: raw }), 401, "invalid_identity_token");
  });

  it("is switched off when no audience is configured", async () => {
    const token = await issuer.mint("google", { subject: "google-1", audience: AUDIENCE });
    await rejects(verify("google", token, { audiences: [] }), 503, "provider_not_configured");
  });
});
