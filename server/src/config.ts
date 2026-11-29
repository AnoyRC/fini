import { existsSync } from "node:fs";

/** Everything the server reads from the environment, checked once at start. */
export interface Config {
  env: "development" | "test" | "production";
  port: number;
  databaseUrl: string;
  /** Signs the short-lived access tokens. */
  jwtSecret: Uint8Array;
  accessTokenTtlSeconds: number;
  refreshTokenTtlDays: number;
  /**
   * Who a provider's identity token must have been issued for. For Apple this
   * is the app's bundle ID; for Google, the OAuth client IDs of the apps.
   * An empty list switches that provider off: a token is never accepted
   * without an audience check.
   */
  appleAudiences: string[];
  googleAudiences: string[];
  /** Set when running behind a proxy, so rate limits see the real client address. */
  trustProxy: number | false;
  revenueCat: RevenueCatConfig;
  /** Lets the server revoke Apple sign-ins when an account is deleted. Null until the owner adds a key. */
  appleKey: AppleKeyConfig | null;
}

/** A Sign in with Apple key from the Apple developer account. */
export interface AppleKeyConfig {
  teamId: string;
  keyId: string;
  /** The .p8 file's contents (PKCS #8, PEM). */
  privateKey: string;
}

/** fini Pro. With no secret key, plans can't be verified and everyone stays free. */
export interface RevenueCatConfig {
  /** A v2 secret key that may read customers and subscriptions. */
  secretKey: string | null;
  /** The RevenueCat project, e.g. "proj1ab2c3d4". */
  projectId: string | null;
  /** The value RevenueCat's webhook sends in its Authorization header. */
  webhookAuth: string | null;
  /** The entitlement that means Pro. */
  entitlement: string;
  /** Count sandbox purchases from real stores (App Review and TestFlight buy in the sandbox). */
  allowSandbox: boolean;
  /** Count Test Store purchases. Development only: they cost nothing to make. */
  allowTestStore: boolean;
}

export class ConfigError extends Error {}

/**
 * Loads `.env.local` and then `.env` when they exist. Values already in the
 * environment win, so a host's own settings are never overridden by a file.
 */
export function loadEnvFiles(directory = process.cwd()): void {
  for (const name of [".env.local", ".env"]) {
    const path = `${directory}/${name}`;
    if (existsSync(path)) process.loadEnvFile(path);
  }
}

function list(value: string | undefined): string[] {
  return (value ?? "")
    .split(",")
    .map((item) => item.trim())
    .filter((item) => item.length > 0);
}

function text(value: string | undefined): string | null {
  const trimmed = value?.trim() ?? "";
  return trimmed.length > 0 ? trimmed : null;
}

function flag(name: string, value: string | undefined, fallback: boolean): boolean {
  const given = text(value)?.toLowerCase();
  if (given === null || given === undefined) return fallback;
  if (["true", "1", "yes", "on"].includes(given)) return true;
  if (["false", "0", "no", "off"].includes(given)) return false;
  throw new ConfigError(`${name} must be true or false`);
}

function readRevenueCat(source: NodeJS.ProcessEnv): RevenueCatConfig {
  const secretKey = text(source.REVENUECAT_SECRET_KEY);
  const projectId = text(source.REVENUECAT_PROJECT_ID);
  if ((secretKey === null) !== (projectId === null)) {
    throw new ConfigError("REVENUECAT_SECRET_KEY and REVENUECAT_PROJECT_ID go together: set both or neither.");
  }
  const webhookAuth = text(source.REVENUECAT_WEBHOOK_AUTH);
  if (webhookAuth !== null && webhookAuth.length < 24) {
    throw new ConfigError("REVENUECAT_WEBHOOK_AUTH must be at least 24 characters. Generate one with `openssl rand -hex 32`.");
  }
  return {
    secretKey,
    projectId,
    webhookAuth,
    entitlement: text(source.REVENUECAT_ENTITLEMENT) ?? "fini_pro",
    allowSandbox: flag("REVENUECAT_ALLOW_SANDBOX", source.REVENUECAT_ALLOW_SANDBOX, true),
    allowTestStore: flag("REVENUECAT_ALLOW_TEST_STORE", source.REVENUECAT_ALLOW_TEST_STORE, false),
  };
}

function readAppleKey(source: NodeJS.ProcessEnv): AppleKeyConfig | null {
  const teamId = text(source.APPLE_TEAM_ID);
  const keyId = text(source.APPLE_KEY_ID);
  // Hosts often keep a multi-line value on one line with \n in it.
  const privateKey = text(source.APPLE_PRIVATE_KEY)?.replace(/\\n/g, "\n") ?? null;
  const given = [teamId, keyId, privateKey].filter((value) => value !== null).length;
  if (given === 0) return null;
  if (given !== 3 || !teamId || !keyId || !privateKey) {
    throw new ConfigError("APPLE_TEAM_ID, APPLE_KEY_ID and APPLE_PRIVATE_KEY go together: set all three or none.");
  }
  if (!privateKey.includes("BEGIN PRIVATE KEY")) {
    throw new ConfigError("APPLE_PRIVATE_KEY must be the whole .p8 file, including its BEGIN and END lines.");
  }
  return { teamId, keyId, privateKey };
}

function positiveInt(name: string, value: string | undefined, fallback: number): number {
  if (value === undefined || value === "") return fallback;
  const parsed = Number(value);
  if (!Number.isInteger(parsed) || parsed <= 0) {
    throw new ConfigError(`${name} must be a positive whole number`);
  }
  return parsed;
}

export function readConfig(source: NodeJS.ProcessEnv = process.env): Config {
  const env = source.NODE_ENV === "production" ? "production" : source.NODE_ENV === "test" ? "test" : "development";

  const databaseUrl = source.DATABASE_URL;
  if (!databaseUrl) {
    throw new ConfigError("DATABASE_URL is not set. Run `neon deploy` in server/ to pull it into .env.local.");
  }

  const secret = source.JWT_SECRET ?? "";
  if (secret.length < 32) {
    throw new ConfigError("JWT_SECRET must be set to at least 32 characters. Generate one with `openssl rand -base64 48`.");
  }

  const trustProxy = source.TRUST_PROXY ? positiveInt("TRUST_PROXY", source.TRUST_PROXY, 1) : false;

  return {
    env,
    port: positiveInt("PORT", source.PORT, 8787),
    databaseUrl,
    jwtSecret: new TextEncoder().encode(secret),
    // An hour. Every request still checks that the session is open, so
    // signing out takes effect at once; the length only sets how often the
    // app has to swap its refresh token.
    accessTokenTtlSeconds: positiveInt("ACCESS_TOKEN_TTL_SECONDS", source.ACCESS_TOKEN_TTL_SECONDS, 60 * 60),
    refreshTokenTtlDays: positiveInt("REFRESH_TOKEN_TTL_DAYS", source.REFRESH_TOKEN_TTL_DAYS, 60),
    appleAudiences: list(source.APPLE_AUDIENCES),
    googleAudiences: list(source.GOOGLE_AUDIENCES),
    trustProxy,
    revenueCat: readRevenueCat(source),
    appleKey: readAppleKey(source),
  };
}
