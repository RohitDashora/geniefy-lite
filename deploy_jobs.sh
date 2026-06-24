#!/usr/bin/env bash
#
# geniefy-v3 — deploy the hands-off schema-run Job (SEPARATE bundle, D54/U119).
#
# Deployed INDEPENDENTLY of the app bundle: this bundle's only resource is the job, so its
# `bundle deploy` never reconciles (and never wipes) the app's Lakebase/fmapi bindings + SP grants
# (the grant-safety reason the app uses `--code-only`, U77/U78/D48). Stages the agent core +
# entrypoint into jobs-bundle/ (mirroring deploy.sh's app staging) so the bundle is self-contained.
#
#   Dev (FE-VM):  ./deploy_jobs.sh -t dev -p <cli-profile>
#   Customer:     ./deploy_jobs.sh -t prod -p <profile> --host https://<workspace> --sp <app-sp-application-id>
# --host exports DATABRICKS_HOST (DAB auth fields can't ${var}-interpolate); --sp overrides the
# service_principal_name bundle var (the Job's run_as + grants) — REQUIRED for a customer, whose app
# SP differs from the FE-VM dev default (U168/G2).
set -euo pipefail

TARGET="dev"; PROFILE=""; HOST=""; SP=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -t) TARGET="$2"; shift 2;;
    -p) PROFILE="$2"; shift 2;;
    --host) HOST="$2"; shift 2;;
    --sp) SP="$2"; shift 2;;
    -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0;;
    *) echo "unknown arg: $1" >&2; exit 1;;
  esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JB="$ROOT/jobs-bundle"
[[ -n "$HOST" ]] && export DATABRICKS_HOST="$HOST"
DBX=(databricks); [[ -n "$PROFILE" ]] && DBX+=(-p "$PROFILE")
# Override the app-SP var when given (else the bundle's dev default applies).
DEPLOY_VARS=(); [[ -n "$SP" ]] && DEPLOY_VARS+=(--var "service_principal_name=$SP")

echo "[jobs] staging agent core + entrypoint into jobs-bundle/ (gitignored build artifacts)"
rm -rf "$JB/geniefy_core" "$JB/geniefy_app" "$JB/schema_run_entry.py"
cp -R "$ROOT/src/geniefy_core" "$ROOT/src/geniefy_app" "$JB/"
cp "$ROOT/jobs/schema_run_entry.py" "$JB/"
find "$JB/geniefy_core" "$JB/geniefy_app" -name __pycache__ -type d -prune -exec rm -rf {} + 2>/dev/null || true

echo "[jobs] bundle deploy (geniefy-jobs, target ${TARGET}) — independent of the app bundle (grant-safe)"
( cd "$JB" && "${DBX[@]}" bundle deploy -t "$TARGET" "${DEPLOY_VARS[@]+"${DEPLOY_VARS[@]}"}" )
echo "[jobs] done — geniefy_schema_run deployed. The app trigger (POST /api/schema-runs) runs it."
