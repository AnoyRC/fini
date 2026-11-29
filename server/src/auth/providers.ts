import { createHash, timingSafeEqual } from "node:crypto";
import { createRemoteJWKSet, errors, jwtVerify, type JWTPayload, type JWTVerifyGetKey } from "jose";
import { ApiError } from "../errors.js";

export type Provider = "apple" | "google";

/** What a provider vouches for once its identity token checks out. */
export interface VerifiedIdentity {
  provider: Provider;
  /** The provider's own stable ID for this person. */
  subject: string;
  email: string | null;
  emailVerified: boolean;
  name: string | null;
  /** Which of our apps the token was issued for. */
  audience: string;
}

/** Where each provider's signing keys come from. Tests supply their own. */
export type ProviderKeys = Record<Provider, JWTVerifyGetKey>;

/** The providers' published keys, fetched and cached as needed. */
export function remoteProviderKeys(): ProviderKeys {
  return {
    apple: createRemoteJWKSet(new URL("https://appleid.apple.com/auth/keys")),
    google: createRemoteJWKSet(new URL("https://www.googleapis.com/oauth2/v3/certs")),
  };
}

const ISSUERS: Record<Provider, string[]> = {
  apple: ["https://appleid.apple.com"],
  google: ["https://accounts.google.com", "accounts.google.com"],
};

export interface VerifyOptions {
  keys: ProviderKeys;
  /** Who the token must have been issued for. Empty means the provider is off. */
  audiences: string[];
  /** The one-time value the app put into its sign-in request, if it used one. */
  nonce?: string;
}

function sameText(a: string, b: string): boolean {
  const left = Buffer.from(a);
  const right = Buffer.from(b);
  return left.length === right.length && timingSafeEqual(left, right);
}

/**
 * Apps usually send the provider a hash of their nonce and keep the original,
 * so the token may carry either form.
 */
function nonceMatches(claimed: string, sent: string): boolean {
  const hashed = createHash("sha256").update(sent).digest("hex");
  return sameText(claimed, sent) || sameText(claimed, hashed);
}

function text(value: unknown): string | null {
  return typeof value === "string" && value.trim().length > 0 ? value.trim() : null;
}

function invalid(reason: string): ApiError {
  return ApiError.unauthorized("invalid_identity_token", `That sign-in could not be verified (${reason}).`);
}

/**
 * Checks an identity token from Apple or Google: the signature against the
 * provider's keys, the issuer, that it was issued for one of our apps, that it
 * hasn't expired, and the nonce when one is in play.
 */
export async function verifyIdentityToken(
  provider: Provider,
  token: string,
  options: VerifyOptions,
): Promise<VerifiedIdentity> {
  if (options.audiences.length === 0) {
    throw new ApiError(503, "provider_not_configured", `Sign-in with ${provider} isn't set up on this server yet.`);
  }

  let payload: JWTPayload;
  try {
    ({ payload } = await jwtVerify(token, options.keys[provider], {
      issuer: ISSUERS[provider],
      audience: options.audiences,
      algorithms: ["RS256"],
      clockTolerance: 30,
      requiredClaims: ["sub", "exp", "iat"],
    }));
  } catch (error) {
    if (error instanceof errors.JWKSTimeout || !(error instanceof errors.JOSEError)) {
      // The provider's keys could not be fetched. That is our problem, not the caller's.
      throw new ApiError(503, "provider_unavailable", `Couldn't reach ${provider} to check the sign-in. Try again.`);
    }
    if (error instanceof errors.JWTExpired) throw invalid("it has expired");
    if (error instanceof errors.JWTClaimValidationFailed) throw invalid(`unexpected ${error.claim}`);
    throw invalid("bad signature or format");
  }

  const subject = text(payload.sub);
  if (!subject) throw invalid("no subject");

  const claimedNonce = text(payload.nonce);
  if (claimedNonce !== null) {
    if (!options.nonce || !nonceMatches(claimedNonce, options.nonce)) throw invalid("nonce mismatch");
  } else if (options.nonce) {
    // The app asked for a nonce to be bound in, and this token has none.
    throw invalid("nonce missing");
  }

  // The token was checked against our list, so one of them is in it.
  const claimed = Array.isArray(payload.aud) ? payload.aud : [payload.aud];
  const audience = claimed.find((value) => typeof value === "string" && options.audiences.includes(value)) ?? options.audiences[0]!;

  return {
    provider,
    subject,
    audience,
    email: text(payload.email)?.toLowerCase() ?? null,
    // Apple sends this as the string "true"; Google as a boolean.
    emailVerified: payload.email_verified === true || payload.email_verified === "true",
    name: text(payload.name),
  };
}
