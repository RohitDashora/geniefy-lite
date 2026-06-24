# Customer-handover readiness review

**Unit:** U167 · **Date:** 2026-06-24 · **Bar:** D11 — geniefy-lite is a **shippable demo a customer clones, hardens, and runs in their own workspace**; D12 claims it is **"fully parameterized … no hardcoded workspace, catalog, schema, warehouse, Lakebase instance, or model endpoint."** This review checks that claim against reality and enumerates every gap blocking a customer's **clone → configure → deploy → run**.

## TL;DR

The "fully parameterized" claim is **currently false** in a few load-bearing places. A customer cloning the repo today would deploy a **hands-off Job that runs as *our* service principal**, and an **app pinned to *our* Lakebase endpoint**. Two HIGH gaps block a clean run; three MEDIUM make it error-prone; the rest is cleanliness. None of this is "harden it for prod" work (that's the customer's job per D11) — these are gaps in the *demo we ship*.

| # | Gap | Sev | Fix unit |
|---|---|---|---|
| H1 | `jobs-bundle/databricks.yml` hardcodes our SP UUID `bcc7089c…` ×3 (`run_as` + 2 `permissions`) | **HIGH** | U168 |
| H2 | `app/app.yaml` `GENIEFY_PG_HOST` = our FE-VM Lakebase host *literal*; DAB can't `${var}`-substitute `app.yaml` (D57/L3) | **HIGH** | U168 |
| **G1** | **`app/frontend/package-lock.json` pins all 341 deps to the internal `npm-proxy.cloud.databricks.com` and there's no `.npmrc` → `npm ci`/`npm install` fails offsite → `deploy.sh:102` dies before deploy** *(found by the U167 audit's completeness sweep)* | **HIGH** | U168 |
| **G2** | **`deploy_jobs.sh` has no `--host` and never passes a service-principal `--var`, and the README only shows the FE-VM variant → a customer can't deploy the hands-off Job to their workspace (compounds H1)** *(found by the U167 audit)* | **MEDIUM** | U168 |
| M1 | `databricks.yml` + `jobs-bundle/databricks.yml` var **defaults are FE-VM values** (host, warehouse, pg_host, catalog, lakebase_instance) — overridable, but a missed override silently targets *our* infra | **MEDIUM** | U168 |
| M2 | `.env.example` carries real FE-VM literals (host, endpoint, `fe-vm-classic`) instead of placeholders | **MEDIUM** | U168 |
| M3 | The **D12** decision asserts "fully parameterized / no hardcoded …" — contradicted by H1/H2/M1 until fixed. *(Correction per the U167 audit: the README itself makes NO such claim — it's honest; only **D12** does, so reconcile D12, not the README.)* | **MEDIUM** | U168 |
| L1 | Test fixtures hardcode `0336d1a2b47936b4` / `595f9dad…` (`tests/test_app_config.py`, `tests/test_store.py`) | LOW | U169 |
| L2 | `scripts/local_ui_preview.py` seeds `rd_classic_catalog` (local preview only) | LOW | U169 |
| L3 | `docs/verify/*` + `docs/design/GIT-READINESS-ANALYSIS.md` are internal deploy logs full of FE-VM identifiers (provenance, not customer docs) | LOW | U169 |

> **Completeness note (U167 audit, PASS-FINDINGS).** The independent audit verified all originally-stated findings AND caught two blockers this review first missed — **G1** (npm proxy lock, a *source-controlled* build blocker) and **G2** (`deploy_jobs.sh` has no customer path) — plus corrected M3's target (D12, not the README). All three are folded in above and into U168's scope. Lesson logged: a host/identifier sweep must include lockfiles (`package-lock.json` registry URLs), not just config.

## The HIGH gaps in detail

### H1 — the hands-off Job runs as our service principal
`jobs-bundle/databricks.yml` hardcodes `bcc7089c-deac-4f42-b125-4e5681c7d8c1` in **three** places: `run_as.service_principal_name` (line 18), bundle `permissions` (line 25), and the job `permissions` (line 71). A customer deploying the jobs bundle would reference an SP that doesn't exist in their workspace → deploy/permission failure, and it leaks our SP id. **Fix:** make it a bundle variable `service_principal_name` (dev `default` = the FE-VM SP for our convenience; the `prod`/customer path requires it via `--var`/override). Replace all three literals with `${var.service_principal_name}`.

### H2 — the app is pinned to our Lakebase endpoint, and `app.yaml` can't be parameterized by DAB
`app/app.yaml` sets `GENIEFY_PG_HOST: ep-blue-smoke-d2yetcmv…` as a **literal** (it's `REQUIRED` per `config.py`), because DAB cannot `${var}`-substitute into `app.yaml` env (D57/L3). The backend *prefers* a platform-injected `PGHOST` (the Lakebase resource binding) over this literal — but our Autoscaling-project binding doesn't reliably inject it (U77), so the literal is load-bearing. A customer thus gets *our* host unless they hand-edit `app.yaml`. **Fix:** `deploy.sh` already **resolves the live Lakebase endpoint host** (step 3 prints it and passes `--var pg_host`); have it also **write that resolved host into `app/app.yaml`'s `GENIEFY_PG_HOST`** before sync (a targeted `sed` on the deploy artifact). Then the committed value is just a default placeholder and every `deploy.sh` run (ours or a customer's) injects the correct host. Document the manual/binding alternatives for non-`deploy.sh` deploys.

## What is NOT a gap (by design, D11)
v1 is explicitly a *demo the customer hardens* — so **no HA, no fine-grained RBAC, no multi-tenancy, no secret rotation** is expected of us; that's the documented hardening handoff. The README should state the demo-grade boundary honestly, not pretend to be enterprise-ready. (The agent core, OBO apply, governed human-approved writes, hermetic tests, and the grant-safe deploy are all genuinely shippable.)

## Fix plan
- **U168** *(HIGH+MED — customer clone→deploy→run blockers)* —
  - **H1:** SP UUID → `${var.service_principal_name}` in `jobs-bundle/databricks.yml` (3 sites), dev `default` = the FE-VM SP.
  - **H2:** `deploy.sh` rewrites `app.yaml` `GENIEFY_PG_HOST` from the resolved Lakebase endpoint host before sync (it already resolves it for `--var pg_host`); commit a placeholder default + document the binding/manual alternatives.
  - **G1:** add `app/frontend/.npmrc` pointing at the public npm registry (`registry=https://registry.npmjs.org/`) so `npm ci` works offsite; the committed `package-lock.json` integrity hashes are registry-agnostic, so repointing the registry is sufficient (re-lock if needed).
  - **G2:** add a `--host` flag + a service-principal `--var` pass-through to `deploy_jobs.sh` (mirror `deploy.sh`); document the customer path in the README.
  - **M1/M2:** null/placeholder the env-specific `prod`-target var defaults so a missed override fails fast (keep dev defaults for us); `.env.example` → placeholders.
  - **M3:** reconcile the **D12** "fully parameterized / no hardcoded" claim with reality (append a refining decision once the above land — the README needs no change, it's already honest).
  - Verify: `bundle validate` (dev + prod, both bundles) + a dev redeploy still works.
- **U169** *(LOW)* — genericize test fixtures + the local-preview seed; mark/accept the internal `docs/verify/*` + `GIT-READINESS-ANALYSIS.md` as internal provenance (they don't block a run).
