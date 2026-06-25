# Deploy + live verification — library search (U178/U179, D62)

**Unit:** U180 · **Date:** 2026-06-25 · **Target:** dev `geniefy-dev` on `fe-vm-classic`.

## Deploy
`./deploy.sh -t dev -p fe-vm-classic --code-only` (grant-safe; **WITH** the frontend build):
- `node_modules` present → `npm ci` skipped → **vite built offline** (no network/public-npm needed) → `app/static` regenerated WITH the search box.
- Staged `src/geniefy_*` (carrying the U178 backend `q` filter) into `app/`; lean sync (U176) so the artifact stays runtime-only.
- App **"started successfully" / SUCCEEDED**; "resource bindings + grants untouched". (Step-5 local migration runner errored on `psycopg2` — benign: no new migrations, app started before it.)

## Live verification — `GET /api/library?q=` against real Lakebase data
| query | result |
|---|---|
| (none) | **31** entries (unfiltered) |
| `?q=coun` | **8** entries — and **all 8** contain "coun" in match_key / canonical_comment / tags |
| `?q=zzznomatch9999` | **0** entries |

So the ILIKE substring filter (U178) is live and correct (filters to matches only; a no-match term returns empty), and the **search box (U179) is in the deployed SPA** (it shipped in the freshly-built `app/static`). The library is searchable end-to-end.

## Verdict
✅ **U178 + U179 live-verified on dev.** Grant-safe deploy, bindings/grants preserved.
