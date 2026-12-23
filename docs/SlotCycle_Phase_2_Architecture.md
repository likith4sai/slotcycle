# SlotCycle | Phase 2 engineering decisions

**22 December 2026 · Design baseline for the synthetic portfolio MVP**

Scope comes from SlotCycle_Phase_1_PRD_UX.md, version 0, acceptance criteria A01–A20. These are recommended decisions for implementation. No hosted project, production database, credentials or billable service was created. The only executable artifact at this stage is a standalone reservation model.

## 1. Choose one place to decide who gets a booking

Build a TypeScript single-page application and a PostgreSQL backend. PostgreSQL owns eligibility, price caps, expiry, matching, authorization and state transitions. The app issues one command to approve an offer or swap. Either every change commits or none does. Only synthetic holdings change. SlotCycle cannot invalidate an issuer's QR code.

    Cloudflare Pages • React / TypeScript / Vite
         ├─ static sample catalog and outage walkthrough
         ├─ Supabase Auth → Google account or anonymous guest
         └─ HTTPS + user JWT → Supabase Data API / rpc
                                  │
                         api · typed entry points
                                  │
                    private · transactional functions
                     ├─ inventory, watches and proposals
                     ├─ reservations and allocations
                     └─ receipts, events and notifications
                                  ↑
                      Postgres Cron · reconciliation

| Decision | Reason for choosing it | When to reconsider |
| --- | --- | --- |
| React + Vite over Next.js | All private inventory is session-specific. No per-request HTML or dynamic SEO is needed. Next.js can also export static content, but that alone gives this MVP little benefit. | Revisit when public pages need indexing for individual films and showtimes. |
| Supabase Auth + PostgreSQL RPC over a separate Node server | One network command gets one database transaction. A forwarding server would add a deployment and access boundary. Keep domain rules in versioned SQL and generate TypeScript contracts. | Add a TypeScript service for issuer secrets, signed callbacks, external queues or independent service scaling. Preserve one transaction per allocation. |
| PostgreSQL over a document store | Composite foreign keys, partial unique indexes, row locks and relational matching express the actual business constraints. | Tune query plans before adding caches or another store. |
| Cloudflare Pages for static assets | Keeps Phase 0 hosting, requires only a build folder and permits a read-only fallback when the database is paused. | If server routes become necessary, evaluate Workers with static assets. |
| In-app alerts with refresh on navigation, focus and bounded visible polling | Fewer moving parts. State is always checked on the server. | Consider live subscriptions only after measuring notification lag and egress. |

Keep one repository, one frontend build, one database and no always-on custom server. Use the same migrations and fixtures locally and remotely. Avoid service keys in browser builds.

## 2. Identity, guest isolation and access

| Caller | Allowed | Forbidden |
| --- | --- | --- |
| Public visitor | Browse a curated, static preview. Start a demo or sign in. | Private offers, watches and mutations |
| Guest | Use one private seeded scenario per anonymous session. Switch between its predefined actors. | Another session's records, shared records, admin actions or changing shared time |
| Google account | Own wallet, watches, proposals, reports and permitted shared sample listings | Guest role switches, other people's private resources and restricted administrative changes |
| Moderator | Review reports using a server-maintained role and a reason code | Granting one's own role, overriding allocations or viewing unneeded identity data |
| Maintenance job | Invoke limited reconciliation and retention routines | Interactive sessions or participant impersonation |

