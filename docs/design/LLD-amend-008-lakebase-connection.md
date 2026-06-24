# LLD-amend-008 — Lakebase connection: pool + per-connection token mint (decision spike)

**Unit:** U163 · **Date:** 2026-06-24 · **Status:** SPIKE — recommendation pending human ratification (the D49 reversal is human-owned; see §6 + QUESTIONS Q6).
**Source:** U161 alignment review, gap #2 (`docs/APPKIT-ALIGNMENT.md`). **Touches:** `src/geniefy_app/api.py::_lakebase_connection`, `src/geniefy_app/store.py` (`_connection`, the injected `connect` factory), `src/geniefy_app/providers.py::lakebase_db_token`. **Supersedes (if ratified):** D49.

## 1. Problem

D49 (human directive: *"a fresh connection per call, never cached"*) fixed a real bug — a cached Lakebase connection went stale (Autoscaling scale-to-zero + ~1h OAuth-credential expiry → `psycopg2.InterfaceError: connection already closed`) and 500'd every later request. Per-call connect eliminated that entire failure class.

But the U161 review showed the **official Databricks standard** solves the same staleness *without* giving up connection reuse, so per-call connect is now the slower, off-standard choice:
- **`flask-postgres-app` (Autoscaling template):** a persistent `ConnectionPool` whose `connection_class = OAuthConnection(psycopg.Connection)` overrides `connect()` to mint a **fresh `generate_database_credential` token per new physical connection**. The pool never needs teardown; idle connections drop via `idle_timeout`.
- **AppKit `packages/lakebase`:** a persistent `pg.Pool` whose **password is a callback** returning a cached-or-refreshed OAuth token — 1h token life, **2-min refresh buffer**, single-flight dedup so a burst of connects triggers one token API call.

Both give **connection reuse *and* always-fresh credentials** — eliminating both the staleness D49 fixed *and* the per-call OAuth-mint + TCP/TLS-handshake overhead D49 introduced.

## 2. Current implementation (the change surface)

Connection acquisition is already behind a clean seam — this is why the migration is contained:
- `store.py` holds an injected `connect` factory and a `_connection()` context manager that, in prod, opens a fresh conn and closes it (D49); in tests, reuses an injected static conn.
- `api.py::_lakebase_connection(config)` is the prod factory: reads `PGHOST/PGPORT/PGDATABASE/PGUSER/PGSSLMODE` (binding-injected, preferred) or the `GENIEFY_PG_*` fallback, mints a token via `providers.lakebase_db_token(w, endpoint)`, and returns `psycopg2.connect(...)`.
- Queries throughout `store.py` use **`%s` placeholders** via `cursor.execute(sql, params)` — no `psycopg2`-only constructs (`execute_values`, `RealDictCursor`, `psycopg2.sql`) in the query layer.

**Implication:** the query layer is largely **portable to psycopg3** (psycopg3 supports `%s`), and the swap concentrates at the factory + `_connection()` seam — not a store-wide rewrite.

## 3. Option A (recommended) — persistent pool + per-connection token mint

Adopt the Autoscaling-template pattern with **psycopg3**:
- Add `psycopg[binary,pool]` (drop `psycopg2-binary`). Migrate `store.py`'s cursor usage to psycopg3 (mostly a no-op for `%s` execute; verify `RETURNING`/`fetchone`/`executemany` call sites — ~20 query sites, all `%s`).
- Replace the per-call factory with a process-wide `psycopg_pool.ConnectionPool(conninfo, connection_class=OAuthConnection, min_size=1, max_size=10, ...)` built once at `build_service` time.
- `OAuthConnection(psycopg.Connection).connect(...)` mints a fresh token per new physical connection via the existing `lakebase_db_token(w, endpoint)` (no new credential code).
- `store._connection()` becomes `with pool.connection() as conn:` (checkout/return) instead of open/close. The injected-conn test path is unchanged.
- **Why it's safe-ish:** every *new physical* connection gets a live credential (kills staleness); idle connections are reaped by `max_idle`; the pool bounds concurrency. This is Databricks' own published Autoscaling pattern.

**Cost:** psycopg2→psycopg3 swap (contained, but touches every query file + `migrations/run_migrations.py` + the `jobs-bundle/` staged copy) and **must be live-verified** against the real Autoscaling endpoint (scale-to-zero + token rotation can only be exercised live — exactly the regime D49 was born from).

## 4. Option B (lighter, honors D49) — cache the OAuth token, keep per-call connect

Keep D49's per-call `psycopg2.connect` (no pool, no psycopg3), but stop minting a fresh OAuth token on *every* call: cache the token in a small module/holder with a **TTL + ~2-min refresh buffer** (AppKit's constants) and a lock for single-flight refresh.
- **Removes** the per-call *token-mint* round-trip (a real cost) while preserving fresh connections.
- **Keeps** the per-call TCP/TLS handshake (the remaining overhead a pool would remove).
- **Does NOT reverse D49** (connections are still per-call/never-cached — only the *credential* is cached, which D49 didn't speak to) — so it likely needs no ratification, just care that a cached token can't outlive its validity (the buffer handles this; a connect that still fails on an expired token falls back to a forced refresh + one retry).
- Much smaller blast radius; no driver change; still live-verify, but lower risk.

## 5. Recommendation

**Two-step:** ship **Option B now** (low-risk, no D49 reversal, captures the token-mint savings) and treat **Option A as the target** once ratified + a deploy window exists for live verification. If only one is chosen, Option A is the standard-aligned end state but carries the driver migration + mandatory live-verify; Option B is the safe immediate win.

Either way, update `LEARNINGS.md` **L1** afterward — its current `fix` ("open per call") should record that the *better* pattern is pool + per-connection token mint (with token-cache as the lighter variant).

## 6. Why this is routed for ratification (not auto-applied)
D49 is a **human-directed, locked decision**. Option A reverses it and rewrites the most critical live path with no autonomous live-verification. Per the GOTM ratification ladder, that reversal is human-owned. Option B is compatible with D49 and could proceed without ratification, but is presented here for one decision. **No code changes until the human picks A / B / both / neither** — see QUESTIONS Q6. On ratification: a code unit per the chosen option (+ hermetic tests; the prod path is live-verified at the next deploy, per D27), then a decision entry (D60) recording the outcome.

## 7. Test + live-verify plan (for the eventual code unit)
- **Hermetic:** the injected-conn test path is unchanged; add a unit test that the pool factory builds a connection via `OAuthConnection` (Option A) / that the token cache returns a cached token within TTL and refreshes past the buffer (Option B) — both with a faked SDK, asserting one token-mint per *new connection* (A) or per *expiry window* (B).
- **Live (at deploy):** drive a real run, then **let the app idle past the Lakebase scale-to-zero + token-expiry window** and issue another request — it must succeed (the exact regression D49 fixed). Confirm `/api/sessions`·`/api/library`·`/api/run` stay 200 across the idle boundary.
