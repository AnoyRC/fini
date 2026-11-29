import { isDeepStrictEqual } from "node:util";

// The merge rule for sync. The app runs the same rule; both test suites check
// it against one list of cases kept in FiniCore
// (Tests/FiniCoreTests/Fixtures/sync-merge-cases.json).

/** The collections a device can sync, one per kind of row in the app. */
export const COLLECTIONS = ["profile", "category", "persona", "card", "trip", "rule", "entry"] as const;
export type Collection = (typeof COLLECTIONS)[number];

/** One record as it travels: a whole row of the app, keyed by its UUID. */
export interface Change {
  collection: Collection;
  /** Lower case. */
  id: string;
  /** Milliseconds since 1970. */
  updatedAt: number;
  deletedAt: number | null;
  data: Record<string, unknown>;
}

/** The two stamps the rule looks at. */
export interface Stamps {
  updatedAt: number;
  deletedAt: number | null;
}

/**
 * Whether the device's copy replaces the server's.
 *
 * A delete always wins and is final; otherwise the later `updatedAt` wins;
 * a tie goes to the server.
 */
export function deviceWins(server: Stamps | null, device: Stamps): boolean {
  if (server === null) return true;
  if (server.deletedAt !== null) return false;
  if (device.deletedAt !== null) return true;
  return device.updatedAt > server.updatedAt;
}

/** How far ahead of the server's clock a stamp may be. */
export const MAX_CLOCK_LEAD_MS = 5 * 60 * 1000;

/**
 * Pulls stamps from the future back to five minutes ahead of now, so a
 * device with a wrong clock can't win every merge for a year.
 */
export function clampStamps(change: Change, now: number): Change {
  const limit = now + MAX_CLOCK_LEAD_MS;
  return {
    ...change,
    updatedAt: Math.min(change.updatedAt, limit),
    deletedAt: change.deletedAt === null ? null : Math.min(change.deletedAt, limit),
  };
}

/** True when two copies of a record are the same in every way that matters. */
export function sameCopy(a: Change, b: Change): boolean {
  return a.updatedAt === b.updatedAt && a.deletedAt === b.deletedAt && isDeepStrictEqual(a.data, b.data);
}
