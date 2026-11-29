import type pg from "pg";
import { type Db, type Queryable, withTransaction } from "../db.js";
import { ApiError } from "../errors.js";
import { type Change, type Collection, clampStamps, deviceWins, sameCopy } from "./merge.js";

interface RecordRow {
  collection: Collection;
  id: string;
  seq: string;
  updated_at: string;
  deleted_at: string | null;
  data: Record<string, unknown>;
}

// Postgres bigints come back from `pg` as strings. They are turned into
// numbers here, at the edge, so the merge rule never compares text.
function toChange(row: RecordRow): Change {
  return {
    collection: row.collection,
    id: row.id,
    updatedAt: Number(row.updated_at),
    deletedAt: row.deleted_at === null ? null : Number(row.deleted_at),
    data: row.data,
  };
}

const key = (collection: string, id: string) => `${collection}/${id}`;

/** Refuses a device whose record format is older than one the account has seen. */
function checkSchema(accountSchema: number, requestSchema: number): void {
  if (requestSchema < accountSchema) {
    throw new ApiError(409, "upgrade_required", "Update fini on this device to keep syncing.");
  }
}

/** Creates the account's counter row if it is missing, then locks it. */
async function lockAccount(client: pg.PoolClient, userId: string): Promise<{ seq: number; schema: number }> {
  await client.query("insert into sync_accounts (user_id) values ($1) on conflict (user_id) do nothing", [userId]);
  const { rows } = await client.query<{ seq: string; schema: number }>(
    "select seq, schema from sync_accounts where user_id = $1 for update",
    [userId],
  );
  return { seq: Number(rows[0]!.seq), schema: rows[0]!.schema };
}

export interface PullResult {
  changes: Change[];
  cursor: number;
  more: boolean;
  /**
   * Goes up each time the account's synced copy is deleted (see
   * retention.ts). A device that last synced under a different number sends
   * everything it has again.
   */
  epoch: number;
}

/**
 * Every record whose latest number is above `after`, in order, deleted ones
 * included. A record appears once, in its latest form.
 */
export async function pullChanges(
  db: Queryable,
  userId: string,
  options: { after: number; limit: number; schema: number },
): Promise<PullResult> {
  const account = await db.query<{ schema: number; epoch: number }>(
    "select schema, epoch from sync_accounts where user_id = $1",
    [userId],
  );
  checkSchema(account.rows[0]?.schema ?? 1, options.schema);
  const epoch = account.rows[0]?.epoch ?? 1;

  const { rows } = await db.query<RecordRow>(
    `select collection, id, seq, updated_at, deleted_at, data
       from sync_records
      where user_id = $1 and seq > $2
      order by seq
      limit $3`,
    [userId, options.after, options.limit + 1],
  );
  const more = rows.length > options.limit;
  const page = more ? rows.slice(0, options.limit) : rows;
  const last = page.at(-1);
  return {
    changes: page.map(toChange),
    cursor: last ? Number(last.seq) : options.after,
    more,
    epoch,
  };
}

export interface PushOptions {
  schema: number;
  /** The most records one account may hold. */
  recordLimit: number;
  now?: number;
}

/**
 * Runs the merge rule on each change and stores the ones the device wins.
 * Returns the server's copy of every record where the server won, unless the
 * two copies are the same.
 *
 * Everything happens in one transaction with the account's counter row
 * locked, so two pushes to one account take turns and their numbers are
 * committed in order. A reader that has seen number 6 will never later find
 * a 5 it missed.
 */
export async function pushChanges(db: Db, userId: string, changes: Change[], options: PushOptions): Promise<Change[]> {
  const now = options.now ?? Date.now();
  return withTransaction(db, async (client) => {
    const account = await lockAccount(client, userId);
    checkSchema(account.schema, options.schema);
    if (options.schema > account.schema) {
      await client.query("update sync_accounts set schema = $2 where user_id = $1", [userId, options.schema]);
    }

    // The server's current copies of everything in the batch.
    const stored = new Map<string, Change>();
    if (changes.length > 0) {
      const { rows } = await client.query<RecordRow>(
        `select r.collection, r.id, r.seq, r.updated_at, r.deleted_at, r.data
           from sync_records r
           join unnest($2::text[], $3::uuid[]) as wanted (collection, id)
             on wanted.collection = r.collection and wanted.id = r.id
          where r.user_id = $1`,
        [userId, changes.map((change) => change.collection), changes.map((change) => change.id)],
      );
      for (const row of rows) stored.set(key(row.collection, row.id), toChange(row));
    }
    const held = new Set(stored.keys());

    // Decide each change in order. A record sent twice in one batch is
    // judged against whichever copy won before it.
    const winners = new Map<string, Change>();
    for (const incoming of changes) {
      const change = clampStamps(incoming, now);
      const at = key(change.collection, change.id);
      const current = stored.get(at) ?? null;
      if (deviceWins(current, change)) {
        stored.set(at, change);
        winners.set(at, change);
      }
    }
    const conflicts: Change[] = [];
    const reported = new Set<string>();
    for (const incoming of changes) {
      const at = key(incoming.collection, incoming.id);
      if (winners.has(at) || reported.has(at)) continue;
      const kept = stored.get(at)!;
      if (!sameCopy(kept, clampStamps(incoming, now))) {
        conflicts.push(kept);
        reported.add(at);
      }
    }

    if (winners.size === 0) return conflicts;

    const newRecords = [...winners.keys()].filter((at) => !held.has(at)).length;
    if (newRecords > 0) {
      const { rows: counted } = await client.query<{ count: string }>(
        "select count(*) from sync_records where user_id = $1",
        [userId],
      );
      if (Number(counted[0]!.count) + newRecords > options.recordLimit) {
        throw new ApiError(403, "record_limit", "This account holds as many records as sync allows.");
      }
    }

    // The winners take the next numbers, in the order they arrived.
    let seq = account.seq;
    const list = [...winners.values()];
    await client.query(
      `insert into sync_records (user_id, collection, id, seq, updated_at, deleted_at, data)
       select $1, w.collection, w.id, w.seq, w.updated_at, w.deleted_at, w.data::jsonb
         from unnest($2::text[], $3::uuid[], $4::bigint[], $5::bigint[], $6::bigint[], $7::text[])
              as w (collection, id, seq, updated_at, deleted_at, data)
       on conflict (user_id, collection, id) do update
          set seq        = excluded.seq,
              updated_at = excluded.updated_at,
              deleted_at = excluded.deleted_at,
              data       = excluded.data`,
      [
        userId,
        list.map((change) => change.collection),
        list.map((change) => change.id),
        list.map(() => (seq += 1)),
        list.map((change) => change.updatedAt),
        list.map((change) => change.deletedAt),
        list.map((change) => JSON.stringify(change.data)),
      ],
    );
    await client.query("update sync_accounts set seq = $2 where user_id = $1", [userId, seq]);
    return conflicts;
  });
}
