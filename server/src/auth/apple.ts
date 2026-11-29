import { createCipheriv, createDecipheriv, hkdfSync, randomBytes } from "node:crypto";
import { decodeJwt, importPKCS8, SignJWT } from "jose";
import type { AppleKeyConfig } from "../config.js";
import type { Queryable } from "../db.js";

// Sign in with Apple, beyond checking the identity token: when someone signs
// in, the app also sends a one-time code, which the server swaps with Apple
// for a refresh token. Nothing uses that token except deleting the account,
// when the server hands it back to Apple so Apple forgets fini's access. The
// App Store requires that revocation.

const APPLE = "https://appleid.apple.com";

export interface AppleTokens {
  /** Swaps an authorization code for Apple's refresh token and the person's Apple ID. */
  exchangeCode(code: string, clientId: string): Promise<{ refreshToken: string; subject: string }>;
  /** Tells Apple to forget this refresh token and the access behind it. */
  revoke(refreshToken: string, clientId: string): Promise<void>;
}

export class AppleRequestError extends Error {}

type Fetch = typeof fetch;

/**
 * The real thing, when the owner has entered an Apple key; otherwise
 * nothing, and sign-in works exactly as it did without it.
 */
export function appleTokensFromConfig(config: AppleKeyConfig | null, fetchImpl: Fetch = fetch): AppleTokens | undefined {
  if (!config) return undefined;
  let key: CryptoKey | undefined;

  /** A short-lived secret Apple asks for in place of a password. */
  async function clientSecret(clientId: string): Promise<string> {
    key ??= await importPKCS8(config!.privateKey, "ES256");
    return new SignJWT({})
      .setProtectedHeader({ alg: "ES256", kid: config!.keyId })
      .setIssuer(config!.teamId)
      .setSubject(clientId)
      .setAudience(APPLE)
      .setIssuedAt()
      .setExpirationTime("5m")
      .sign(key);
  }

  async function post(path: string, form: Record<string, string>): Promise<{ status: number; body: Record<string, unknown> }> {
    const response = await fetchImpl(`${APPLE}${path}`, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams(form).toString(),
      signal: AbortSignal.timeout(8_000),
    });
    const text = await response.text();
    let body: Record<string, unknown> = {};
    try {
      body = text ? (JSON.parse(text) as Record<string, unknown>) : {};
    } catch {
      // Apple's revoke answers with an empty body; anything else unreadable is ignored.
    }
    return { status: response.status, body };
  }

  return {
    async exchangeCode(code, clientId) {
      const { status, body } = await post("/auth/token", {
        client_id: clientId,
        client_secret: await clientSecret(clientId),
        code,
        grant_type: "authorization_code",
      });
      const refreshToken = typeof body.refresh_token === "string" ? body.refresh_token : null;
      const idToken = typeof body.id_token === "string" ? body.id_token : null;
      if (status !== 200 || !refreshToken || !idToken) {
        throw new AppleRequestError(`Apple refused the code (${status} ${String(body.error ?? "")})`);
      }
      // This came straight from Apple over TLS, so reading it is enough.
      const subject = decodeJwt(idToken).sub;
      if (typeof subject !== "string") throw new AppleRequestError("Apple's reply had no subject");
      return { refreshToken, subject };
    },

    async revoke(refreshToken, clientId) {
      const { status, body } = await post("/auth/revoke", {
        client_id: clientId,
        client_secret: await clientSecret(clientId),
        token: refreshToken,
        token_type_hint: "refresh_token",
      });
      // A token Apple no longer knows is as good as revoked.
      if (status === 200 || body.error === "invalid_grant") return;
      throw new AppleRequestError(`Apple refused the revocation (${status} ${String(body.error ?? "")})`);
    },
  };
}

// ---- Keeping the token safe at rest ----
//
// Apple's refresh token can mint new identity tokens for fini, so it is never
// stored as it is. It is sealed with AES-256-GCM under a key derived from the
// server's JWT secret. Changing JWT_SECRET makes stored tokens unreadable:
// those accounts are then deleted without the revocation, and queued ones
// stay queued.

function sealingKey(secret: Uint8Array): Buffer {
  return Buffer.from(hkdfSync("sha256", secret, "fini", "apple-refresh-token", 32));
}

export function sealToken(secret: Uint8Array, token: string): string {
  const iv = randomBytes(12);
  const cipher = createCipheriv("aes-256-gcm", sealingKey(secret), iv);
  const sealed = Buffer.concat([cipher.update(token, "utf8"), cipher.final()]);
  return `v1.${Buffer.concat([iv, cipher.getAuthTag(), sealed]).toString("base64url")}`;
}

export function openToken(secret: Uint8Array, value: string): string {
  if (!value.startsWith("v1.")) throw new Error("unknown sealed token format");
  const raw = Buffer.from(value.slice(3), "base64url");
  const decipher = createDecipheriv("aes-256-gcm", sealingKey(secret), raw.subarray(0, 12));
  decipher.setAuthTag(raw.subarray(12, 28));
  return Buffer.concat([decipher.update(raw.subarray(28)), decipher.final()]).toString("utf8");
}

// ---- Revoking ----

export interface RevokeDeps {
  db: Queryable;
  apple: AppleTokens | undefined;
  secret: Uint8Array;
  log: (message: string, error?: unknown) => void;
}

/**
 * Hands queued tokens back to Apple and forgets each one Apple accepts. One
 * that fails stays queued with its error, for the next run. With `ids`, only
 * those rows are tried.
 */
export async function revokeQueued(deps: RevokeDeps, ids?: string[]): Promise<{ revoked: number; failed: number }> {
  if (!deps.apple) return { revoked: 0, failed: 0 };
  const { rows } = ids
    ? await deps.db.query<{ id: string; token: string; client_id: string }>(
        "select id, token, client_id from apple_revocations where id = any($1::uuid[])",
        [ids],
      )
    : await deps.db.query<{ id: string; token: string; client_id: string }>(
        "select id, token, client_id from apple_revocations order by created_at limit 200",
      );

  let revoked = 0;
  let failed = 0;
  for (const row of rows) {
    try {
      let token: string;
      try {
        token = openToken(deps.secret, row.token);
      } catch {
        // Sealed under a different JWT secret: this run may be using the
        // wrong one. Kept, with the attempt counted, for a run that has it.
        throw new Error("couldn't unseal the token; is JWT_SECRET the one it was sealed with?");
      }
      await deps.apple.revoke(token, row.client_id);
      await deps.db.query("delete from apple_revocations where id = $1", [row.id]);
      revoked += 1;
    } catch (error) {
      failed += 1;
      deps.log("couldn't revoke an Apple sign-in; it stays queued", error);
      await deps.db.query(
        "update apple_revocations set attempts = attempts + 1, last_error = $2 where id = $1",
        [row.id, String((error as Error).message ?? error).slice(0, 500)],
      );
    }
  }
  return { revoked, failed };
}
