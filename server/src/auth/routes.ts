import { Router, type Request, type RequestHandler } from "express";
import { z } from "zod";
import type { Config } from "../config.js";
import type { Db } from "../db.js";
import { ApiError } from "../errors.js";
import { findUser, signIn } from "../users/repo.js";
import { type AppleTokens, sealToken } from "./apple.js";
import { type Provider, type ProviderKeys, type VerifiedIdentity, verifyIdentityToken } from "./providers.js";
import { createSession, type IssuedSession, revokeSession, rotateSession, sessionIsActive } from "./sessions.js";
import { signAccessToken, verifyAccessToken } from "./tokens.js";

export interface AuthDeps {
  config: Config;
  db: Db;
  keys: ProviderKeys;
  /** Apple's token service. Without it, Apple's one-time codes are ignored. */
  apple?: AppleTokens | undefined;
  log?: (message: string, error?: unknown) => void;
}

const device = z
  .object({
    name: z.string().trim().max(120).optional(),
    platform: z.string().trim().max(32).optional(),
  })
  .optional();

const signInBody = z.object({
  /** The identity token the app got from Apple or Google. */
  identityToken: z.string().min(1).max(8192),
  nonce: z.string().min(1).max(512).optional(),
  /** Apple gives the app the person's name once, outside the token. */
  name: z.string().trim().min(1).max(120).optional(),
  /**
   * Apple's one-time code from the same sign-in. Swapped for a token that
   * lets the server revoke the sign-in when the account is deleted.
   */
  authorizationCode: z.string().min(1).max(2048).optional(),
  device,
});

const refreshBody = z.object({
  refreshToken: z.string().min(1).max(512),
});

function parse<T>(schema: z.ZodType<T>, body: unknown): T {
  const result = schema.safeParse(body);
  if (!result.success) {
    const issue = result.error.issues[0];
    const field = issue?.path.join(".") || "body";
    throw ApiError.badRequest(`${field}: ${issue?.message ?? "is not valid"}`);
  }
  return result.data;
}

/** The session and profile sent back after signing in or refreshing. */
async function sessionReply(deps: AuthDeps, session: IssuedSession) {
  const user = await findUser(deps.db, session.userId);
  if (!user) throw ApiError.unauthorized("invalid_refresh_token", "This account no longer exists.");
  return {
    accessToken: await signAccessToken({ userId: session.userId, sessionId: session.sessionId }, deps.config),
    accessTokenExpiresIn: deps.config.accessTokenTtlSeconds,
    refreshToken: session.refreshToken,
    user,
  };
}

/**
 * Swaps Apple's one-time code for a refresh token and keeps it, sealed, on
 * the identity. Signing in never fails because of this: without the token
 * the account can still be deleted, just without telling Apple.
 */
async function keepAppleToken(deps: AuthDeps, userId: string, identity: VerifiedIdentity, code: string): Promise<void> {
  if (!deps.apple) return;
  try {
    const { refreshToken, subject } = await deps.apple.exchangeCode(code, identity.audience);
    if (subject !== identity.subject) {
      deps.log?.("Apple's code belonged to a different person than the identity token; ignored");
      return;
    }
    await deps.db.query(
      `update identities set apple_refresh_token = $3, apple_client_id = $4
        where provider = 'apple' and subject = $1 and user_id = $2`,
      [identity.subject, userId, sealToken(deps.config.jwtSecret, refreshToken), identity.audience],
    );
  } catch (error) {
    deps.log?.("couldn't swap Apple's code for a token", error);
  }
}

export function authRouter(deps: AuthDeps): Router {
  const router = Router();

  const signInWith =
    (provider: Provider): RequestHandler =>
    async (request, response) => {
      const body = parse(signInBody, request.body);
      const audiences = provider === "apple" ? deps.config.appleAudiences : deps.config.googleAudiences;
      const identity = await verifyIdentityToken(provider, body.identityToken, {
        keys: deps.keys,
        audiences,
        ...(body.nonce ? { nonce: body.nonce } : {}),
      });
      const userId = await signIn(deps.db, identity, body.name ?? identity.name);
      if (provider === "apple" && body.authorizationCode) {
        await keepAppleToken(deps, userId, identity, body.authorizationCode);
      }
      const session = await createSession(deps.db, userId, body.device ?? {}, deps.config);
      response.json(await sessionReply(deps, session));
    };

  router.post("/apple", signInWith("apple"));
  router.post("/google", signInWith("google"));

  router.post("/refresh", async (request, response) => {
    const { refreshToken } = parse(refreshBody, request.body);
    const session = await rotateSession(deps.db, refreshToken, deps.config);
    response.json(await sessionReply(deps, session));
  });

  router.post("/logout", async (request, response) => {
    const { refreshToken } = parse(refreshBody, request.body);
    await revokeSession(deps.db, refreshToken);
    response.status(204).end();
  });

  return router;
}

/** Who is making a request, once their access token and session check out. */
export interface Caller {
  userId: string;
  sessionId: string;
}

const callers = new WeakMap<Request, Caller>();

export function caller(request: Request): Caller {
  const found = callers.get(request);
  if (!found) throw new Error("caller() used on a route without requireAuth");
  return found;
}

/**
 * Lets a request through only with a valid access token whose session is
 * still open, so signing out or deleting the account takes effect at once.
 */
export function requireAuth(deps: Pick<AuthDeps, "config" | "db">): RequestHandler {
  return async (request, _response, next) => {
    const header = request.get("authorization") ?? "";
    const [scheme, token] = header.split(" ");
    if (scheme?.toLowerCase() !== "bearer" || !token) {
      throw ApiError.unauthorized("missing_access_token", "Sign in to do this.");
    }
    const claims = await verifyAccessToken(token, deps.config);
    if (!(await sessionIsActive(deps.db, claims.sessionId, claims.userId))) {
      throw ApiError.unauthorized("invalid_access_token", "This device is signed out. Sign in again.");
    }
    callers.set(request, claims);
    next();
  };
}
