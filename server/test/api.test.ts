import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import type { Server } from "node:http";
import type { AddressInfo } from "node:net";
import { after, before, describe, it } from "node:test";
import { createFakeIssuer, type FakeIssuer } from "../dev/fake-identity.js";
import { createApp } from "../src/app.js";
import { loadEnvFiles, readConfig } from "../src/config.js";
import { createPool, type Db } from "../src/db.js";

// The whole sign-in flow over HTTP against the real database, with identity
// tokens from the fake issuer. Every account it makes has a subject starting
// with this run's ID and is removed at the end.

loadEnvFiles();
const hasDatabase = Boolean(process.env.DATABASE_URL);

const RUN = `test-${randomUUID()}`;
const APPLE_AUDIENCE = "app.fini.test";
const GOOGLE_AUDIENCE = "test.fini.google-client";

interface Session {
  accessToken: string;
  accessTokenExpiresIn: number;
  refreshToken: string;
  user: { id: string; displayName: string; email: string | null; plan: string; providers: string[] };
}

describe("accounts API", { skip: hasDatabase ? false : "DATABASE_URL is not set" }, () => {
  let db: Db;
  let server: Server;
  let base: string;
  let issuer: FakeIssuer;

  async function call(method: string, path: string, options: { body?: unknown; token?: string } = {}) {
    const response = await fetch(base + path, {
      method,
      headers: {
        ...(options.body !== undefined ? { "content-type": "application/json" } : {}),
        ...(options.token ? { authorization: `Bearer ${options.token}` } : {}),
      },
      ...(options.body !== undefined ? { body: JSON.stringify(options.body) } : {}),
    });
    const text = await response.text();
    return { status: response.status, json: text ? JSON.parse(text) : null };
  }

  async function signIn(provider: "apple" | "google", person: string, extra: Record<string, unknown> = {}) {
    const identityToken = await issuer.mint(provider, {
      subject: `${RUN}-${person}`,
      audience: provider === "apple" ? APPLE_AUDIENCE : GOOGLE_AUDIENCE,
      email: `${person}@example.com`,
    });
    const reply = await call("POST", `/v1/auth/${provider}`, { body: { identityToken, ...extra } });
    assert.equal(reply.status, 200, JSON.stringify(reply.json));
    return reply.json as Session;
  }

  const countRows = async () => {
    const { rows } = await db.query<{ users: string; identities: string; sessions: string }>(
      `select count(distinct u.id)  as users,
              count(distinct i.id)  as identities,
              count(distinct s.id)  as sessions
         from identities i
         join users u on u.id = i.user_id
         left join sessions s on s.user_id = u.id
        where i.subject like $1`,
      [`${RUN}-%`],
    );
    return { users: Number(rows[0]!.users), identities: Number(rows[0]!.identities), sessions: Number(rows[0]!.sessions) };
  };

  before(async () => {
    const config = readConfig({
      ...process.env,
      NODE_ENV: "test",
      JWT_SECRET: "test-only-secret-that-is-long-enough-123456",
      APPLE_AUDIENCES: APPLE_AUDIENCE,
      GOOGLE_AUDIENCES: GOOGLE_AUDIENCE,
    });
    db = createPool(config.databaseUrl);
    issuer = await createFakeIssuer();
    const app = createApp({ config, db, keys: issuer.keys, authRequestsPerMinute: 0, log: () => undefined });
    server = app.listen(0, "127.0.0.1");
    await new Promise<void>((resolve) => server.once("listening", resolve));
    base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  });

  after(async () => {
    // Remove anything a failed test left behind, then prove nothing remains.
    await db.query("delete from users where id in (select user_id from identities where subject like $1)", [`${RUN}-%`]);
    const left = await countRows();
    await new Promise<void>((resolve) => server.close(() => resolve()));
    await db.end();
    assert.deepEqual(left, { users: 0, identities: 0, sessions: 0 }, "test accounts were left in the database");
  });

  it("reports health with the database reachable", async () => {
    const reply = await call("GET", "/health");
    assert.equal(reply.status, 200);
    assert.equal(reply.json.ok, true);
    assert.equal(reply.json.database, true);
  });

  it("answers unknown addresses and bad input with JSON errors", async () => {
    assert.equal((await call("GET", "/nope")).json.error.code, "not_found");
    const empty = await call("POST", "/v1/auth/apple", { body: {} });
    assert.equal(empty.status, 400);
    assert.equal(empty.json.error.code, "bad_request");
  });

  it("refuses a sign-in whose token doesn't verify", async () => {
    const reply = await call("POST", "/v1/auth/apple", { body: { identityToken: "junk" } });
    assert.equal(reply.status, 401);
    assert.equal(reply.json.error.code, "invalid_identity_token");
  });

  it("creates an account on first sign-in and returns the same one after", async () => {
    const first = await signIn("apple", "ana", { name: "Ana", device: { name: "Ana's iPhone", platform: "ios" } });
    assert.equal(first.user.displayName, "Ana");
    assert.equal(first.user.email, "ana@example.com");
    assert.equal(first.user.plan, "free");
    assert.deepEqual(first.user.providers, ["apple"]);
    assert.ok(first.accessTokenExpiresIn > 0);

    const again = await signIn("apple", "ana");
    assert.equal(again.user.id, first.user.id);
    assert.equal(again.user.displayName, "Ana", "the name from the first sign-in is kept");
    assert.notEqual(again.refreshToken, first.refreshToken);

    const me = await call("GET", "/v1/me", { token: first.accessToken });
    assert.equal(me.status, 200);
    assert.equal(me.json.user.id, first.user.id);
  });

  it("requires an access token for the profile", async () => {
    assert.equal((await call("GET", "/v1/me")).json.error.code, "missing_access_token");
    assert.equal((await call("GET", "/v1/me", { token: "junk" })).json.error.code, "invalid_access_token");
  });

  it("never lets a client choose its own plan", async () => {
    const session = await signIn("apple", "bo", { plan: "pro", user: { plan: "pro" } });
    assert.equal(session.user.plan, "free");
    assert.equal((await call("PATCH", "/v1/me", { token: session.accessToken, body: { plan: "pro" } })).status, 404);
    assert.equal((await call("GET", "/v1/me", { token: session.accessToken })).json.user.plan, "free");
  });

  it("keeps Apple and Google accounts apart, even with the same email", async () => {
    const apple = await signIn("apple", "cy");
    const google = await signIn("google", "cy");
    assert.equal(apple.user.email, google.user.email);
    assert.notEqual(apple.user.id, google.user.id);
    assert.deepEqual(google.user.providers, ["google"]);
  });

  it("rotates refresh tokens and ends the session if an old one comes back", async () => {
    const start = await signIn("apple", "dee");
    const refreshed = await call("POST", "/v1/auth/refresh", { body: { refreshToken: start.refreshToken } });
    assert.equal(refreshed.status, 200);
    const next = refreshed.json as Session;
    assert.notEqual(next.refreshToken, start.refreshToken);
    assert.equal(next.user.id, start.user.id);
    assert.equal((await call("GET", "/v1/me", { token: next.accessToken })).status, 200);

    // The first token has been used once already.
    const replay = await call("POST", "/v1/auth/refresh", { body: { refreshToken: start.refreshToken } });
    assert.equal(replay.status, 401);
    assert.equal(replay.json.error.code, "invalid_refresh_token");

    // That replay ended the session: the newer token and the access token are dead too.
    assert.equal((await call("POST", "/v1/auth/refresh", { body: { refreshToken: next.refreshToken } })).status, 401);
    assert.equal((await call("GET", "/v1/me", { token: next.accessToken })).status, 401);
  });

  it("signs a device out", async () => {
    const session = await signIn("apple", "eli");
    const other = await signIn("apple", "eli");
    assert.equal((await call("POST", "/v1/auth/logout", { body: { refreshToken: session.refreshToken } })).status, 204);
    assert.equal((await call("POST", "/v1/auth/refresh", { body: { refreshToken: session.refreshToken } })).status, 401);
    assert.equal((await call("GET", "/v1/me", { token: session.accessToken })).status, 401);
    // Another device on the same account stays signed in.
    assert.equal((await call("GET", "/v1/me", { token: other.accessToken })).status, 200);
  });

  it("deletes an account and everything tied to it", async () => {
    const session = await signIn("google", "fay");
    const before = await db.query("select 1 from identities where subject = $1", [`${RUN}-fay`]);
    assert.equal(before.rowCount, 1);

    assert.equal((await call("DELETE", "/v1/me", { token: session.accessToken })).status, 204);
    assert.equal((await call("GET", "/v1/me", { token: session.accessToken })).status, 401);
    assert.equal((await call("POST", "/v1/auth/refresh", { body: { refreshToken: session.refreshToken } })).status, 401);

    const gone = await db.query(
      `select (select count(*) from users where id = $1)      as users,
              (select count(*) from identities where user_id = $1) as identities,
              (select count(*) from sessions where user_id = $1)   as sessions`,
      [session.user.id],
    );
    assert.deepEqual(gone.rows[0], { users: "0", identities: "0", sessions: "0" });

    // Signing in again starts a fresh account.
    const fresh = await signIn("google", "fay");
    assert.notEqual(fresh.user.id, session.user.id);
  });
});
