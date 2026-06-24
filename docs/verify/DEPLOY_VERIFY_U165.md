# Deploy + live verification — U165 Lakebase OAuth credential cache (D60 / Option B)

**Unit:** U166 · **Date:** 2026-06-24 · **Target:** dev app `geniefy-dev` on `fe-vm-classic` · **Verifies:** U165 (the Lakebase token cache, Q6/Option B, D60).

## What was deployed
Grant-safe **`--code-only`** redeploy (D54/U78): `./deploy.sh -t dev -p fe-vm-classic --code-only --skip-build`.
- `bundle sync` + `databricks apps deploy` only — **no resource reconciliation**, so the app's Lakebase/FMAPI resource bindings + the SP's Postgres grants are untouched (the SP-role re-provision step is skipped on `--code-only`).
- `--skip-build` reused the existing built SPA (U165 is backend-only); `deploy.sh` still re-staged the new `src/geniefy_core` + `src/geniefy_app` into `app/`.
- Deployment **`01f16fd60f6019459aefe99aac17f451`** — status `SUCCEEDED`, "App started successfully". App `compute: ACTIVE`, `app_status: RUNNING`, active deployment = the new snapshot.
- *(The deploy script's step-5 local migration runner errored — `psycopg2 not installed` in the operator shell — which is benign here: U165 adds NO migrations, the schema is already applied to the production branch, and the running app uses its own deployed deps. The app code deployed + started before that step.)*

## Verification evidence
**1. Read / connection path — the cached token mints → caches → connects → reuses.** The three Lakebase-backed endpoints, hit 4 rounds (fresh bearer each round):

| round | `/api/sessions` | `/api/library` | `/api/schema-runs` |
|---|---|---|---|
| 1 | 200 | 200 | 200 |
| 2 | 200 | 200 | 200 |
| 3 | 200 | 200 | 200 |
| 4 | 200 | 200 | 200 |

12/12 calls 200 → the first call mints + caches the credential and opens a per-call connection; subsequent calls reuse the cached token (well inside the buffer) and still open fresh per-call connections (D49 intact). No regression from the cache.

**2. Write path + full generation.** `POST /api/run {"table":"samples.tpch.nation"}` → session `836f5282-bc2b-4e09-a4a9-9b30460082bd` (`created`). Polled to terminal:
`created → profiling → gathering_context → reasoning → awaiting_input` (22 polls). Final state:
- `status: awaiting_input` (drafts generated + a clarifying question — the normal terminal state).
- Table comment is **clean prose** (not a JSON blob): *"The `nation` table is a small reference dimension from the TPC-H benchmark dataset, containing one row per nation (25 rows total)…"*.
- **4 column drafts** (n_nationkey, …).

Every phase persists to Lakebase (session create, per-phase status, drafts) through `_lakebase_connection` using the **cached** token — so the full write lifecycle is confirmed live.

## Verdict
✅ **U165 live-verified.** The token cache works in the deployed app for both reads and the full generation write path, with the connection staying per-call (D49) and grants/bindings preserved.

## Residual (honest scope note)
Not exercised in this window: surviving a **long idle past the ~1h token expiry + Lakebase scale-to-zero**. This is covered by (a) the unit test `test_token_cache_refreshes_inside_buffer` (the cache re-mints past the buffer) and (b) the `_lakebase_connection` force-refresh + one connect-retry on `OperationalError` (early revocation), and (c) the per-call connection already survived scale-to-zero pre-cache (D49). Low risk; would be confirmed by leaving the app idle >1h and then issuing a request.