1. Anonymous sign-in creates a real Auth user with the authenticated database role. Check the verified anonymous claim and the Auth user ID on every guest entry point. Phase 3B resolves the signed subject through a private view of the matching active Auth session, so logout takes effect on the next request. Do not infer membership from the role name. Enable bot protection and rate limits before public guest access.
2. Create a private demo scope with owner UID, expiry, generation and whitelisted sample actors. Each actor belongs to only one scope. The server validates the actor choice against that scope. A persistent account has exactly one shared actor and no actor-switch parameter. Never trust request fields for user ID, role or time.
3. Reset replaces the guest scope. Reject old IDs and old generations. Hold a shared lock on the active scope while mutating. Reset takes the exclusive lock. Guest clock advancement is forward-only, per-scope and available only for synthetic demo scenarios. Age guests using wall time, never the simulated clock. After 24 hours idle reject access immediately. Purge records then remove stale anonymous Auth principals through restricted maintenance. Never delete an upgraded or non-anonymous identity.
4. Expose only the api schema, with selected invoker functions. Keep privileged implementation functions in a non-exposed schema. Revoke global default PUBLIC execution for the actual function-creating role and explicitly revoke existing grants. Allow only required calls, including internal calls reached by invoker wrappers. Every privileged function must independently enforce scope, actor and resource checks. Use a dedicated non-login, non-owner, non-BYPASSRLS role with narrowly granted rights, an empty search_path and fully qualified objects. Never rely on a wrapper alone for authorization.
5. Deny client table DML. Enable RLS on tenant data, enforce scope and ownership with explicit role policies, and test as actual guest, authenticated and unauthorized callers. Use restricted projections for listing details and demand counts. No raw watch rows for sellers. Only assigned participants can inspect a reservation. Sign-out clears cached identity, requests and sensitive drafts. Before public sign-ins implement deletion, including Auth revocation, closing live activity and anonymizing retained statistics.

## 3. Data model and enforceable rules

All mutable business records include scope_id. Give each scoped parent a primary or unique key on (scope_id, id). Include the scope in every child reference, even for notifications. All amounts are integer paise, all instants timestamptz. Display in Asia/Kolkata. Use immutable show and booking fixtures. Treat a schedule correction as a new fixture.

| Entity | Essential fields and relationships |
| --- | --- |
| scopes, actors | Kind, guest owner, generation, idle deadline, optional demo offset. Actors reference scope. Shared UID unique within shared scope. User-facing alias only. |
| films, venues, screenings | Catalog film and venue, auditorium, language, format, starts_at. Use future relative dates when seeding. Catalog is read-only. |
| bookings, seats | Booking belongs to one actor and one screening. Positive face_value, exact seat_count, adjacency. Unique seat by scope, screening, block, row and position. Validate count and block-contiguity when seeding. |
| listings | Booking, mode, total, state, version, publish timestamp, cutoff. Offer total between one paise and original value. Swap has no cash component. Active and held are live. |
| watches, swap_preferences | One saved requirement per watch or one preference set per swap listing. Film/date, language and format sets, time window, budget, seats, adjacency and ranked cinema choices. Use scoped foreign keys for ranked choices. |
| proposals | Immutable requester, recipient, target listing and optional counter-listing, captured listing versions, optional linked watch and version, state and closure reason. Unique pending sender/target and canonical unordered swap pair. |
| reservations | Unique proposal, status, approved_at, expires_at, confirmed_at. One row represents the entire transaction. |
| allocations | One booking per row per reservation. A release timestamp marks a cancellation or expiry. Completed allocations never release. |
| receipts | Scope, actor, command key, operation + canonical input, response, creation time. Unique per scope, actor and key across operations. |
| events, alerts | Append-only transition records and recipient inbox. Unique event per aggregate/version/action, unique alert per recipient and event. Match alerts also deduplicate by compatible pair and input versions. |
| reports, moderation log | Unique open report per reporter/listing. Decision includes moderator, reason, snapshot and time. Preserve no QR, reference, payment or private contact details. |

### Essential index contracts

Illustrative SQL for migration review. These fragments are not standalone migrations.

