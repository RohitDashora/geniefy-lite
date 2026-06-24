# Deploy + live verification — customer-handover fixes (U168/U169/U170)

**Unit:** U173 · **Date:** 2026-06-24 · **Target:** dev (`geniefy-dev` + `geniefy-jobs` on `fe-vm-classic`). Closes the deploy-time residuals of the U167 fixes.

## H2 — app.yaml host sentinel (U169): VERIFIED ✅
`./deploy.sh -t dev -p fe-vm-classic --code-only --skip-build`:
- deploy.sh resolved the live Lakebase endpoint host and logged *"filled app/app.yaml GENIEFY_PG_HOST with the resolved host for this deploy (sentinel restored on exit)"*.
- App deployment **SUCCEEDED** ("App started successfully") — i.e. it deployed with a valid (filled) host, not the sentinel.
- After exit: `app/app.yaml` is back to the sentinel `__GENIEFY_PG_HOST__` and `git status` shows it unchanged — the EXIT-trap restore works, tree stays clean.
- Grant-safe: "app code redeployed (resource bindings + grants untouched)".
- *(--skip-build because this machine cannot reach the public npm registry — see G1. The build is independent of the sentinel sed, which runs in the deploy step.)*

## No regression: VERIFIED ✅
Post-deploy, the Lakebase-backed endpoints returned **200 / 200 / 200** (`/api/sessions`, `/api/library`, `/api/schema-runs`) — proving the deploy.sh-filled host actually connects to Lakebase (so the sentinel mechanism is correct end-to-end, not just syntactically).

## H1 + G2 — jobs bundle SP variable + customer path (U168): VERIFIED ✅
`./deploy_jobs.sh -t dev -p fe-vm-classic` (no `--sp` → uses the dev default SP) → **"Deployment complete! — geniefy_schema_run deployed."** The bundle deploys with `run_as`/`permissions` resolved from `${var.service_principal_name}` (dev default = the FE-VM SP). This exercised — and caught — a real regression (see U174).

### Regression caught + fixed (U174)
The first jobs-deploy attempt failed: `deploy_jobs.sh: line 43: DEPLOY_VARS[@]: unbound variable` — `"${DEPLOY_VARS[@]}"` under `set -euo pipefail` on bash 3.2 (macOS) errors on an EMPTY array (the no-`--sp` path). U168's `bash -n` + `bundle validate` audit missed it (runtime-only). **U174** fixed it with the expand-or-nothing idiom `"${DEPLOY_VARS[@]+"${DEPLOY_VARS[@]}"}"`; the re-run then completed. This is exactly the class of bug live verification exists to catch.

## G1 — frontend public-registry build (U170): NOT live-testable here ⚠️ (offsite residual)
This machine **cannot reach the public npm registry** (`curl https://registry.npmjs.org/… → http_code=000`, instant fail — the corp network forces `npm-proxy.cloud.databricks.com`). So `npm ci` against the repointed public-registry lockfile can't be run here (and would destructively wipe `node_modules`). G1 stays **verified-by-construction** (lockfile `resolved` URLs repointed to `registry.npmjs.org` with intact integrity hashes + `.npmrc` confirmed resolving to public — U170, audited PASS); the live `npm ci` is a **customer-side / offsite** check by definition (a customer's network reaches public npm; ours doesn't).

## Summary
H1, H2, G2 + no-regression: **live-verified** on dev (grant-safe). G1: verified-by-construction, offsite-only live check. One regression (U174) found + fixed. The full `bundle deploy` (customer path) is validated by `bundle validate` (dev+prod) but NOT run on dev — a full deploy would reconcile resources and wipe the UI-added Lakebase/fmapi bindings (the reason `--code-only` exists); a customer's FRESH deploy provisions grants cleanly.
