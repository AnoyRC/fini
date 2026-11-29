import { z } from "zod";
import { createApp } from "../src/app.js";
import { type Billing, billingFromConfig, refreshPlan } from "../src/billing/plan.js";
import type { RevenueCatReader } from "../src/billing/revenuecat.js";
import { loadEnvFiles, readConfig } from "../src/config.js";
import { createPool } from "../src/db.js";
import { createFakeIssuer } from "./fake-identity.js";

// The local dev server: the real API, but with a made-up identity provider in
// place of Apple and Google, so the app's sign-in can be exercised in the
// simulator without real accounts. `npm run dev:fake` starts it.
//
// It is not part of the build, refuses to run in production, and listens on
// this machine only. Accounts it creates have subjects starting "dev-".

loadEnvFiles();

if (process.env.NODE_ENV === "production") {
  console.error("The dev server hands out fake identities and must never run in production.");
  process.exit(1);
}

const DEV_APPLE_AUDIENCE = "app.fini.Fini";
const DEV_GOOGLE_AUDIENCE = "dev.fini.google-client";

const config = readConfig({
  ...process.env,
  NODE_ENV: "development",
  APPLE_AUDIENCES: DEV_APPLE_AUDIENCE,
  GOOGLE_AUDIENCES: DEV_GOOGLE_AUDIENCE,
});
const db = createPool(config.databaseUrl);
const issuer = await createFakeIssuer();

const tokenRequest = z.object({
  provider: z.enum(["apple", "google"]),
  /** Which pretend person to be. The same name signs in to the same account. */
  person: z
    .string()
    .trim()
    .regex(/^[a-z0-9-]{1,40}$/)
    .default("tester"),
  nonce: z.string().max(512).optional(),
});

// Plans are checked with the real RevenueCat when its key is in .env.local.
// In development that includes purchases made in RevenueCat's Test Store.
const realBilling = billingFromConfig({ ...config.revenueCat, allowTestStore: true });

// Without a key, a stand-in answers instead, from a list kept in memory, so a
// pretend person can be made Pro to try sync. POST /dev/plan switches them.
// The plan is still written only by the real refreshPlan, as in production.
// The list lives in memory and is rebuilt from the database at startup.
const proAccounts = new Set<string>();
const standInReader: RevenueCatReader = {
  async subscriptions(customerId) {
    if (!proAccounts.has(customerId)) return [];
    return [
      {
        givesAccess: true,
        store: "promotional",
        environment: "production",
        periodEndsAt: null,
        productId: "dev-pro",
        entitlements: [config.revenueCat.entitlement],
      },
    ];
  },
};
// A restart keeps whoever was Pro: the list is reloaded from the plans
// recorded for pretend people, so the next plan check doesn't find them free.
if (!realBilling) {
  const { rows } = await db.query<{ id: string }>(
    `select distinct u.id from users u join identities i on i.user_id = u.id
      where i.subject like 'dev-%' and u.plan = 'pro'`,
  );
  for (const row of rows) proAccounts.add(row.id);
}

const billing: Billing = realBilling ?? {
  reader: standInReader,
  policy: { entitlement: config.revenueCat.entitlement, allowSandbox: true, allowTestStore: true },
};

const planRequest = z.object({
  provider: z.enum(["apple", "google"]),
  person: z
    .string()
    .trim()
    .regex(/^[a-z0-9-]{1,40}$/)
    .default("tester"),
  plan: z.enum(["free", "pro"]),
});

const app = createApp({
  config,
  db,
  keys: issuer.keys,
  authRequestsPerMinute: 0,
  billing,
  mount(router) {
    // Plays the part of the Apple or Google sign-in sheet.
    router.post("/dev/identity-token", async (request, response) => {
      const parsed = tokenRequest.safeParse(request.body ?? {});
      if (!parsed.success) {
        response.status(400).json({ error: { code: "bad_request", message: "provider must be apple or google" } });
        return;
      }
      const { provider, person, nonce } = parsed.data;
      const identityToken = await issuer.mint(provider, {
        subject: `dev-${person}`,
        audience: provider === "apple" ? DEV_APPLE_AUDIENCE : DEV_GOOGLE_AUDIENCE,
        email: `${person}@example.com`,
        name: provider === "google" ? `Dev ${person}` : undefined,
        ...(nonce ? { nonce } : {}),
      });
      response.json({ identityToken, name: `Dev ${person}` });
    });

    // Makes a pretend person Pro or free. Only works with the stand-in, and
    // only once that person has signed in at least once.
    router.post("/dev/plan", async (request, response) => {
      if (realBilling) {
        response.status(409).json({ error: { code: "real_billing", message: "RevenueCat is set up; buy in the Test Store instead" } });
        return;
      }
      const parsed = planRequest.safeParse(request.body ?? {});
      if (!parsed.success) {
        response.status(400).json({ error: { code: "bad_request", message: "provider is apple or google, plan is free or pro" } });
        return;
      }
      const { provider, person, plan } = parsed.data;
      const { rows } = await db.query<{ user_id: string }>(
        "select user_id from identities where provider = $1 and subject = $2",
        [provider, `dev-${person}`],
      );
      const userId = rows[0]?.user_id;
      if (!userId) {
        response.status(404).json({ error: { code: "not_found", message: "sign in as this person first" } });
        return;
      }
      if (plan === "pro") proAccounts.add(userId);
      else proAccounts.delete(userId);
      const decision = await refreshPlan(db, billing, userId);
      response.json({ userId, plan: decision.plan });
    });
  },
});

const server = app.listen(config.port, "127.0.0.1", () => {
  console.log(`fini DEV server on http://127.0.0.1:${config.port} — fake identities, not for production`);
  console.log(
    realBilling
      ? "fini Pro: checking plans with RevenueCat, Test Store purchases included"
      : "fini Pro: no RevenueCat key in .env.local; a stand-in answers. POST /dev/plan {provider, person, plan} switches a person",
  );
});

for (const signal of ["SIGINT", "SIGTERM"] as const) {
  process.on(signal, () => {
    server.close(() => void db.end().finally(() => process.exit(0)));
  });
}
