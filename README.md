# SlotCycle

A movie-ticket matching project for Hyderabad. **Phase 3B** adds opt-in local guest and Google identity to the read-only fictional catalog. No real ticket inventory, payments, reservations or hosted connections. The matching and handoff design lives in docs.

## Quick start

Use Node 24.16 or a newer Node 24 patch. In the project root:

```sh
npm ci --ignore-scripts
npm run dev
```

Open the local URL shown by Vite (normally http://127.0.0.1:5173). No credentials, Docker, or .env file are needed for this preview. Search for River Lights and choose two seats. Open the first result and press Escape. Try three seats to see the empty state. Clear filters to restore all six shows. Dates are relative to the session start, in Indian Standard Time.

## Verification

```sh
npm run check
npx playwright install chromium
npm run test:e2e
```

The check command runs ESLint, Node tests, the Phase 2 lock model, strict TypeScript and the Vite production build. Browser tests start the built preview on loopback ports 4189 and 4190 and close it afterwards. Build before running them. Use npm run format for safe ESLint style fixes and apply the checked-in EditorConfig settings. No standalone Prettier dependency. The output folder is apps/web/dist. To inspect that build, use npm run preview.

- apps/web/src/catalog.ts holds the fixture generation, cutoff and discovery rules. The future backend must repeat all authoritative validations.
- tests/catalog.test.mjs covers the calendar, filtering, sorting and price display. It uses Node's built-in TypeScript support.
- tests/SlotCycle_Reservation_Model.mjs is the standalone scheduling model. It does not exercise PostgreSQL.
- tests/e2e/discover.spec.mjs checks browser behaviour at 320, 390 and 1440 pixels.
- docs contains the original product requirements and architecture baseline. These describe future features as well as current scope.
- .github/workflows/checks.yml is prepared for push and pull request checks. It has no deployment or secrets.

## Phase 3B · local identity checks

Prerequisites: a running Docker Desktop Linux engine, a current official Supabase CLI v2 executable on PATH and a disposable local SlotCycle project. Node 24 runs the integration harness without another database driver. This repository contains a config already. Do not run init or link a remote project.

From the repository root on a fresh installation:

```powershell
docker version
supabase --version
supabase start
npm run db:verify
npm run dev:local
```

The first start downloads images and applies migrations on an empty stack. If you already ran Phase 3A locally, stop and restart the local services to load the changed Auth config, inspect migration history and apply pending migrations with `supabase migration up --local` before verification. Do not reset an existing database. To stop the development server press Ctrl+C, then use `supabase stop` when finished.

**What counts as verified:** both database test files must pass (5 baseline + 10 identity assertions), then the two-guest HTTP test must print PASS. This test creates two temporary anonymous identities, checks session reuse and isolation, switches personas, resets one demo, rejects stale requests and signs out both sessions. It does not delete the Auth users. Use a disposable local project. A full browser check should then open the page in two independent browser profiles, switch roles in one and verify that the other is unaffected.

**No secrets in Git.** The helper reads only the publishable key from captured local CLI status for the child process. If key autodetection fails, set VITE_SUPABASE_PUBLISHABLE_KEY in your shell to the local sb_publishable_ value. Do not copy the full status output into an issue or chat. For manual setup, use apps/web/.env.local with the public key and VITE_SUPABASE_URL=http://127.0.0.1:54321, then run npm run test:auth:local or npm run dev. Remove that optional file to return to the offline preview. Only loopback targets on port 54321 are accepted. Keep the app at http://127.0.0.1:5173/ when testing OAuth.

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

- Anonymous auth and a Google account both use the authenticated database role. Authorize using auth.uid(), the boolean is_anonymous claim, the server-owned provider and scope membership. Ignore user-editable metadata.
- The exposed api schema provides open_session, switch_demo and reset_demo. A restricted non-login role runs the internal function against forced RLS policies. Clients get no table access. The public catalog remains synthetic and independent of actor state.
- A guest gets exactly two personas inside one private scope. Switching and resetting use the caller's own locked scope. A reset rotates the scope ID and invalidates earlier mutation targets. A repeated reset with the old ID fails closed. Reload after an uncertain response. A Google member gets one actor in the shared sample scope.
- The demo has a 24-hour idle deadline, extended by successful identity commands. Expired demos reject further use. Sign out and start a fresh demo. Access and refresh tokens live in per-tab sessionStorage, which is readable by same-origin scripts. Refresh happens before a command when necessary. Sign-out clears tab state even on network loss. Failed remote logout does not guarantee server revocation.
- Commands go directly to local GoTrue and PostgREST over fetch. No SDK or extra production package was installed. The mocked browser suite runs against a second loopback Vite instance on port 4190 with a fixture key. It cannot certify actual OAuth, SQL grants, RLS or HTTP compatibility.
- Do not expose this development setup publicly. Before enabling hosted use, test with real providers, configure bot protection and rate limits, implement safe cleanup of expired anonymous users and profile deletion, check session revocation and harden browser token handling. Review global default privileges in the baseline migration. The account shell does not implement inventory writes, reservations or real transfers.

The manual Disposable Supabase checks workflow is intended for a fresh GitHub runner, without a hosted project or project secrets. It has not run here. Pin a tested CLI build after the first successful live run.

References: [Supabase configuration](https://supabase.com/docs/guides/local-development/cli/config), [database tests](https://supabase.com/docs/guides/database/testing), [anonymous users](https://supabase.com/docs/guides/auth/auth-anonymous), [Google provider](https://supabase.com/docs/guides/auth/social-login/auth-google), [PKCE](https://supabase.com/docs/guides/auth/sessions/pkce-flow), [PostgreSQL row security](https://www.postgresql.org/docs/17/ddl-rowsecurity.html).


## Reproducibility and limits

Dependencies are locked to npm registry URLs. The initial Windows build used locally cached packages with scripts disabled. ESLint 9 is an older unsupported development dependency. Run an online dependency audit and update lint tooling once registry access is available, then repeat all checks. Independent clean Linux installation, hosted CI, Supabase runtime, authentication, real database concurrency and deployment remain unverified. Do not put privileged keys into VITE_ variables.

See [Supabase CLI setup](https://supabase.com/docs/guides/local-development/cli/getting-started) and [Vite static deployment](https://vite.dev/guide/static-deploy.html).
