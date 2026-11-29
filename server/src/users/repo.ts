import type { VerifiedIdentity } from "../auth/providers.js";
import { PLAN_GRACE_MS } from "../billing/plan.js";
import { type Db, isUniqueViolation, type Queryable, withTransaction } from "../db.js";

/** A person's account as the app sees it. */
export interface UserView {
  id: string;
  displayName: string;
  email: string | null;
  /** "pro" only while a paid plan is in force. */
  plan: "free" | "pro";
  planExpiresAt: string | null;
  createdAt: string;
  /** The ways this person can sign in. */
  providers: string[];
}

interface UserRow {
  id: string;
  display_name: string;
  email: string | null;
  plan: "free" | "pro";
  plan_expires_at: Date | null;
  created_at: Date;
  providers: string[];
}

function view(row: UserRow): UserView {
  // A paid period that ended a while ago, with no renewal recorded since.
  const lapsed = row.plan_expires_at !== null && row.plan_expires_at.getTime() + PLAN_GRACE_MS <= Date.now();
  return {
    id: row.id,
    displayName: row.display_name,
    email: row.email,
    plan: row.plan === "pro" && !lapsed ? "pro" : "free",
    planExpiresAt: row.plan_expires_at?.toISOString() ?? null,
    createdAt: row.created_at.toISOString(),
    providers: row.providers,
  };
}

export async function findUser(db: Queryable, userId: string): Promise<UserView | null> {
  const { rows } = await db.query<UserRow>(
    `select u.id, u.display_name, u.email, u.plan, u.plan_expires_at, u.created_at,
            coalesce(array_agg(i.provider order by i.provider) filter (where i.provider is not null), '{}') as providers
       from users u
       left join identities i on i.user_id = u.id
      where u.id = $1
      group by u.id`,
    [userId],
  );
  return rows[0] ? view(rows[0]) : null;
}

async function signInOnce(db: Db, identity: VerifiedIdentity, name: string | null): Promise<string> {
  return withTransaction(db, async (client) => {
    const known = await client.query<{ user_id: string }>(
      `update identities
          set last_used_at   = now(),
              email          = coalesce($3, email),
              email_verified = case when $3::text is null then email_verified else $4 end
        where provider = $1 and subject = $2
        returning user_id`,
      [identity.provider, identity.subject, identity.email, identity.emailVerified],
    );
    const existing = known.rows[0]?.user_id;
    if (existing) {
      // Fill in what we didn't have; never overwrite a name the person may have changed.
      await client.query(
        `update users
            set email        = coalesce($2, email),
                display_name = case when display_name = '' then coalesce($3, '') else display_name end,
                updated_at   = now()
          where id = $1`,
        [existing, identity.email, name],
      );
      return existing;
    }

    const created = await client.query<{ id: string }>(
      "insert into users (display_name, email) values ($1, $2) returning id",
      [name ?? "", identity.email],
    );
    const userId = created.rows[0]!.id;
    await client.query(
      `insert into identities (user_id, provider, subject, email, email_verified)
       values ($1, $2, $3, $4, $5)`,
      [userId, identity.provider, identity.subject, identity.email, identity.emailVerified],
    );
    return userId;
  });
}

/**
 * Finds the account behind a verified identity, creating it on first sign-in.
 * Accounts are matched on the provider and its ID for the person, never on
 * email, so signing in with Apple and with Google gives two accounts for now.
 */
export async function signIn(db: Db, identity: VerifiedIdentity, name: string | null): Promise<string> {
  try {
    return await signInOnce(db, identity, name);
  } catch (error) {
    // Two first sign-ins raced; the other one created the identity.
    if (isUniqueViolation(error)) return signInOnce(db, identity, name);
    throw error;
  }
}

/**
 * Removes the account and everything tied to it, including its synced data.
 * Any Apple tokens it held are first moved to the revocation queue, in the
 * same transaction, and their queue IDs returned.
 */
export async function deleteUser(db: Db, userId: string): Promise<string[]> {
  return withTransaction(db, async (client) => {
    const { rows } = await client.query<{ id: string }>(
      `insert into apple_revocations (token, client_id)
       select apple_refresh_token, apple_client_id
         from identities
        where user_id = $1 and apple_refresh_token is not null and apple_client_id is not null
       returning id`,
      [userId],
    );
    await client.query("delete from users where id = $1", [userId]);
    return rows.map((row) => row.id);
  });
}