```sql
create unique index listing_live_booking on private.listings(scope_id, booking_id)
  where state in ('active','held');
create unique index allocation_exclusive on private.allocations(scope_id, booking_id)
  where released_at is null;
create unique index proposal_open_sender on private.proposals(scope_id, requester_id, target_id)
  where state = 'pending';
create unique index proposal_open_swap on private.proposals
  (scope_id, least(target_id, counter_id), greatest(target_id, counter_id))
  where state = 'pending' and counter_id is not null;
create unique index command_once on private.receipts(scope_id, actor_id, command_key);
create unique index one_reservation on private.reservations(scope_id, proposal_id);
create index due_holds on private.reservations(expires_at, scope_id, id)
  where status = 'held';
```

Reject identical swap legs and self-requests. Use composite FKs to bind allocation → listing + booking and booking → owner + screening. Use a deferred constraint trigger for final-state relationships: offer requires exactly its one booking, swap requires exactly its two distinct bookings, and released status must agree with the reservation. Completed bookings cannot be relisted. Check cross-table price and eligibility under lock. The exclusive index is the last defense against double allocation, even across listing versions. Never put current time in a partial index predicate. Persist state, index deadlines and check time explicitly.

## 4. Reservation protocol

The five-minute hold is a durable record. Never keep a database transaction open while a person decides. Use short commands at READ COMMITTED with explicit locking. All writers, including moderation and cleanup, follow the same order.

1. Verify caller and scope. Lock scope against reset, check actor rights and claim a command receipt. A concurrent duplicate waits on its unique key. On replay verify the same operation and normalized payload, then return the original outcome without another transition. Read current status separately. Do not replay data after access is revoked.
2. Discover immutable booking IDs from the proposal or reservation. Include both legs of any attached hold requiring reconciliation. Lock booking rows in ascending ID order with SELECT FOR UPDATE. Re-read links in a separate statement after waiting. If the required set expanded, abort and retry from the beginning. Never append a newly discovered lower ID to a partial lock set.
3. Lock participating listing rows in ID order, then all affected pending proposals in ID order, then reservations and linked watches in consistent order. Close conflicting proposals by changing only those proposal rows. Never lock unrelated counterpart bookings after taking proposal locks. Proposal creation also locks its participating bookings. Maintenance must not take a reservation lock first.
4. Recheck caller, status, captured versions, ownership, exact seat bundle, price, both directions of swap preferences and eligibility. Capture clock_timestamp() after lock waits for the guarded change. One final conditional time check defines the decision instant. Client clocks, transaction-start now() and timers cannot override the deadline.
5. Approve only if still eligible. Set expires_at to the least of decision time + 5 minutes and every participating show start minus 15 minutes. Insert the reservation and all allocations, change all involved listings to held, mark the winning proposal approved and close all conflicts. Persist events, alerts and receipt atomically. Roll back every change on an unexpected failure.
6. Confirmation comes only from the original requester. At decision time strictly before expiry, mark all held listings completed, preserve allocations permanently, close the linked watch if its version still matches and record one completion. At or after expiry, reconcile both legs and return an expired result. Either participant may cancel before completion. Removal releases the unaffected partner only if eligible. No automatic promotion of old proposals.
7. A late command that performs necessary expiry cleanup returns a typed domain result so the cleanup commits. Raising an exception would roll it back. Unexpected database faults roll back the entire command. Retry serialization failures or deadlocks with the same key, bounded jitter and a maximum of three attempts. For a lost response, replay the original command key before offering another action.

**Race example.** Two owners approve A+B and B+C. Both need B. The winner commits both allocation rows. The other transaction reloads B, observes a closed proposal or occupied booking, and exits without holding its free leg. A second unique constraint on listing alone would miss conflicts across replacement listings, hence the booking-level index.

**Expiry even with Cron disabled.** Never show an expired hold as reserved or allow its confirmation. Project the effective eligible state for both legs on reads. A new mutation first reconciles the old reservation under both locks. A minute job scans a bounded batch of due IDs without first locking reservations, then runs the same release logic in deterministic small transactions. One independent transaction per reservation via a separate dispatcher, or one candidate per SQL invocation if using only Cron. Do not assume a loop inside one function commits per item. Increase throughput only when measured backlog warrants it. Batch clean guest scopes separately. Show server time and refresh at deadline, reconnect and focus.

