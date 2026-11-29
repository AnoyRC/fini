import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { decodeProtectedHeader, exportPKCS8, generateKeyPair, jwtVerify, SignJWT } from "jose";
import { appleTokensFromConfig, AppleRequestError, openToken, sealToken } from "../src/auth/apple.js";
import { ConfigError, readConfig } from "../src/config.js";

// Sign in with Apple's token service, without Apple: a stand-in `fetch`
// records what would be sent and answers the way Apple documents.

const secret = new TextEncoder().encode("test-only-secret-that-is-long-enough-123456");

describe("sealing Apple's token", () => {
  it("reads back what it sealed, and nothing else", () => {
    const sealed = sealToken(secret, "r.apple-token");
    assert.ok(sealed.startsWith("v1."));
    assert.ok(!sealed.includes("apple-token"));
    assert.equal(openToken(secret, sealed), "r.apple-token");
    assert.notEqual(sealToken(secret, "r.apple-token"), sealed, "each seal is different");

    const other = new TextEncoder().encode("a-different-secret-that-is-long-enough-000");
    assert.throws(() => openToken(other, sealed));
    const tampered = `${sealed.slice(0, -2)}${sealed.endsWith("A") ? "B" : "A"}`;
    assert.throws(() => openToken(secret, tampered));
  });
});

describe("Apple's token service", () => {
  async function setUp(answer: (path: string) => { status: number; body: unknown }) {
    const { privateKey, publicKey } = await generateKeyPair("ES256", { extractable: true });
    const sent: { url: string; form: URLSearchParams }[] = [];
    const fakeFetch = (async (url: string | URL, init?: RequestInit) => {
      const path = new URL(String(url)).pathname;
      sent.push({ url: String(url), form: new URLSearchParams(String(init?.body)) });
      const { status, body } = answer(path);
      return new Response(body === undefined ? "" : JSON.stringify(body), { status });
    }) as typeof fetch;
    const tokens = appleTokensFromConfig(
      { teamId: "TEAM123456", keyId: "KEY1234567", privateKey: await exportPKCS8(privateKey) },
      fakeFetch,
    );
    assert.ok(tokens);
    return { tokens, sent, publicKey };
  }

  async function checkSecret(form: URLSearchParams, publicKey: CryptoKey, clientId: string) {
    const clientSecret = form.get("client_secret")!;
    assert.equal(decodeProtectedHeader(clientSecret).kid, "KEY1234567");
    const { payload } = await jwtVerify(clientSecret, publicKey, {
      issuer: "TEAM123456",
      audience: "https://appleid.apple.com",
      subject: clientId,
    });
    assert.ok(payload.exp! - payload.iat! <= 600, "short-lived");
  }

  it("is off without a key", () => {
    assert.equal(appleTokensFromConfig(null), undefined);
  });

  it("swaps a code for the refresh token and the person's Apple ID", async () => {
    const idToken = await new SignJWT({}).setProtectedHeader({ alg: "HS256" }).setSubject("001234.apple").sign(secret);
    const { tokens, sent, publicKey } = await setUp(() => ({
      status: 200,
      body: { access_token: "a", refresh_token: "r.from-apple", id_token: idToken, token_type: "Bearer" },
    }));
    assert.deepEqual(await tokens.exchangeCode("c.one-time", "app.fini.Fini"), {
      refreshToken: "r.from-apple",
      subject: "001234.apple",
    });
    assert.equal(sent[0]!.url, "https://appleid.apple.com/auth/token");
    assert.equal(sent[0]!.form.get("grant_type"), "authorization_code");
    assert.equal(sent[0]!.form.get("code"), "c.one-time");
    assert.equal(sent[0]!.form.get("client_id"), "app.fini.Fini");
    await checkSecret(sent[0]!.form, publicKey, "app.fini.Fini");
  });

  it("reports a refused code", async () => {
    const { tokens } = await setUp(() => ({ status: 400, body: { error: "invalid_grant" } }));
    await assert.rejects(tokens.exchangeCode("c.used", "app.fini.Fini"), AppleRequestError);
  });

  it("revokes a refresh token, and counts one Apple no longer knows as revoked", async () => {
    let status = 200;
    let body: unknown;
    const { tokens, sent, publicKey } = await setUp(() => ({ status, body }));
    await tokens.revoke("r.token", "app.fini.Fini");
    assert.equal(sent[0]!.url, "https://appleid.apple.com/auth/revoke");
    assert.equal(sent[0]!.form.get("token"), "r.token");
    assert.equal(sent[0]!.form.get("token_type_hint"), "refresh_token");
    await checkSecret(sent[0]!.form, publicKey, "app.fini.Fini");

    status = 400;
    body = { error: "invalid_grant" };
    await tokens.revoke("r.gone", "app.fini.Fini");

    body = { error: "invalid_client" };
    await assert.rejects(tokens.revoke("r.token", "app.fini.Fini"), AppleRequestError);
    status = 503;
    body = undefined;
    await assert.rejects(tokens.revoke("r.token", "app.fini.Fini"), AppleRequestError);
  });
});

describe("server settings for Apple revocation", () => {
  const base = { DATABASE_URL: "postgres://x/y", JWT_SECRET: "test-only-secret-that-is-long-enough-123456" };
  const pem = "-----BEGIN PRIVATE KEY-----\\nMIGT\\n-----END PRIVATE KEY-----";

  it("is off by default", () => {
    assert.equal(readConfig(base).appleKey, null);
  });

  it("wants all three values, and the whole key file", () => {
    assert.throws(() => readConfig({ ...base, APPLE_TEAM_ID: "T" }), ConfigError);
    assert.throws(() => readConfig({ ...base, APPLE_TEAM_ID: "T", APPLE_KEY_ID: "K", APPLE_PRIVATE_KEY: "MIGT" }), ConfigError);
    const config = readConfig({ ...base, APPLE_TEAM_ID: "T", APPLE_KEY_ID: "K", APPLE_PRIVATE_KEY: pem });
    assert.equal(config.appleKey?.privateKey, "-----BEGIN PRIVATE KEY-----\nMIGT\n-----END PRIVATE KEY-----");
  });
});
