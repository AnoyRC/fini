import express, { type RequestHandler, Router } from "express";
import { rateLimit } from "express-rate-limit";
import { z } from "zod";
import { caller, requireAuth } from "../auth/routes.js";
import type { Billing } from "../billing/plan.js";
import type { Config } from "../config.js";
import type { Db } from "../db.js";
import { ApiError } from "../errors.js";
import { currentUser } from "../users/current.js";
import { type Change, COLLECTIONS } from "./merge.js";
import { pullChanges, pushChanges } from "./repo.js";

// fini Pro backup and sync: "send my changes" and "give me changes since X".
// Only accounts the server itself has confirmed as Pro may use either.

export interface SyncDeps {
  config: Config;
  db: Db;
  billing: Billing | undefined;
  /** Sync requests one account may make each minute. 0 turns the limit off. */
  requestsPerMinute: number;
  /** The most records one account may hold. */
  recordLimit: number;
  log: (message: string, error?: unknown) => void;
}

/** The record format this server understands. */
export const SYNC_SCHEMA = 1;
export const MAX_CHANGES_PER_PUSH = 500;
export const MAX_RECORD_BYTES = 16 * 1024;
export const DEFAULT_PAGE = 500;
export const MAX_PAGE = 1000;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const stamp = z.number().int().min(0).max(Number.MAX_SAFE_INTEGER);

const change = z.object({
  collection: z.enum(COLLECTIONS),
  // Swift writes UUIDs in upper case and Postgres in lower; store lower.
  id: z
    .string()
    .regex(UUID)
    .transform((id) => id.toLowerCase()),
  updatedAt: stamp,
  deletedAt: stamp.nullable(),
  data: z
    .record(z.string(), z.unknown())
    .refine((data) => Buffer.byteLength(JSON.stringify(data)) <= MAX_RECORD_BYTES, {
      message: `a record's data may be at most ${MAX_RECORD_BYTES} bytes`,
    }),
});

const schemaVersion = z.number().int().min(1).max(10_000);

const pushBody = z.object({
  schema: schemaVersion,
  changes: z.array(change).max(MAX_CHANGES_PER_PUSH),
});

const pullQuery = z.object({
  after: z.coerce.number().int().min(0).max(Number.MAX_SAFE_INTEGER).default(0),
  limit: z.coerce.number().int().min(1).max(MAX_PAGE).default(DEFAULT_PAGE),
  schema: z.coerce.number().pipe(schemaVersion).default(SYNC_SCHEMA),
});

function firstProblem(error: z.ZodError): string {
  const issue = error.issues[0];
  if (!issue) return "The request could not be read.";
  const where = issue.path.length > 0 ? `${issue.path.join(".")}: ` : "";
  return `${where}${issue.message}`;
}

/** Lets a request through only for an account that is Pro right now. */
export function requirePro(deps: Pick<SyncDeps, "db" | "billing" | "log">): RequestHandler {
  return async (request, _response, next) => {
    const user = await currentUser(deps, caller(request).userId);
    if (!user) throw ApiError.unauthorized("invalid_access_token", "This account no longer exists.");
    if (user.plan !== "pro") {
      throw new ApiError(403, "pro_required", "Sync is part of fini Pro.");
    }
    next();
  };
}

export function syncRouter(deps: SyncDeps): Router {
  const router = Router();

  // Who is asking is checked before any body is read.
  router.use(requireAuth(deps));
  if (deps.requestsPerMinute > 0) {
    router.use(
      rateLimit({
        windowMs: 60_000,
        limit: deps.requestsPerMinute,
        keyGenerator: (request) => caller(request).userId,
        standardHeaders: "draft-8",
        legacyHeaders: false,
        message: { error: { code: "too_many_requests", message: "Too many sync requests. Wait a minute and try again." } },
      }),
    );
  }
  // A batch of changes is far larger than anything else the app sends, so
  // these routes read bodies of up to 1 MB. They are mounted ahead of the
  // general 16 kB reader.
  router.use(express.json({ limit: "1mb" }));
  router.use(requirePro(deps));

  router.get("/changes", async (request, response) => {
    const parsed = pullQuery.safeParse(request.query);
    if (!parsed.success) throw ApiError.badRequest(firstProblem(parsed.error));
    const result = await pullChanges(deps.db, caller(request).userId, parsed.data);
    response.json(result);
  });

  router.post("/changes", async (request, response) => {
    const parsed = pushBody.safeParse(request.body ?? {});
    // One bad change refuses the whole batch, so nothing is half-stored.
    if (!parsed.success) throw ApiError.badRequest(firstProblem(parsed.error));
    const conflicts = await pushChanges(deps.db, caller(request).userId, parsed.data.changes as Change[], {
      schema: parsed.data.schema,
      recordLimit: deps.recordLimit,
    });
    response.json({ conflicts });
  });

  return router;
}