## 5. API contract

Use typed calls under /rest/v1/rpc/. Writes are POST requests to volatile functions. The JWT supplies identity. Each mutation takes a client-generated UUID command key and, for existing records, the expected version. Each logical retry reuses its original key. Store the request intent before sending. Never silently retry a changed price. Do not use separate browser writes to create the hold and its allocations.

| Function group | Required contract |
| --- | --- |
| start_demo, reset_demo, advance_demo | Idempotent bootstrap per guest. Subsequent actions check scenario generation. Fixture-only progression cannot change the real clock. |
| discover, listing_detail, matches | Scope from session. Validated filters, opaque cursor, bounded page, reasons, total, cutoff and server time. |
| publish_listing, revise_listing, withdraw_listing | Wallet booking and mode, amount or preferences. Editing closes pending proposals before incrementing version. |
| save_watch, close_watch | Valid local-day window, exact bundle, allowed options, optional budget. Duplicate watches must not inflate unique demand. |
| create_proposal, decline_proposal, withdraw_proposal | Target, optional counter or linked watch, versions. Repeated live proposal returns its current ID. |
| approve_proposal | Recipient only. Return reservation ID, effective deadline and affected listing versions. |
| confirm_reservation, cancel_reservation | Reservation and version. Restrict transition by participant and status. |
| activity, alerts, mark_read, report_listing, moderate_report | Private cursor pagination. Enforce report uniqueness and audited moderator role. |

Example payloads use shortened placeholder IDs.

```jsonl
{"proposal_id":"P7","expected_version":3,"command_key":"K1"}
{"ok":true,"reservation_id":"R2","status":"held","expires_at":"2027-01-03T12:05:00Z","version":1}
{"ok":false,"code":"STALE_VERSION","action":"refresh"}
```

The three lines are independent examples. Use domain outcomes for STALE_VERSION, NO_LONGER_AVAILABLE, HOLD_EXPIRED, KEY_REUSED and INELIGIBLE. Unauthenticated calls require sign-in. For another user's private resource respond as unavailable without confirming its existence. Rate limits return retry time. Transport errors remain separate from domain outcomes. Confirm unknown outcomes by receipt. Keep receipts for the advertised retry window, proposed 7 days for shared accounts or until guest deletion. Reject stale versions even after receipt pruning.

## 6. Matching and notifications

1. Query future screenings using film, start and venue indexes. Translate a local day to a half-open UTC day range, then apply inclusive allowed start times. Restrict active inventory by scope, mode, screening and exact seat count. Include adjacency, language, format, allowed venues, price ceiling, ownership, allocation and effective deadline.
2. Rank valid candidates lexicographically by cinema preference, format, distance from preferred time, total, publication and stable listing ID. Skip unset inputs. With no watch, use start, total, ID. For swaps verify both directions, same film/date/language/format/count/face value and different screening. Sort by summed cinema ranks, summed time differences and canonical pair ID. Explain actual matches. Never use arbitrary percentages.
3. Reuse the same predicate for forward discovery, reverse demand and approval. A linked watch is a discovery aid, not authority. Edited watches invalidate obsolete suggestions. Explicit proposals retain agreed listing terms. A watch that changed after a proposal must not close on the old handoff.
4. Compute matches on demand. Emit a durable change event in the publish/watch transaction. Match alert fan-out can run after commit, with retry and deduplication by recipient, watch/listing versions or sorted swap pair versions. Refresh matches on page open even if the job is down. This catches simultaneously created watches and listings which might otherwise miss each other. Transition notifications remain in the original transaction.
5. Start with at most 20 results per page. Sorting k shortlisted candidates costs O(k log k) before database optimizations. Do not compute all pairs globally. Inspect EXPLAIN ANALYZE on synthetic 1k and 10k listing datasets. Add indexes after measuring. The Phase 0 maximum matching simulation was an upper-bound exercise. The product suggests candidates and waits for consent. It never assigns a winner via global optimization.

