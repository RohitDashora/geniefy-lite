# Alignment review — geniefy-lite vs. the Databricks App standard

**Unit:** U161 · **Date:** 2026-06-23 · **Reviewed against:** [`databricks/appkit`](https://github.com/databricks/appkit) (the Node/React App SDK) and [`databricks/app-templates`](https://github.com/databricks/app-templates) (the official starter templates). Both repos were cloned and read; our `app.yaml`, `databricks.yml`, `app/main.py`, `src/geniefy_app/api.py::_lakebase_connection`, `store.py::_connection`, `providers.py`, and `identity.py` were checked against them.

## TL;DR — verdict

geniefy-lite is **strongly aligned with the load-bearing Databricks App conventions** and needs no rearchitecture. The platform contracts we depend on — `app.yaml` (`command` + `env`/`valueFrom`), the DAB bundle shape (`resources.apps`, `source_code_path`, `dev`/`prod` targets, `sync` include/exclude), the resource-binding env model, OBO via `X-Forwarded-*` with the service principal as the default identity, and async-background + frontend polling for long work — all match the official templates.

Three real gaps stand out, ranked:

| # | Gap | Severity | Action |
|---|---|---|---|
| 1 | **No `manifest.yaml`** — every official template ships one (declares resource dependencies; OBO templates also declare `user_api_scopes`). We have none. | **HIGH** (it's the one universally-present file we're missing; also where the `sql` OBO scope belongs) | Add `manifest.yaml` — candidate unit |
| 2 | **Lakebase connection diverges from the standard** — we open a *fresh connection per call* (D49); the standard keeps a **pool whose credential is minted per new physical connection**. Theirs gives connection reuse *and* fresh creds. | **MEDIUM** (ours is correct but slower + non-standard; theirs is strictly better) | Revisit D49 — candidate unit |
| 3 | A few scaffolding niceties (`.env.example`; psycopg2→psycopg3 if we adopt #2). | **LOW** | Optional |

**D42 is reconfirmed.** AppKit is definitively **TypeScript/Node-only** (zero `.py` files; pnpm/turbo workspace; Express + React runtime). It cannot host our hermetic Python agent core (D1/D2), so there is nothing to *adopt wholesale* — but several of its **patterns** are worth borrowing (below). The Python `app-templates` are the directly-applicable standard.

## Dimension-by-dimension

| Convention | Databricks standard | geniefy-lite | Verdict |
|---|---|---|---|
| **`app.yaml`** | Array-form `command`; `env` list with `value` (literal) / `valueFrom: "<resource>"`; bind on `:8000` | `command: [uvicorn, main:app, --host 0.0.0.0, --port 8000]`; `env` with `value` + `valueFrom: sql-warehouse` | ✅ **Aligned** |
| **Resource → env binding** | `valueFrom: postgres`/`database` injects `PG*`; `valueFrom: sql-warehouse` → `DATABRICKS_WAREHOUSE_ID` | `valueFrom: sql-warehouse` for the warehouse; `_lakebase_connection` reads `PGHOST/PGUSER/PGDATABASE/PGSSLMODE` (with `GENIEFY_*` fallback) | ✅ **Aligned**, with one deviation (next row) |
| **Lakebase host** | Injected via the `postgres`/`database` resource binding (no literal host) | **Hardcoded `GENIEFY_PG_HOST` literal** (D57) because the app `database` binding doesn't resolve Autoscaling *projects*, and DAB can't `${var}`-substitute `app.yaml` env | ⚠️ **Deviation, justified** — documented limitation; see gap #1/#2 |
| **`databricks.yml`** | `bundle.name`; `resources.apps.<key>` (`name`, `source_code_path`, bound `resources`); `dev`/`prod` targets; sync | All present + `sync.include/exclude`, `variables`, a `geniefy_setup` migrate job | ✅ **Aligned** (we don't duplicate the `config:` command/env block inside the bundle — optional in templates; `app.yaml` is our single source per D33) |
| **`manifest.yaml`** | **Every template ships one**: `version: 1`, `name`, `description`, `resource_specs[]` (each `<type>_spec.permission`); OBO templates additionally declare top-level `user_api_scopes` | **Absent** | ❌ **Gap #1** |
| **Lakebase connection** | Persistent **`ConnectionPool` (2–10)** + OAuth-token refresh — provisioned: time-based pool teardown; **Autoscaling: a `Connection.connect` subclass mints a fresh token per new physical connection** (`flask-postgres-app`). AppKit: `pg.Pool` + **password *callback*** + single-flight refresh + 2-min expiry buffer | **Fresh `psycopg2.connect` per operation, no pool, no caching** (D49) — token minted per call via `lakebase_db_token` | ⚠️ **Gap #2** — correct, but slower + non-standard |
| **Auth / OBO** | Read `X-Forwarded-Access-Token`/`-User`/`-Email`; per-request user `WorkspaceClient(token=…)`; SP is the default; declare `user_api_scopes: [sql]` | `identity.py` reads exactly those headers; `make_obo_sql_execute` → `WorkspaceClient(host, token=access_token)`; SP for everything else (D48); OBO scoped to the apply write only | ✅ **Aligned** (scope is documented in prose U78, not yet in a manifest — folds into gap #1) |
| **Long-running work** | `LongRunningAgentServer` (`databricks-ai-bridge[agent-server]`): `background=true` → 202 → persist to Lakebase → poll, or resume the stream from a `sequence_number` cursor | In-process background task → flip DB status → frontend polls `GET /sessions/{id}` (D18); state is serializable + resumable (D17) | ✅ **Aligned in architecture** (we hand-rolled what their base class packages; same shape) |
| **Warehouse cold-start** | AppKit `ensureWarehouseRunning`: auto-start STOPPED warehouse, poll w/ backoff + single-flight + SSE status | Rely on Serverless Starter auto-start-on-query (D28) + `_await_terminal` polling (U145/U146) | ✅ Acceptable (serverless auto-starts); AppKit's streamed status is a nicety, not required |
| **Retry / backoff** | AppKit centralizes exp-backoff + full-jitter + 429/5xx-only retry across all calls | `LLMClient` has exactly this on the LLM path (D47) | ✅ **Aligned** on the path that needs it |
| **Project layout** | Advanced templates: `pyproject.toml` (hatchling + `[project.scripts]`), `.env.example`, `README`/`AGENTS.md`/`CLAUDE.md`, `.github/workflows/deploy.yml`, `agent_server/`, `scripts/` | `src/geniefy_core` + `src/geniefy_app` (hermetic, `PYTHONPATH=src`), `requirements*.txt`, `deploy.sh`/`deploy_jobs.sh`, `README`, `CLAUDE.md` | ✅ **Aligned / arguably cleaner** (hermetic, fully tested core). `requirements.txt` is the valid Tier-1 convention; pyproject is not required. Minor: no `.env.example` |
| **SQL driver** | psycopg **3** (`psycopg[binary,pool]`) + `psycopg.sql.Identifier`; **no SQLAlchemy** | psycopg**2**; bound parameters / no string interpolation | ✅ Safe; psycopg3 is the modern choice and is the natural move *if* we adopt gap #2's pool |

## The gaps, in detail

### Gap #1 — add a `manifest.yaml` (HIGH)
Every official template — simple and advanced — ships a `manifest.yaml`. It's what the *Create-an-App-from-a-Template* flow and the platform read to know the app's resource dependencies (so they can be selected/provisioned and wired to `valueFrom`), and it's the canonical home for **`user_api_scopes`**. We declare resources only inside `databricks.yml` and document the `sql` OBO scope in prose (U78). For a shippable demo (D11), a `manifest.yaml` makes geniefy-lite installable through the standard template path and formalizes the OBO scope. Representative shape we'd add:

```yaml
version: 1
name: "geniefy-lite"
description: "Agent that documents Unity Catalog tables (AI/Genie-ready comments)."
resource_specs:
  - name: "sql-warehouse"
    description: "Warehouse for profiling + the comment-apply write path."
    sql_warehouse_spec: { permission: "CAN_USE" }
  - name: "postgres"
    description: "Lakebase Autoscaling working store."
    postgres_spec: { permission: "CAN_CONNECT_AND_CREATE" }
  - name: "serving-endpoint"
    description: "FMAPI Claude endpoint for generation."
    serving_endpoint_spec: { permission: "CAN_QUERY" }
user_api_scopes:
  - "sql"   # OBO apply (U78/D48) — write comments on-behalf-of the user
```

> **Note on the `serving-endpoint` spec:** it's aspirational. Today generation reaches FMAPI via the `GENIEFY_MODEL_ENDPOINT` *literal* (in-platform FMAPI, D4/D28), **not** a bound serving-endpoint resource — so include that `resource_spec` only if generation is moved to a bound endpoint. `sql-warehouse` and `postgres` map to real bindings/usage today.

### Gap #2 — revisit the Lakebase connection (MEDIUM; revisit D49)
D49 chose *fresh-connection-per-call* because a cached connection went stale (Autoscaling scale-to-zero + ~1h OAuth expiry → `InterfaceError`). That fix is **correct** but the official standard has a more refined answer that solves staleness *without* giving up connection reuse:

- **`flask-postgres-app` (the Autoscaling template):** a persistent `ConnectionPool` whose `connection_class` is an `OAuthConnection(psycopg.Connection)` overriding `connect()` to mint a **fresh `generate_database_credential` token per new physical connection**. The pool never needs teardown — every new connection gets a live credential; idle ones drop via `idleTimeoutMillis`.
- **AppKit `packages/lakebase`:** identical idea — a persistent `pg.Pool` with the password as a **callback** that returns a cached-or-refreshed OAuth token (1h life, **2-min refresh buffer**, single-flight dedup so a burst of connects triggers one token call).

Both give us connection reuse (eliminating our per-call OAuth + connect overhead) *and* always-fresh credentials (eliminating the staleness D49 was fixing). This is the **single highest-value technical adoption**. Implementation note: psycopg2 has no password callback, so this is the natural moment to move to **psycopg3** and use `ConnectionPool(..., connection_class=...)` (or a `configure`/`connection` factory) to replicate `OAuthConnection`. Our own `LEARNINGS.md` L1 captured "open per call" — the standard shows the better pattern; worth updating L1's `fix` after adopting.

> This revises a **human-directed** decision (D49), so it's a *recommendation to revisit*, not an automatic change. The per-call approach is not wrong — it's just slower and off-standard.

### Gap #3 — minor scaffolding (LOW)
- **`.env.example`** — templates ship one for local dev; we configure via `app.yaml` + bindings. A small `.env.example` documenting the `GENIEFY_*`/`PG*` vars would help a cloner run locally.
- **psycopg2 → psycopg3** — only worth doing as part of gap #2.
- Everything else (pyproject vs requirements, `agent_server/` vs `src/` layout, shell orchestrator vs `[project.scripts]`) is a valid stylistic difference, not a gap. Our hermetic `src/` core is a strength.

## Patterns worth borrowing from AppKit (without adopting AppKit)
These are TS in AppKit but translate cleanly to our FastAPI core, in priority order:
1. **Pool + per-connection OAuth credential provider** (gap #2) — the big one.
2. **OBO identity carried via `contextvars`** — AppKit threads SP-vs-user through `AsyncLocalStorage` so resource accessors pick the right client automatically. We extract `RequestIdentity` only at `/apply` (D48 refinement), which is simpler and sufficient for our single OBO call site — adopt `contextvars` only if OBO ever spreads beyond apply.
3. **Per-user pools + token-fingerprint invalidation** — only relevant if we ever do per-user Lakebase RLS (we don't; Lakebase is SP-only per D48). Not needed now.
4. **OTel spans on external calls + identity in cache keys** — nice observability; D8 already commits us to MLflow tracing — worth confirming that's wired and considering OTel spans on the SQL/token paths.

## What NOT to change
- **The stack** (Python core + FastAPI + React) — D42 reconfirmed; AppKit can't host the Python core.
- **Async-background + poll** (D18) — matches the standard's architecture; `LongRunningAgentServer` is for OpenAI-Responses-style conversational agents, not our pipeline. Rearchitecting onto it would be high-cost, low-gain.
- **The hermetic `src/` core + `requirements.txt` + `deploy.sh`** — clean, fully tested, and a valid template tier.

## Recommended follow-on units (for the human to pick)
- **U162** *(HIGH)* — add `manifest.yaml` (resource_specs + `user_api_scopes: [sql]`); cross-check against `databricks.yml`.
- **U163** *(MEDIUM)* — spike + decide: adopt the Autoscaling pool + per-connection token-mint pattern (psycopg3 `ConnectionPool` + `OAuthConnection`), revisiting D49; update LEARNINGS L1 if adopted.
- **U164** *(LOW)* — add `.env.example`.
