import { createLocalJWKSet, exportJWK, generateKeyPair, SignJWT } from "jose";
import type { Provider, ProviderKeys } from "../src/auth/providers.js";

// A stand-in for Apple and Google, for tests and the local dev server only.
// It signs identity tokens with a key made up on the spot, shaped exactly like
// the real ones, so the server's genuine checks (signature, issuer, audience,
// expiry, nonce) all run. Nothing in src/ imports this file.

const ISSUER: Record<Provider, string> = {
  apple: "https://appleid.apple.com",
  google: "https://accounts.google.com",
};

export interface FakeTokenClaims {
  subject: string;
  audience: string;
  email?: string;
  emailVerified?: boolean;
  name?: string;
  nonce?: string;
  /** Override the issuer, to test that a wrong one is refused. */
  issuer?: string;
  /** Seconds from now; negative makes an already-expired token. */
  expiresIn?: number;
}

export interface FakeIssuer {
  keys: ProviderKeys;
  mint(provider: Provider, claims: FakeTokenClaims): Promise<string>;
}

export async function createFakeIssuer(): Promise<FakeIssuer> {
  const { publicKey, privateKey } = await generateKeyPair("RS256", { extractable: true });
  const jwk = { ...(await exportJWK(publicKey)), kid: "fake-key-1", alg: "RS256", use: "sig" };
  const keySet = createLocalJWKSet({ keys: [jwk] });

  return {
    keys: { apple: keySet, google: keySet },
    async mint(provider, claims) {
      const now = Math.floor(Date.now() / 1000);
      const payload: Record<string, unknown> = {};
      if (claims.email !== undefined) {
        payload.email = claims.email;
        // Apple sends the flag as a string, Google as a boolean.
        const verified = claims.emailVerified ?? true;
        payload.email_verified = provider === "apple" ? String(verified) : verified;
      }
      if (claims.name !== undefined) payload.name = claims.name;
      if (claims.nonce !== undefined) payload.nonce = claims.nonce;

      return new SignJWT(payload)
        .setProtectedHeader({ alg: "RS256", kid: "fake-key-1" })
        .setIssuer(claims.issuer ?? ISSUER[provider])
        .setAudience(claims.audience)
        .setSubject(claims.subject)
        .setIssuedAt(now)
        .setExpirationTime(now + (claims.expiresIn ?? 600))
        .sign(privateKey);
    },
  };
}
