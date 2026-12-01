# Deploying the Orders API with slots

`deploy.sh` stages a built release pair to the `staging` slot, validates it, optionally routes a small
sample of production traffic, promotes by slot swap and verifies production. The pair
(`orders-baseline` / `orders-candidate`) comes from `ci/build-release-pair.sh` and is published by
`ci/orders-release-pair.pipeline.yml` or `.github/workflows/orders-release-pair.yml`.

Pipelines: `ci/orders-stage.pipeline.yml` and `ci/orders-promote.pipeline.yml` (Azure Pipelines; the
`gmb-orders-staging` and `gmb-orders-production` environments hold approvals), and
`.github/workflows/orders-stage.yml` (staging only). `azure-pipelines.yml` (orders-api-ci) also builds the pair and, with `deployStaging=true`, stages its candidate through the same script.

Safety checks: both slots must report the required stack (`DOTNETCORE|10.0` by default; the script
never changes it); both ZIPs must match their manifests and the pair's `source-commit.txt` must equal
`EXPECTED_SOURCE` (the pipeline's commit); URLs must match the hosts Azure reports for the app;
production must serve the baseline before staging; mutations need `CONFIRM_MUTATION=yes`; promotion
needs staging to serve the candidate with a matching `/release/build`, and a live routing rule needs
`LIVE_RULE_REVIEWED=yes`. The promote pipeline adds a manual approval between sample and swap.

Further guards: every mutating command (`stage`, `route`, `promote`, `verify-production`,
`seed-baseline`, `rollback`) needs `APPROVED_TARGET=<RESOURCE_GROUP>/<APP_NAME>` supplied separately from those
values (pipeline parameter `approvedTarget`, GitHub variable `APPROVED_TARGET`). It is a typed string the script
compares; it does not prove the owner approved the target. `stage` refuses a staging slot that is not a verified
baseline (marker AND matching `/release/build`) unless `STAGING_OVERWRITE_APPROVAL=<reference>` is set, and always
refuses to redeploy over an existing candidate. `route` re-verifies both build reports and the fixed order on
staging first, fails if no sample returns the candidate or any returns an unknown marker, and prints a
containment instruction on any failure after the rule is set. Routing output that is not a recognised list is
treated as unreadable: `promote` always stops on it, and a readable live rule needs `LIVE_RULE_REVIEWED=yes`.

Seed and rollback (explicit, one action each, never retried; they poll read-only afterwards):
`CONFIRM_MUTATION=yes SEED_APPROVAL=<ref> bash deploy/deploy.sh seed-baseline production|staging` and
`CONFIRM_MUTATION=yes ROLLBACK_APPROVAL=<ref> bash deploy/deploy.sh rollback`. Approval references are typed
strings, not verified. Rollback requires no live routing rule, production = candidate and staging = baseline
(both with matching build reports), then swaps once and checks production serves the baseline.
`seed-baseline production` overwrites the live app; seeding requires a readable, inactive routing rule.
There is no pipeline for seed or rollback.

Manual use: set `RESOURCE_GROUP APP_NAME PRODUCTION_URL STAGING_URL APPROVED_TARGET PAIR_DIR EXPECTED_SOURCE`, then
`bash deploy/deploy.sh <check-runtime|stage|validate-staging|route|promote|verify-production>`.

Telemetry needs `APPLICATIONINSIGHTS_CONNECTION_STRING` on each slot; without it telemetry is off.
Run evidence (pipeline run IDs, endpoint markers, telemetry queries) is recorded in [`deploy/RUNS.md` on the recording-evidence branch](https://dev.azure.com/globomantics-devops/globomantics-orders/_git/orders-api?path=/deploy/RUNS.md&version=GBrecording-evidence) (kept off `main` so documentation changes do not alter the built artifacts).
