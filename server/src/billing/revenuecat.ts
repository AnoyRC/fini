import { z } from "zod";

// A small reader for RevenueCat's REST API v2. It asks one question: which
// subscriptions does this customer have? Field names follow the v2 reference
// (https://www.revenuecat.com/docs/api-v2).

/** A customer's subscription, reduced to what deciding a plan needs. */
export interface Subscription {
  /** RevenueCat's own verdict on whether this subscription gives access right now. */
  givesAccess: boolean;
  /** app_store, play_store, promotional, test_store, ... */
  store: string;
  /** "production" or "sandbox". */
  environment: string;
  /** When the current period ends; null if RevenueCat gives no date. */
  periodEndsAt: Date | null;
  productId: string | null;
  /** The identifiers (lookup keys) of the entitlements this subscription unlocks. */
  entitlements: string[];
}

export interface RevenueCatReader {
  /** Every subscription the customer has. An unknown customer has none. */
  subscriptions(customerId: string): Promise<Subscription[]>;
}

/** RevenueCat could not be read. The caller must leave the plan as it is. */
export class RevenueCatError extends Error {
  constructor(
    message: string,
    /** The HTTP status, or 0 when no answer came back at all. */
    readonly status: number,
  ) {
    super(message);
  }
}

const subscription = z.object({
  gives_access: z.boolean(),
  store: z.string(),
  environment: z.string(),
  current_period_ends_at: z.number().nullable().optional(),
  product_id: z.string().nullable().optional(),
  entitlements: z
    .object({ items: z.array(z.object({ lookup_key: z.string() })) })
    .nullable()
    .optional(),
});

const page = z.object({
  items: z.array(subscription),
  next_page: z.string().nullable().optional(),
});

export interface RevenueCatOptions {
  /** A v2 secret key that may read customers and subscriptions. */
  secretKey: string;
  projectId: string;
  /** Tests point this at a stand-in. The real server never sets it. */
  baseUrl?: string;
  timeoutMs?: number;
}

const MAX_PAGES = 5;

export function revenueCatReader(options: RevenueCatOptions): RevenueCatReader {
  const baseUrl = options.baseUrl ?? "https://api.revenuecat.com";
  const timeoutMs = options.timeoutMs ?? 8000;

  async function get(pathAndQuery: string): Promise<z.infer<typeof page> | null> {
    let response: Response;
    try {
      response = await fetch(baseUrl + pathAndQuery, {
        headers: { authorization: `Bearer ${options.secretKey}`, accept: "application/json" },
        signal: AbortSignal.timeout(timeoutMs),
        redirect: "error",
      });
    } catch (error) {
      throw new RevenueCatError(`no answer from RevenueCat: ${(error as Error).message}`, 0);
    }

    if (response.status === 404) {
      // RevenueCat has never seen this customer: they have bought nothing.
      await response.body?.cancel();
      return null;
    }
    if (!response.ok) {
      const detail = await response.text().catch(() => "");
      throw new RevenueCatError(
        `RevenueCat answered ${response.status}: ${detail.slice(0, 200)}`,
        response.status,
      );
    }

    const parsed = page.safeParse(await response.json().catch(() => null));
    if (!parsed.success) {
      throw new RevenueCatError("RevenueCat's answer was not in the expected shape", response.status);
    }
    return parsed.data;
  }

  return {
    async subscriptions(customerId) {
      const project = encodeURIComponent(options.projectId);
      const customer = encodeURIComponent(customerId);
      let next: string | null = `/v2/projects/${project}/customers/${customer}/subscriptions?limit=100`;
      const found: Subscription[] = [];

      for (let pages = 0; next !== null && pages < MAX_PAGES; pages += 1) {
        const result = await get(next);
        if (result === null) return [];
        for (const item of result.items) {
          found.push({
            givesAccess: item.gives_access,
            store: item.store,
            environment: item.environment,
            periodEndsAt: item.current_period_ends_at == null ? null : new Date(item.current_period_ends_at),
            productId: item.product_id ?? null,
            entitlements: item.entitlements?.items.map((entitlement) => entitlement.lookup_key) ?? [],
          });
        }
        // Only ever follow a path on RevenueCat's own API, never a full URL from the body.
        next = result.next_page?.startsWith("/v2/") ? result.next_page : null;
      }
      return found;
    },
  };
}
