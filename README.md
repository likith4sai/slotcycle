# SlotCycle

SlotCycle is a Hyderabad movie-ticket matching simulator. Explore a fictional catalog offline or start a private demo to switch between a ticket seeker and a holder. Publish an offer from your wallet, request a seat bundle and complete a simulated handoff. No real tickets, payments or transfers are involved.

[Product and UX](docs/SlotCycle_Phase_1_PRD_UX.md) · [Architecture](docs/SlotCycle_Phase_2_Architecture.md) · [Web checks](https://github.com/likith4sai/slotcycle/actions/workflows/checks.yml) · [Supabase checks](https://github.com/likith4sai/slotcycle/actions/workflows/local-database.yml)

## Quick start

Install Node 24.16 or a newer Node 24 patch, then run these commands in the project root.

```sh
npm ci --ignore-scripts
npm run dev
```

Open the local URL shown by Vite (normally http://127.0.0.1:5173). No credentials, Docker, or .env file are needed for this preview. Search for River Lights and choose two seats. Open the first result and press Escape. Try three seats to see the empty state. Clear filters to restore all six shows. Dates are relative to the session start, in Indian Standard Time.

## Verification

```sh
npm audit --audit-level=high
npm run check
npx playwright install chromium
npm run test:e2e
```

The check command runs ESLint, Node tests, the Phase 2 lock model, strict TypeScript and the Vite production build. Browser tests start the built preview on loopback ports 4189 and 4190 and close it afterwards. Build before running them. Use npm run format for safe ESLint style fixes and apply the checked-in EditorConfig settings. No standalone Prettier dependency. The output folder is apps/web/dist. To inspect that build, use npm run preview.

- apps/web/src/catalog.ts holds the fixture generation, cutoff and discovery rules. PostgreSQL enforces identity, price caps, deadlines and booking availability.
- tests/catalog.test.mjs covers the calendar, filtering, sorting and price display. It uses Node's built-in TypeScript support.
- tests/SlotCycle_Reservation_Model.mjs is the standalone scheduling model. It does not exercise PostgreSQL.
- tests/e2e/discover.spec.mjs checks browser behaviour at 320, 390 and 1440 pixels.
- docs contains the original product requirements and architecture baseline. These describe future features as well as current scope.
- The [web workflow](.github/workflows/checks.yml) checks builds, tests and dependencies on pushes and pull requests. Audit findings rated high or critical fail the job.

## Local Supabase checks

Use Docker with Linux containers and a disposable local Supabase project. Install the official Supabase CLI on PATH. CI pins CLI 2.122.1 and PostgreSQL 17. Run the Node and Chromium installation steps above first. The repository already includes the Supabase configuration. No initialization or hosted project link is needed.

For a fresh local stack, run these commands in the repository root.

```powershell
docker version
supabase --version
supabase start
npm run db:verify
node scripts/local-stack.mjs browser
npm run dev:local
```

The first start downloads images and applies migrations on an empty stack. If you already ran an earlier build locally, stop and restart the local services to load the changed Auth config, inspect migration history and apply pending migrations with `supabase migration up --local` before verification. Do not reset an existing database. To stop the development server press Ctrl+C, then use `supabase stop` when finished.

## Phase 4C · watches, matching and alerts

A watch saves a film, an IST day and an exact seat count. Use **Save watch** in Discover, even after an empty search. Check the prefilled fields, choose the latest acceptable start and set an optional total budget. Leave a selection group empty to allow all options. Select cinemas in preference order. Only selected cinemas qualify when the list is nonempty.

To try a zero-result search in a fresh private demo, switch to the holder. Save a watch for River Lights two days from today, one seat, 5–6 PM IST, with a ₹270 cap. Switch to the seeker and publish the one-seat River Lights booking. Switch back to the holder and open **Alerts**. A matching offer can be reviewed without requesting it. Request it explicitly, approve as the seeker, then confirm as the holder. Completing the handoff closes the linked watch only if its search criteria have not changed.

- PostgreSQL filters whole, contiguous sample bundles by movie, local day, time, cinema, language, format, budget and availability. Both time endpoints and the maximum total are inclusive. Ranking uses cinema order, preferred format, distance from preferred time, total, publication time and listing ID.
- **Watches** shows eligible matches. **Wallet** reports the distinct interested actor count per live offer. No search criteria or seeker names appear in that count.
- **Alerts** combines match suggestions with participant updates. Opening an alert marks it read. Muting a watch hides suggestions for that watch while booking updates stay active. A listing withdrawal, expired watch or incompatible edit removes the suggestion. The server rechecks eligibility before accepting a request.
- A unique watch-version and listing-version pair prevents duplicate suggestions. Writes create alerts and marketplace refreshes reconcile simultaneous changes or expired holds. The refresh runs on navigation, focus and visible 30-second polling. No background worker, email, push or SMS is required.

This iteration targets the small fictional catalog. Seat adjacency comes from the contiguous fixture generator. There is no imported seat map or real ticket verification.

## Phase 4B · wallet and discovery

Start the local stack and web app as above, then choose **Try demo**. Each guest gets an isolated six-booking scenario. Both personas can offer tickets and request someone else's booking.

1. In **Wallet**, choose **Create offer** on the unlisted River Lights booking. Try ₹270.01 to see the face-value limit. Set ₹215.50, review the seat bundle and publish.
2. Switch to the holder and open **Discover**. Clear any earlier filters. Search for River Lights, open the ₹215.50 result and choose **Request tickets**.
3. Switch back to the seeker. In **Activity**, review the incoming request and approve it.
4. Switch to the holder, open **Activity** and confirm the handoff. The booking stays allocated. Use **Reset demo** for another walkthrough.

The initial amounts and seats are fictional. An owner can change the price or withdraw an active offer. Either change closes outstanding requests. The owner must cancel a live hold before editing. Dates and time ranges use Indian Standard Time. The total budget and both time endpoints are inclusive. Each result represents one contiguous seat group.

The `marketplace` command returns owned bookings, other participants’ active listings and activity relevant to the current actor. Discovery filters the current snapshot locally and sorts by showtime, total, then listing ID. The page refreshes on focus and every 30 seconds while visible. Use the refresh control for immediate updates. The current snapshot is intended for a small synthetic catalog. Server pagination and larger-scale search are future work.

Every publication, edit and withdrawal runs under the same booking locks as approvals. The client saves a command key and intent in tab storage before sending. If the response is lost, **Retry safely** reuses the same key after reload. Only the current actor can replay it. Changing roles hides the previous actor’s data. Reset and sign-out discard demo state in the UI.

The [live browser test](tests/browser-local.mjs) covers publication with a lost response, guest isolation and the full request-to-confirmation journey. [API checks](tests/local-offer.mjs) exercise price validation, ownership, retries, stale versions, price edits and withdrawals. [Database checks](supabase/tests/database/wallet.test.sql) validate the shared scenario with two simulated member identities.

### How to verify guest isolation

See the Phase 3B [database and browser test run](https://github.com/likith4sai/slotcycle/actions/runs/51238642870) and the [clean install, audit and build](https://github.com/likith4sai/slotcycle/actions/runs/51238642843) for commit `198c26e`.

| Check | Evidence |
| --- | --- |
| `npm run db:verify` | pgTAP runs 5 schema checks, 21 identity checks, 12 offer checks and 6 wallet checks. It rolls back the test accounts. The HTTP test then runs against local Supabase Auth and PostgREST. |
| Two anonymous users | Private schemas and anonymous RPC access are denied. One guest cannot switch to another guest's actor or reset the other demo. |
| Concurrent resets | Two requests target the same demo. Exactly one succeeds. Stale scope and actor IDs fail. Signing out blocks reuse of the old token on the next identity request. |
| `node scripts/local-stack.mjs browser` | Two independent Chromium contexts at 390 and 1280 pixels verify role switching, reload, reset and sign-out. The other guest keeps the same role throughout. |

The HTTP and Chromium tests each create two anonymous users. Signing out ends their sessions. The Auth user rows remain until the disposable stack is discarded. CI runs these steps against a fresh database and removes its own containers and data after the job.

**No secrets in Git.** The helper captures local CLI status and passes the publishable key and loopback URL to the child process. If key autodetection fails, set VITE_SUPABASE_PUBLISHABLE_KEY in your shell to the local sb_publishable_ value. Do not copy the full status output into an issue or chat. For manual setup, use apps/web/.env.local with the public key and VITE_SUPABASE_URL=http://127.0.0.1:54321, then run npm run test:auth:local or npm run dev. Remove that optional file to return to the offline preview. Local builds accept loopback targets on port 54321. Keep the app at http://127.0.0.1:5173/ when testing OAuth.

### Optional Google login

Google is disabled until a developer configures a Google OAuth web client. Register the exact callback reported by the local Supabase Auth service (normally http://127.0.0.1:54321/auth/v1/callback). Put the following block in a local copy of supabase/config.toml. Use environment variables outside Vite for both Google settings.

```toml
[auth.external.google]
enabled = true
client_id = "env(SUPABASE_AUTH_EXTERNAL_GOOGLE_CLIENT_ID)"
secret = "env(SUPABASE_AUTH_EXTERNAL_GOOGLE_CLIENT_SECRET)"
skip_nonce_check = false
```

Set VITE_GOOGLE_LOGIN=true for the web app. Restart Supabase and Vite. Use Continue with Google, complete consent in the same tab, confirm Member appears and verify that no guest-only controls are visible. Check reload and sign-out. The app uses a one-use PKCE verifier and strips the callback parameters. Do not place OAuth secrets or privileged Supabase keys in a VITE_ setting.

### Access boundary

- Guests and members both use the `authenticated` database role. PostgREST verifies the token and supplies transaction-local claims. The restricted identity function checks the subject, session ID and boolean anonymous status against Auth through `private.current_subject`. An expired, suspended, deleted or signed-out identity cannot open a session. Only the signed provider claim can authorize Google membership. User-editable metadata grants no privileges.
- The `api` schema exposes `open_session`, `switch_demo`, `reset_demo` and the offer commands below. Restricted non-login roles execute the internal functions under forced row-level security. Clients get no table access. The public catalog remains synthetic and independent of actor state.
- A guest gets exactly two personas inside one private scope. Switching and resetting use the caller's own locked scope. A reset rotates the scope ID and invalidates earlier mutation targets. A repeated reset with the old ID fails closed. Reload after an uncertain response. A Google member gets one actor in the shared sample scope.
- The demo has a 24-hour idle deadline, extended by successful identity commands. Expired demos reject further use. Sign out and start a fresh demo. Access and refresh tokens live in per-tab sessionStorage, which is readable by same-origin scripts. Refresh happens before a command when necessary. Sign-out clears tab state even on network loss. Failed remote logout does not guarantee server revocation.
- Commands go directly to local GoTrue and PostgREST over fetch. No SDK or extra production package was installed. The mocked browser suite runs against a second loopback Vite instance on port 4190 with a fixture key. It cannot certify actual OAuth, SQL grants, RLS or HTTP compatibility.
- Keep this setup private. Before hosted use, test Google consent, enable bot protection and rate limits, implement safe cleanup of expired users and account deletion, and review token storage and database default privileges.

The [database workflow](.github/workflows/local-database.yml) runs on relevant pushes to main and on manual dispatch. It uses a disposable Linux runner with read-only repository access and no hosted Supabase credentials. The Google member tests use database fixtures. Live Google OAuth remains disabled until configured.

[Supabase configuration](https://supabase.com/docs/guides/local-development/cli/config), [database tests](https://supabase.com/docs/guides/database/testing), [anonymous users](https://supabase.com/docs/guides/auth/auth-anonymous), [Session revocation](https://supabase.com/docs/guides/auth/sessions), [Google provider](https://supabase.com/docs/guides/auth/social-login/auth-google), [PKCE](https://supabase.com/docs/guides/auth/sessions/pkce-flow), [PostgreSQL row security](https://www.postgresql.org/docs/17/ddl-rowsecurity.html).

## Phase 4A · single-booking reservations

The guest HTTP test runs the full handoff against Supabase. The website now supports single-offer reservations. The watch-to-offer flow is connected. Two-booking swaps remain future work.

### Offer commands

Call the `api` schema through PostgREST with an authenticated session. Pass `expected_scope` and `expected_actor` from the current identity. They guard against a stale tab after a reset or persona change. The server authorizes the caller again after waiting for locks.

| Command | Caller and effect |
| --- | --- |
| `demo_offer` | A guest can load one private two-seat fixture. The total is ₹450 against ₹500 face value. Reopening keeps the original show time. |
| `request_offer` | A seeker submits a listing ID and version. A repeated pending request returns its existing proposal. |
| `approve_proposal` | Only the holder can approve a proposal at its expected version. The same transaction closes competing requests, records events and queues alerts. |
| `confirm_reservation` | Only the original requester can complete a hold strictly before expiry. Its allocation stays exclusive. |
| `cancel_reservation` | Either participant can release an uncompleted hold. An eligible listing reopens without promoting another request. |
| `reservation_status` | Either participant can read current status and server time. Expired holds appear expired even when reconciliation has yet to run. |

For a mutation, send the target ID, `expected_version` and one UUID `command_key` per user intent. Reuse that key and the same input after an uncertain response. A replay returns the original result. Check current status separately. Reusing a key for different input returns `KEY_REUSED`.

A transaction locks the booking first, then the listing, affected proposals and hold. It reads the clock after lock waits. Holds end at the earlier of five minutes from approval and 15 minutes before the show. A booking-level unique index prevents double allocation. A deferred foreign key requires a matching allocation and release time at commit. A late confirmation commits expiry cleanup and returns `HOLD_EXPIRED`.

### Reproduce the database race

Run [Disposable Supabase checks](https://github.com/likith4sai/slotcycle/actions/workflows/local-database.yml) manually or push a relevant change. The job provisions an isolated database and discards it afterward. It raises the connection limit to 150 only inside the disposable CI container. Do not run the race on a shared or hosted database.

[The race test](tests/concurrency/offer_race.py) creates an owner, 100 synthetic members and 100 distinct pending requests through the SQL API. Each approval uses an independent connection and a distinct key under the authenticated role. The coordinator holds a booking lock until PostgreSQL reports all 100 sessions waiting. Every transaction must finish successfully at the transport layer.

The [first verified race](https://github.com/likith4sai/slotcycle/actions/runs/51241110128) recorded all 100 backends waiting, with zero transport errors or retries. The harness checks one hold, one allocation, one approval event, 99 closed conflicts, no pending requests and 100 receipts. Separate tests cover cancellation racing confirmation, concurrent replay and a request blocked until after cutoff. This measures database correctness under contention. The SQL race uses simulated claims. [The HTTP test](tests/local-offer.mjs) uses real local anonymous sessions.

## Reproducibility and limits

CI installs the locked dependencies on Linux with package scripts disabled. If you have an older checkout, refresh the installed dependencies with `npm ci --ignore-scripts`. Keep privileged keys outside Vite. The 182 modeled schedules still provide a separate design check. Hosted throughput, public sign-in and production deployment remain unverified.

See [Supabase CLI setup](https://supabase.com/docs/guides/local-development/cli/getting-started) and [Vite static deployment](https://vite.dev/guide/static-deploy.html).

### Phase 4D — Reciprocal swaps

Use the private demo's Last Mile bookings (holder: City Cinema, seeker: North Star). On each wallet, select **List for swap**, choose a time window and optionally rank acceptable cinemas, and publish. Switch roles as needed. Open Watches or Alerts to review a mutual match, propose it, then approve as the opposite role and confirm as the requester. No cash adjustment or issuer transfer is made.

Swap eligibility requires the same film, IST date, language, format, exact contiguous seat count and face value, with a different screening and both time/cinema preferences satisfied. A proposal captures both listing versions; editing or withdrawing closes affected pending proposals. Both legs share one hold, whose deadline is the earlier of five minutes and either show cutoff. Only the requester confirms; either participant cancels. Both legs reopen on expiry/cancellation if individually eligible. Deferred relational constraints forbid missing/extra legs and mismatched release keys; the existing exclusive booking index prevents double allocation.

Match alerts are deduplicated by both listing versions and reconciled on the existing bounded in-app refresh. There is no global assignment, payment, real admission, new service or subscription.

Validation: `supabase/tests/database/swap.test.sql` exercises matching, sale isolation, rollback, two-leg integrity, release, completion and replay. `tests/concurrency/swap_race.py --disposable` exercises actual overlapping proposals in two transactions, and the local browser harness covers the demo journey. These tests require the disposable Supabase stack; do not treat code checks or the abstract scheduler as SQL execution evidence.

## Phase 5A · Trust and safety

Open another person's offer, swap match or active request and choose **Report listing**. Select a reason and submit. One unresolved report per person and listing is allowed. Reports in a private demo stay there and disappear on reset or cleanup. Shared reports go to **Activity** for review, with the reported details and current state. The queue hides identity fields and excludes the moderator's own listings and reports. A report alone never takes down a listing.

A moderator chooses a reason to dismiss a report or confirm a removal. A newer version requires a fresh review. A removal closes pending proposals, cancels the hold and releases both sides of a swap together. Eligible counterpart listings reopen. Completed transactions stay final. Participants receive a neutral alert.

### Operator setup before public access

Use a dedicated SlotCycle Supabase project. Apply pending migrations locally with `supabase migration up --local`. Run the following operations only as the database operator. Assign a verified member by Auth UUID, and revoke access by deleting the same row. Never expose a privileged key in the web build.

```sql
-- Replace the placeholder with the verified member UUID.
insert into private.moderators(uid)
select id from auth.users where id = '<member-uuid>'::uuid and is_anonymous is false
on conflict do nothing;
-- To revoke, run separately
-- delete from private.moderators where uid = '<member-uuid>'::uuid;
```

**Delete account** requires confirmation. It closes open transactions and blocks application access immediately. The operator must run maintenance to remove the Auth user, sessions, watches, alert inbox, personal preferences and identity links. Anonymous booking history remains for counterparties. Expired demo scenarios are deleted together with their still-anonymous Auth users. Upgraded accounts survive.

Enable Supabase Cron on the dedicated project and schedule the following once as `postgres` before enabling sign-in. On a disposable local database use `select sc_internal.run_maintenance();` to run one batch. The migration does not enable a scheduler.

```sql
select cron.schedule('slotcycle-maintenance', '*/10 * * * *',
  $$select sc_internal.run_maintenance()$$);
```

Check job failures and the age of the oldest row in `private.deletion_requests`. A batch handles up to 25 expired scenarios and one queued member. It also prunes resolved reports after 30 days, shared command receipts after seven days and expired rate counters after a day. A receipt replay is guaranteed only within the retention period while the account is active.

Default limits per Auth user per minute are 5 reports, 6 demo creations/resets, 15 listing or watch saves, 20 requests or proposals and 180 other recorded actions. Replaying the same command key does not consume another slot. A throttled command rolls back and the UI shows a retry delay.

Before public use, configure and test bot protection on anonymous sign-in, Auth and gateway rate limits, approved OAuth redirects and hosted origin restrictions. Per-user write limits alone cannot prevent mass anonymous sign-ups. Hosted builds require an explicitly pinned origin, project and public Turnstile site key. Verify the moderator role, cleanup schedule and two-member flow in staging before enabling hosted access.

## Phase 5B · Interface and accessibility

The discovery page explains the simulated redistribution workflow, with visible search filters, prominent bundle totals and a clear watch action. The signed-in interface keeps role switching and account actions grouped separately from the five marketplace destinations. Mobile navigation retains its icons and active state. Empty states explain what to do next; paired swap legs are shown side by side only when space permits. Booking dialogs preserve their accessible names, keyboard dismissal and focus return. A skip link, focus rings, alert descriptions, a non-announcing reservation timer and reduced-motion handling support keyboard and assistive-technology use.

The original Phase 5B interface pass did not change the API. The frontend checks passed (18 unit tests, all 182 modeled schedules, lint and production build). The six focused Playwright browser cases passed at 320, 390 and 1440 CSS pixels using Chromium 158 as a temporary substitute because the pinned Chromium download was unavailable. They cover discovery, navigation, dialog keyboard interaction, filtering errors and demo session controls with mocked API responses. The live database/browser integration and hosted accessibility checks remain release gates, not claims of this frontend-only validation.

## Audit fixes and upgrade

Existing local stacks need the request lifecycle migration. Run the following from the repository root with Docker running and the Supabase CLI on PATH. Keep the existing database.

```sh
supabase start
supabase migration up --local
npm run dev:local
```

On Windows, if the CLI is in the SlotCycleTools folder from the initial setup, first run `$env:Path = "$env:LOCALAPPDATA\SlotCycleTools;$env:Path"` in the current PowerShell window. The offline preview uses `npm run dev`. The interactive build shows **Try demo**.

- Open a show and request it. Withdraw the request in Activity or switch to the holder and decline it. Both actions close just that request. Open Request history for the participant timeline.
- To try a swap, list Last Mile from each demo wallet with unrestricted times and cinemas. Open Watches to propose, switch roles to approve and return to confirm.
- Profile uses a tab-local preset alias and a per-role default for new watch alerts. Existing watches keep their own setting. Session storage retains interrupted editor values for up to 30 minutes. Reopen the same editor with the same account, actor and revision. Dismiss, save, reset or sign out to clear the applicable drafts. An expired guest cannot resume as a different guest.
- When marketplace reads fail, only fictional examples are shown. Retry the connection before continuing. If a write response is missing, use Retry safely to replay the same command key.
- Original generated poster art is served locally as four WebP files. No runtime image service or new npm dependency is required.

### Staging configuration

Build from the repository root with `npm run build` and serve `apps/web/dist` at the root of the HTTPS origin. Configure the public build variables listed in `apps/web/.env.example`. The project URL must be exactly `https://<20-character-project-ref>.supabase.co`. Set the identical ref in `VITE_SUPABASE_PROJECT_REF`, the exact HTTPS browser origin without a trailing slash in `VITE_SITE_ORIGIN`, and the public Turnstile site key in `VITE_TURNSTILE_SITE_KEY`. Unknown origins fall back to the preview. Never put a CAPTCHA secret, OAuth secret, database password or service key in the build.

Enable Turnstile enforcement in Supabase Auth with its server-side secret and allow the app hostname in Cloudflare. Verify a missing or invalid token is rejected by the hosted service. If using a CSP, allow the Turnstile script and frame on `https://challenges.cloudflare.com` and connections to the pinned project. Keep Google login off until the provider and exact callback allowlist are configured.

Before opening public access, validate the two-member flow with disposable staging accounts, moderation and deletion, scheduled maintenance, privacy of logs and recovery from backup. Check keyboard and zoom on target devices and run the timed usability exercise in the product plan. The simulation cannot verify actual admission, issuer transfer rules or real seating aisles.
