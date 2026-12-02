# Deploying the Orders API with slots

`deploy.sh` stages a built release pair to the `staging` slot, validates it, optionally routes a small
sample of production traffic, promotes by slot swap and verifies production. The pair
(`orders-baseline` / `orders-candidate`) comes from `ci/build-release-pair.sh` and is published by
`ci/orders-release-pair.pipeline.yml` or `.github/workflows/orders-release-pair.yml`.

Pipelines: `ci/orders-stage.pipeline.yml` and `ci/orders-promote.pipeline.yml` (Azure Pipelines; the
staging deployment uses `gmb-orders-staging`; both production exposure and the
later swap use `gmb-orders-production`), and
`.github/workflows/orders-stage.yml` (staging only). `azure-pipelines.yml` (orders-api-ci) also builds the pair and, with `deployStaging=true`, stages its candidate through the same script.

Safety checks: both slots must report the required stack (`DOTNETCORE|10.0` by default; the script
never changes it); both ZIPs must match their manifests and the pair's `source-commit.txt` must equal
`EXPECTED_SOURCE` (the selected artifact's source commit); URLs must match the hosts Azure reports for the app;
production must serve the baseline before staging; mutations need `CONFIRM_MUTATION=yes`; promotion
needs staging to serve the candidate with a matching `/release/build`, and a live routing rule needs
`LIVE_RULE_REVIEWED=yes`. The promote pipeline adds a manual approval between sample and swap.

Further guards: every mutating command (`stage`, `route`, `promote`, `verify-production`,
`seed-baseline`, `rollback`) needs `APPROVED_TARGET=<RESOURCE_GROUP>/<APP_NAME>` supplied separately from those
values (pipeline parameter `approvedTarget`, GitHub variable `APPROVED_TARGET`). It is a typed string the script
compares; it does not prove the owner approved the target. `stage` refuses a staging slot that is not a verified
baseline (marker AND matching `/release/build`) unless `STAGING_OVERWRITE_APPROVAL=<reference>` is set, and always
refuses to redeploy over an existing candidate. `route` re-verifies both build reports and the fixed order on
staging first, fails if the fixed sample does not include both known releases or returns an unknown marker,
and attempts to clear and verify routing on a route/sample failure without hiding the failure.
If cleanup fails or cannot be verified it prints a manual-containment instruction.
Routing output that is not a recognised list is
treated as unreadable: `promote` always stops on it, and a readable live rule needs `LIVE_RULE_REVIEWED=yes`.

Direct-slot probe versus ordinary routed request: while a percentage rule is live, a plain request to the
production hostname can be served by the staging slot (that is what the allocation does). The identity, build,
health and business guards in `check-promote`, `promote`, `check-route`, `expose`, `sample` (its preflight) and
validation therefore send App Service's `x-ms-routing-name=self` cookie to the production host, which selects the
production slot, so they test the slot they name. The staging host needs no cookie. The 100 sample requests are the
opposite on purpose: ordinary requests with no cookie, no cookie jar and no retry-until-green. The pin does not clear or
weaken anything: a production slot that really runs the candidate, or the wrong build, is still refused, and a live
rule still needs `LIVE_RULE_REVIEWED=yes`. Known warning: an active rule can make an unpinned manual check look like
a candidate in production; use the cookie (`curl -H 'Cookie: x-ms-routing-name=self' ...`) for a direct read.

Seed and rollback (explicit, one action each, never retried; they poll read-only afterwards):
`CONFIRM_MUTATION=yes SEED_APPROVAL=<ref> bash deploy/deploy.sh seed-baseline production|staging` and
`CONFIRM_MUTATION=yes ROLLBACK_APPROVAL=<ref> bash deploy/deploy.sh rollback`. Approval references are typed
strings, not verified. Rollback requires no live routing rule, production = candidate and staging = baseline
(both with matching build reports), then swaps once and checks production serves the baseline.
`seed-baseline production` overwrites the live app; seeding requires a readable, inactive routing rule.
There is no pipeline for seed or rollback.

Manual use: set `RESOURCE_GROUP APP_NAME PRODUCTION_URL STAGING_URL APPROVED_TARGET PAIR_DIR EXPECTED_SOURCE`, then
`bash deploy/deploy.sh <check-runtime|stage|validate-staging|route|promote|verify-production>`.

## Checking an already-completed swap without repeating it

If a swap completed but a later probe failed, **do not rerun promotion**.
With `RESOURCE_GROUP APP_NAME PRODUCTION_URL STAGING_URL PAIR_DIR EXPECTED_SOURCE`
set for the retained pair, run:

```bash
bash deploy/deploy.sh validate-production
```

This command only reads Azure routing and application endpoints. It never clears
routing, deploys or swaps, and needs neither mutation-confirmation variable.
It fails if routing is active or unreadable; an authorized operator must resolve
that separately. Success requires production candidate identity, matching build
files and rules, readiness and the fixed USD order, plus the retained baseline's
identity/build in staging. `verify-production` remains the pipeline action that
clears routing before performing those checks.

Identity/build success is logged separately from business validation. Diagnostic
requests have a bounded 30-second timeout and report the failing endpoint and curl
status. There are no automatic business-request retries; route sampling retains
its separate 10-second per-request bound and 180-second sampling deadline.
Thirty seconds is a diagnostic timeout, **not an accepted latency SLO**.
Any later successful inspection is separate evidence: it does not turn a failed
historical pipeline run green or establish acceptable performance.

Telemetry needs `APPLICATIONINSIGHTS_CONNECTION_STRING` on each slot; without it telemetry is off.
Keep release evidence in your own pipeline run: the selected artifact source,
build hashes, approval history, UTC timestamps and observed validation results.
Follow [RELEASE-GUIDE.md](RELEASE-GUIDE.md) for the procedure and
[VALIDATION-GUIDE.md](VALIDATION-GUIDE.md) to compare deployed releases.
The [App Service recovery options example](app-service-state-to-operation.md)
illustrates how to match the observed slot state to a possible recovery path.

Production exposure is a production change even when the candidate remains in
the staging slot. The production environment's configured checks run before
`LimitedExposure` and again before the later `Production` stage. A **Permit**
prompt only authorizes this pipeline to use the logical environment; it is not
an approver's release decision.

The promotion parameter `releaseSourceCommit` defaults to this pipeline's
commit. When promoting an already-built pair after a YAML/documentation-only
correction, set it to that retained pair's exact source commit. The script still
checks the selected artifact's source and digests, and both running build reports.
Record the pipeline-code commit separately from the artifact-source commit.
Do not rebuild or reseed a healthy pair merely to change its release controls.

## Lifecycle hooks in this implementation

The stage and promote deployment jobs use separate `runOnce` hooks, each doing one duty:

| Pipeline / stage | preDeploy | deploy | routeTraffic | postRouteTraffic |
| --- | --- | --- | --- | --- |
| `orders-stage` | `check-runtime`, `check-stage` (read-only) | `stage`, then `validate-staging` | none (no traffic change) | none |
| `orders-promote` LimitedExposure | named reviewers; `check-route` (read-only) | `validate-staging` only: read-only confirmation, nothing deployed | `expose` (set the allocation only) | `sample` (fixed observation) |
| `orders-promote` Production | `check-promote` (read-only) | `validate-staging` only: read-only confirmation, nothing deployed | `promote` (swap), then `clear-routing` | `validate-production` (read-only) |

Azure requires a `deploy` hook in a `runOnce` deployment; in `orders-promote` it deploys nothing because the
candidate was already staged by `orders-stage`. `on: failure` and `on: success` run `report-state` (read-only) and print who decides next. Nothing rolls back,
retries or blindly clears routing: `expose` and `route` refuse a pre-existing rule; a failing `expose`/`route`
clears only the rule that process set; `sample` clears on failure only with valid CURRENT-RUN ownership evidence: `expose` writes
`route-ownership.json` (schema, run id, `RESOURCE_GROUP/APP_NAME`, percent) only after its rule is visible, a
step publishes it as the `orders-route-ownership` pipeline artifact, and the `postRouteTraffic` hook downloads it
into its own workspace. `sample` accepts it only if the run id equals `BUILD_BUILDID` and the target matches; a
missing, malformed, other-run or other-target file (or no file) means read-only sampling that leaves routing alone and
says so. Ambient variables are not used (hooks are not guaranteed to share a job). If publishing the evidence
fails after `expose` succeeded, the rule is not auto-cleared; the failure handler reports it and an authorized
operator contains it. `clear-routing` runs as its own step only after `promote` succeeded; a handler never infers swap
completion. Every hook checks out the code and downloads the pair itself (hooks may use different workspaces);
`downloadPair: false` is used only by the report handlers. The original `route` (check + expose + sample)
and `verify-production` (clear + validate) commands remain for manual use. `orders-stage` also accepts
`releaseSourceCommit` (default: this pipeline's commit) so new control YAML can stage a retained pair; pair
source, digests and build reports are still verified.

The local regression tests use fake Azure/HTTP clients. Passing those tests
does not verify a deployment or your environment's permissions and checks.
Inspect your own pipeline's hook logs and resulting slot state before treating
a release as verified.

## Bounded exposure observation

After setting 10% staging routing, the promote pipeline waits 30 seconds for
propagation, then collects a fixed 100 marker requests, spaced one second
apart, with a 180-second sampling deadline. The script's default is also 100;
manual `SAMPLES` remains bounded to 1-200. Each request ignores local curl
configuration and uses no cookie jar or forced-slot cookie. The sample always
finishes its planned request count unless it errors or reaches the deadline;
it never stops early or retries until a candidate happens to appear.

At 10%, an ideal independent 20-request sample has about a 12% chance of
missing the candidate entirely. A larger fixed sample reduces this sampling
weakness; it does not guarantee App Service propagation or a particular
ratio, and it does not prove business health. The actual sample boundaries
and counts are logged. No candidate, no baseline, unknown markers or request
failures still fail the job.

On failure, cleanup preserves the nonzero job result even when clearing
succeeds. On success, the rule stays active for the independent review.
Rejection, timeout or hard cancellation can still require manual containment;
an exit trap cannot guarantee cleanup after an agent is forcibly killed.
Verify the actual current route before leaving the target unattended.

Local regression checks (fake Azure/HTTP clients, no cloud changes):

```bash
python3 -m unittest discover -s tests -p test_deploy_route.py -v
```

## Module 4: validation signals

See [VALIDATION-GUIDE.md](VALIDATION-GUIDE.md): isolated local baseline/seeded-defect exercise, emitted schema, and `queries/validation-*.kql`. Its thresholds are illustrative exercise criteria, not an owner policy.
