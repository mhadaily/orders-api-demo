# release-flow: Module 3 on the real .NET Orders API

No Azure DevOps, GitHub Actions or Azure run has been observed for these files.

## What this is
The Module 3 staging/promotion flow adapted to this repo's .NET Orders API. A baseline and a candidate (compile-time variant; the candidate rejects non-USD orders with 422) are built once as ZIPs with manifests, then staged, compared, routed and promoted with the course scripts.

## Layout
- `ci/build-release-pair.sh`, `ci/build_release_pair.py`: reproducible pair build (needs .NET SDK 10, Python 3).
- `ci/orders-release-pair.pipeline.yml`: new build pipeline; publishes artifact `orders-release-pair`. The existing `azure-pipelines.yml` is untouched.
- `release-flow/module-03-staging-and-comparing-releases/`: scripts, `orders-stage` and `orders-promote` pipelines, fixtures, runbooks.
- `release-flow/module-04-defining-validation-signals/`: the policy gate, query templates and renderer used by the release flow; `artifacts/` is git-ignored.

## Learner setup
1. `bash ci/build-release-pair.sh <empty-dir>` (set `SOURCE_REVISION` to the commit in pipelines).
2. Copy the four ZIP/manifest files into `release-flow/module-04-defining-validation-signals/artifacts/`.
3. `cd release-flow/module-03-staging-and-comparing-releases`, `cp .env.example .env`, fill the four names/URLs (never secrets), then follow `runbook.md`.
4. For pipelines: create the build pipeline from `ci/orders-release-pair.pipeline.yml`, the stage/promote pipelines from the module folder, the `gmb-orders-staging` environment, and upload the approved policy and your release record as Secure Files.

## Prerequisites and blockers
- **Runtime (blocker):** production AND staging must both report `DOTNETCORE|10.0` before a deploy to either. Coordinate any runtime change with the platform owner and a ready replacement; these scripts never change it. `scripts/01-check-runtime.sh` is read-only and blocks while either slot differs.
- **Telemetry:** needs `APPLICATIONINSIGHTS_CONNECTION_STRING` on both slots and an Application Insights component. Without it telemetry is off and the app still works.
- **NuGet:** hosted agents need access to `Microsoft.OpenTelemetry` 1.2.0. Restore on the hosted agent has not been verified.
- **Unverified:** ZIP-deploy startup of `Orders.Api.dll` on App Service, the stage/promote YAML in Azure DevOps, KQL against real telemetry.

## Query A (comparison) reproduction
Needs the Application Insights connection string on both slots and a Log Analytics workspace. After the owner-approved policy (with the filled telemetry section) is hashed and the candidate is staged:
1. `cd release-flow/module-04-defining-validation-signals`
2. `export RELEASE_RECORD=<your selected record>`
3. `python3 scripts/render_queries.py --start <UTC window start> --end <UTC window end, already past> --role gmb-orders-api a --policy-file ../module-03-staging-and-comparing-releases/validation-policy.md`
4. Paste the output into the workspace Logs blade. Use `c` first to see the raw rows and `b` for the by-operation view.

The renderer is read-only text substitution (Python stdlib; it uses `scripts/validate_telemetry_policy.py` beside it) and refuses an unapproved policy, a window outside the policy, or leftover placeholders. The queries read `AppRoleName` (`gmb-orders-api`, set in `Telemetry.cs`), `Properties["releaseId"]`, `Properties["orderCurrency"]`, `Name`, `ResultCode`, `Success`, `ItemCount`. Static inspection shows the .NET app sets the first two; the `Name` format (method/route), the 422 shown as unsuccessful, and the table names are not yet observed in a real workspace.

## GitHub alternative (staging only)
`.github/workflows/orders-release-pair.yml` builds the pair; `orders-stage.yml` stages and validates a chosen build run on a separate disposable target (environment `gmb-orders-staging`, Azure OIDC secrets, policy and record as base64 secrets). It does not do exposure or promotion. Not run.

## Not copied
`.env`, filled records, policy approvals, evidence, built ZIPs, caches.