## 7. Deployment and recovery

**Cost target** — ₹0 for a small demo within documented allowances. Cloudflare Pages lists 500 free builds per month and unmetered static requests. Supabase Free lists 500 MB database size and 5 GB egress. Low activity over a week can pause projects. These terms may change. Account eligibility, no-card setup, region, latency, OAuth redirects and hosted availability have not been tested.

| Risk | Operating decision |
| --- | --- |
| A recruiter visits a paused database | Ship an independent, static sample walkthrough in the frontend bundle. After an initial loading timeout show Retry and Explore read-only example. Disable writes and label the mode. Restore the project through the host dashboard, then run an authenticated smoke test. No artificial keep-alive traffic. |
| Storage, egress and guest churn | Review usage weekly. Investigate at 60% of either allowance and reduce polling, seed size and expired demo retention at 80%. These are proposed safeguards. Measure database size including indexes. Avoid continuous polling in hidden tabs. |
| Data loss | Keep migrations, relative-date fixtures and reset scripts in Git. Rebuild disposable demos from seed. Before shared-account use, automate encrypted off-site exports of necessary application data, exclude ephemeral guests, document Auth identity mapping and verify a restore into a disposable environment. Never commit dumps. Avoid promising recovery for provider-managed Auth from a public-schema dump. |
| Bad deployment | Migrate additively, test the previous frontend against the updated database, deploy new frontend, smoke test, then retire old contracts in a later release. Roll back frontend independently. Use a forward database fix or verified restore for destructive changes. |
| Observability | Record operation, anonymized correlation ID, outcome, latency, lock wait and retry counts. Monitor overdue holds, alert lag and failed guest cleanup. No raw JWT, contact details or ticket identifiers in logs. |
| Leaving the free tier | Re-evaluate when availability matters, after repeated quota pressure, or before any commercial launch. PostgreSQL tables and domain functions remain portable. Isolate session identity, role checks, RPC transport and scheduler setup so those adapters can be replaced. |

**Suggested layout**

```text
apps/web/src/            routes, UI, session, typed API client
apps/web/public/demo/    offline read-only synthetic scenario
supabase/migrations/     versioned DDL, grants, functions, jobs
supabase/seed.sql        deterministic synthetic inventory
supabase/tests/          constraints, RLS, transition assertions
tests/concurrency/       independent connection races and retries
tests/e2e/               browser workflows and accessibility
docs/decisions/          architecture decisions and recovery runbook
.github/workflows/       checks, migration tests and deploy steps
```

Use local Supabase with Docker for integration. Keep cloud deployment separate. Build the static site locally and in CI, publish the Vite dist directory, test direct navigation to a nested route and configure only exact OAuth return URLs for controlled environments. Only a public project URL and publishable key enter the web bundle. Keep database credentials and privileged keys in protected deployment secrets with least privilege. Never expose production secrets to preview branches.

## 8. Evidence and release gates

Run the companion file with Node, no package install required.

```shell
node SlotCycle_Reservation_Model.mjs
```

Observed locally with Node v24.16.0 on Windows.

```text
same: 2 completed schedules, 0 unsafe, 0 deadlocked
overlap: 6 completed schedules, 0 unsafe, 0 deadlocked
reversed: 2 completed schedules, 0 unsafe, 0 deadlocked
triangle: 42 completed schedules, 0 unsafe, 0 deadlocked
independent: 70 completed schedules, 0 unsafe, 0 deadlocked
mixed: 60 completed schedules, 0 unsafe, 0 deadlocked
Controls: 4 unsafe unlocked schedules, 2 deadlocked reverse-order branch(es)
Lifecycle: 1/100 serial approvals, retries, key conflict, no partial swap, durable completion passed
Boundaries: before/at/after earliest cutoff, five-minute timeout, reopening and cancellation passed
```

