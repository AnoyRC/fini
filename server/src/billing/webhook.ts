import { createHash, timingSafeEqual } from "node:crypto";
import { Router } from "express";
import { z } from "zod";
import type { Db } from "../db.js";
import { ApiError } from "../errors.js";
import { type Billing, refreshPlan } from "./plan.js";
import { RevenueCatError } from "./revenuecat.js";

// RevenueCat calls this when something happens to a subscription. The event
// is treated as a nudge and nothing more: for each fini account it names, the
// server re-reads RevenueCat and records what it finds. Nothing in the body
// is believed on its own, so a forged event can at worst cause a re-read.

export interface WebhookDeps {
  db: Db;
  billing: Billing | undefined;
  /** The value RevenueCat is set to send in its Authorization header. */
  webhookAuth: string | null;
}

const body = z.object({
  event: z.object({
    id: z.string().min(1).max(200),
    type: z.string().min(1).max(100),
    environment: z.string().max(40).nullish(),
    app_user_id: z.string().nullish(),
    original_app_user_id: z.string().nullish(),
    aliases: z.array(z.string()).nullish(),
    // Set on TRANSFER events: who lost the purchases and who gained them.
    transferred_from: z.array(z.string()).nullish(),
    transferred_to: z.array(z.string()).nullish(),
  }),
});

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_ACCOUNTS_PER_EVENT = 50;

function digest(value: string): Buffer {
  return createHash("sha256").update(value).digest();
}

/** Compares without leaking, through timing, how much of the secret matched. */
function sameSecret(given: string, expected: string): boolean {
  return timingSafeEqual(digest(given), digest(expected));
}

function authorized(header: string | undefined, expected: string): boolean {
  const given = (header ?? "").trim();
  if (sameSecret(given, expected)) return true;
  // Accept the value sent as a bearer token too.
  return /^bearer /i.test(given) && sameSecret(given.slice(7).trim(), expected);
}

/** Every ID in the event that could be a fini account. */
function accountIds(event: z.infer<typeof body>["event"]): string[] {
  const named = [
    event.app_user_id,
    event.original_app_user_id,
    ...(event.aliases ?? []),
    ...(event.transferred_from ?? []),
    ...(event.transferred_to ?? []),
  ];
  const ids = new Set<string>();
  for (const id of named) {
    if (id && UUID.test(id)) ids.add(id.toLowerCase());
  }
  return [...ids].slice(0, MAX_ACCOUNTS_PER_EVENT);
}

export function webhookRouter(deps: WebhookDeps): Router {
  const router = Router();

  router.post("/revenuecat", async (request, response) => {
    if (!deps.webhookAuth) {
      throw new ApiError(503, "billing_not_configured", "This server isn't set up to receive RevenueCat events.");
    }
    if (!authorized(request.get("authorization"), deps.webhookAuth)) {
      throw ApiError.unauthorized("invalid_webhook_auth", "This request didn't come from RevenueCat.");
    }

    const parsed = body.safeParse(request.body);
    if (!parsed.success) throw ApiError.badRequest("That isn't a RevenueCat event.");
    const event = parsed.data.event;

    // RevenueCat may deliver an event more than once. Note it, and stop if
    // an earlier delivery was already dealt with.
    const noted = await deps.db.query<{ processed_at: Date | null }>(
      `insert into billing_events (id, type, environment) values ($1, $2, $3)
       on conflict (id) do update set type = excluded.type
       returning processed_at`,
      [event.id, event.type, event.environment ?? null],
    );
    if (noted.rows[0]?.processed_at) {
      response.json({ received: true });
      return;
    }

    const ids = accountIds(event);
    const accounts =
      ids.length === 0
        ? []
        : (await deps.db.query<{ id: string }>("select id from users where id = any($1::uuid[])", [ids])).rows;

    if (accounts.length > 0) {
      if (!deps.billing) {
        throw new ApiError(503, "billing_not_configured", "This server can't read RevenueCat yet.");
      }
      for (const account of accounts) {
        try {
          await refreshPlan(deps.db, deps.billing, account.id);
        } catch (error) {
          if (error instanceof RevenueCatError) {
            // Anything but a 200 makes RevenueCat send the event again later.
            throw new ApiError(503, "billing_unavailable", "RevenueCat couldn't be read. Send this event again.");
          }
          throw error;
        }
      }
    }

    await deps.db.query("update billing_events set processed_at = now() where id = $1", [event.id]);
    response.json({ received: true });
  });

  return router;
}
