import { createHash, randomBytes } from "node:crypto";
import { jwtVerify, SignJWT } from "jose";
import type { Config } from "../config.js";
import { ApiError } from "../errors.js";

const ISSUER = "fini";
const AUDIENCE = "fini-api";

export interface AccessClaims {
  userId: string;
  sessionId: string;
}

/** A short-lived token the app sends with each request. */
export async function signAccessToken(claims: AccessClaims, config: Config): Promise<string> {
  return new SignJWT({ sid: claims.sessionId })
    .setProtectedHeader({ alg: "HS256", typ: "JWT" })
    .setIssuer(ISSUER)
    .setAudience(AUDIENCE)
    .setSubject(claims.userId)
    .setIssuedAt()
    .setExpirationTime(`${config.accessTokenTtlSeconds}s`)
    .sign(config.jwtSecret);
}

export async function verifyAccessToken(token: string, config: Config): Promise<AccessClaims> {
  try {
    const { payload } = await jwtVerify(token, config.jwtSecret, {
      issuer: ISSUER,
      audience: AUDIENCE,
      algorithms: ["HS256"],
      requiredClaims: ["sub", "exp"],
    });
    if (typeof payload.sub !== "string" || typeof payload.sid !== "string") throw new Error("claims missing");
    return { userId: payload.sub, sessionId: payload.sid };
  } catch {
    throw ApiError.unauthorized("invalid_access_token", "Your session has expired. Refresh it and try again.");
  }
}

/** A long random value the app keeps in the Keychain to get new access tokens. */
export function newRefreshToken(): string {
  return randomBytes(32).toString("base64url");
}

/** What the database stores in place of a refresh token. */
export function hashToken(token: string): Buffer {
  return createHash("sha256").update(token).digest();
}