**Meaning of the evidence.** The model enumerates 182 complete schedules for six small combinations of exclusive booking locks, validation and atomic commit. “Unsafe” detects double allocation or an unprocessed disjoint candidate. Negative controls deliberately remove locking or use inconsistent ordering. The lifecycle checks inject time and execute approvals sequentially. They assume atomic updates. This is not a PostgreSQL benchmark, a proof for every workload or a test of the SQL implementation. Phase 4A adds a separate [PostgreSQL test](../tests/concurrency/offer_race.py). Its [first verified run](https://github.com/likith4sai/slotcycle/actions/runs/51241110128) observed 100 blocked approval transactions, one hold, one allocation, 99 closed conflicts and no pending requests. It covers single offers only.

| Phase 1 gate | Required test before claiming success |
| --- | --- |
| A01–A03, A17–A20 | Two independent guest browser contexts, failed backend, cross-session isolation, desktop/mobile, keyboard, sign-out, no contact or ticket inputs and timed usability study. |
| A04–A08 | Fixture matrix for inclusive budgets and time, rejected split bundles, stable ranking, reciprocal compatibility and concurrent watch/listing commits. |
| A09 | Seed one offer and 100 different valid pending requests. Dispatch 100 synchronized approval calls as the owner using distinct keys, an isolated database and independent transactions. Record actual pool concurrency, transport errors, retries and lock waits. Assert one held reservation and allocation, 99 closed conflicts, one approval event and no unresolved requests. Do not count connection failures as rejections. |
| A10, A12 | Race A+B against B+C, opposing orders, cancellation against confirmation and removal against a swap. Inject a failure after the first allocation insert. Verify rollback, zero orphan legs and no inconsistent final state. |
| A11, A13, A14 | Test exact deadlines, expiry while blocked on a row lock, stale listing versions, response loss after commit, simultaneous replay and reused keys with altered inputs. Run once with Cron disabled. |
| A15–A16 | Exercise actual PostgREST endpoints and direct table access as public, guest, shared user and moderator. Verify blocked forged roles, cross-scope IDs, private reads and admin-only actions. Test cleanup after a moderation removal. |

**Implementation order.** First prove a local database reset, scoped access and a one-booking exclusive allocation. Then wire one journey end to end: save a watch → publish an offer → match → request → approve → confirm → inspect history. Add two-leg swaps only after the one-booking race passes. Add moderation, recovery checks and hosted smoke tests before deployment. Real ticket transfer stays disabled pending separate issuer authorization and operational review.

## Sources checked

- [PostgreSQL row locking and deadlocks](https://www.postgresql.org/docs/current/explicit-locking.html), [transaction isolation](https://www.postgresql.org/docs/current/transaction-iso.html), [partial unique indexes](https://www.postgresql.org/docs/current/indexes-partial.html) and [clock functions](https://www.postgresql.org/docs/current/functions-datetime.html)
- [PostgREST request transactions](https://docs.postgrest.org/en/stable/references/transactions.html)
- [Supabase functions](https://supabase.com/docs/guides/database/functions), [Data API security](https://supabase.com/docs/guides/api/securing-your-api), [RLS](https://supabase.com/docs/guides/database/postgres/row-level-security) and [anonymous users](https://supabase.com/docs/guides/auth/auth-anonymous)
- [Supabase Cron](https://supabase.com/docs/guides/cron), [pricing](https://supabase.com/pricing), [production checklist](https://supabase.com/docs/guides/platform/going-into-prod) and [backups](https://supabase.com/docs/guides/platform/backups)
- [Cloudflare Pages limits](https://developers.cloudflare.com/pages/platform/limits/), [static asset pricing](https://developers.cloudflare.com/pages/functions/pricing/), [Vite deployment](https://vite.dev/guide/static-deploy.html) and [Next.js static exports](https://nextjs.org/docs/app/guides/static-exports)
