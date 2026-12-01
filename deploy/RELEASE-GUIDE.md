# Build, stage and promote the Orders API

## What exists before a release

Use an authorized disposable App Service with a separately addressable
`staging` slot, both configured for `DOTNETCORE|10.0`. Production must contain the
retained baseline before staging. The hosting plan must support slots; the
application and telemetry resources are billable.

You need Azure CLI with the Azure DevOps extension, Bash, curl, Python 3 and
the .NET SDK in `global.json`. Pipelines install the SDK on their hosted agent.
Run terminal commands from the application repository root. Start with
`az login`; use `az account show` to confirm your intended subscription.
`az devops configure --defaults` below selects a project, not an Azure account.

The application returns:

- `GET /release`: artifact release marker.
- `GET /release/build`: running rule variant and selected file hashes.
- `GET /health/ready`: HTTP readiness.
- `POST /orders/validate`: non-destructive business validation using the JSON
  supplied in `deploy/order-validation-request.json`.

Telemetry is enabled only when the platform owner supplies
`APPLICATIONINSIGHTS_CONNECTION_STRING` to the slots. Never paste that value
into YAML, terminal transcripts or Git.

## Four Azure Pipelines definitions, one deployment script

Create these pipelines against your own app repository:

| Pipeline name | YAML | Responsibility |
| --- | --- | --- |
| `orders-api-ci` | `azure-pipelines.yml` | Build, check and package; `deployStaging=true` optionally stages this run's pair |
| `orders-release-pair` | `ci/orders-release-pair.pipeline.yml` | Manually build the pair independently of a deployment |
| `orders-stage` | `ci/orders-stage.pipeline.yml` | Download a specific pair, deploy staging and validate |
| `orders-promote` | `ci/orders-promote.pipeline.yml` | Protected limited exposure, human review, protected promotion |

`ci/orders-release-inputs.steps.yml` (checkout and download) and `ci/orders-deploy-step.yml` (one pinned
Azure CLI step) are shared templates, not further pipelines. `ci/build-release-pair.sh` invokes the Python/.NET pair builder.
`deploy/deploy.sh` performs the Azure CLI work. YAML orchestration by itself
does not deploy the application.

The deployment jobs in the current YAML use separate `runOnce` lifecycle hooks. **This hook layout has
been validated locally (fake-client tests), by build-only CI and by Azure's YAML preview, but it has not yet
been executed against the live target.** Stage run 69 and promote run 77 ran the *earlier* layout that put
everything under `runOnce.deploy`; their results stay valid evidence for that layout and are not a replay of
these hooks.

| Pipeline | Hook | Duty (`deploy/deploy.sh` command) |
| --- | --- | --- |
| `orders-stage` | `preDeploy` | read-only: runtime, pair, production baseline, staging baseline (`check-runtime`, `check-stage`) |
| | `deploy` | deploy the candidate to the staging slot (`stage`), then read-only `validate-staging` |
| | `routeTraffic` / `postRouteTraffic` | none: staging changes no production traffic |
| `orders-promote` `LimitedExposure` | `preDeploy` | reviewer named; read-only exposure checks (`check-route`) |
| | `deploy` | read-only `validate-staging`; nothing is deployed |
| | `routeTraffic` | set the 10% allocation only (`expose`) |
| | `postRouteTraffic` | fixed 100-request observation (`sample`) |
| `orders-promote` `Production` | `preDeploy` | read-only promotion checks (`check-promote`) |
| | `deploy` | read-only `validate-staging`; nothing is deployed |
| | `routeTraffic` | slot swap (`promote`), then a separate step clears the reviewed rule (`clear-routing`) |
| | `postRouteTraffic` | read-only production and retained-baseline validation (`validate-production`) |
| both | `on: failure` / `on: success` | read-only `report-state` plus an explicit responsibility message |

Azure requires a `deploy` hook, so `orders-promote` has one that deploys nothing: the candidate is already in the staging slot and the hook only confirms it read-only. Every hook checks
out the repository and downloads the release pair for itself (a hook may run in a different workspace), and the
pair's source, digests and running build reports are still verified. Handlers never roll back, retry or
blindly clear routing: a rule is cleared automatically only by the step that set it, or by the sampling hook when it downloads
this run's `orders-route-ownership` artifact (written only after `expose` succeeded) and its run id and target match, and a handler cannot tell whether a swap completed. Rollback stays a separate,
explicitly approved owner action. The `orders-stage` parameter `releaseSourceCommit` (default: this
pipeline's commit) lets new control YAML stage a retained pair built from an older commit; the source check is
unchanged. See [Lifecycle hooks in this implementation](README.md#lifecycle-hooks-in-this-implementation).
Hook names do not implement validation or automatic rollback by themselves.

Choose either `orders-api-ci` with staging enabled or the separate
build-then-stage path. Do not stage both; the script refuses a second deployment
over an existing candidate.

## Environments, identity and approval

Create logical environments `gmb-orders-staging` and `gmb-orders-production`.
They are Azure DevOps permissions/history objects, not the physical App Service
slots. The agent runs the job, and an authorized Azure Resource Manager service
connection authenticates its Azure CLI steps.

Authorize only the intended pipelines for the required environment, service
connection and build artifact. A **Permit** prompt is pipeline-resource
authorization. It is not approval of a particular release.

Configure the production environment's approval check outside YAML before
running promotion. Both `LimitedExposure` and `Production` consume that
environment: a ten-percent route is already a production change. Expect a
production check before exposure and another before the swap.

Between those stages, `ReviewExposure` uses `ManualValidation@1`. Set its
`reviewApprovers` input to a real authorized reviewer other than the run author;
that task disables requester self-approval. Do not assume the separately
configured environment check also disables it: inspect that check's settings.

The Azure service connection must be authorized for the app's read, deploy,
restart, traffic-routing and swap operations, and the agent must reach both
HTTPS endpoints. Repository access alone grants none of these Azure rights.

## Select your context

Replace these examples with your own existing resources and actual hosts.
The source recording used organization `globomantics-devops`, project
`globomantics-orders` and app `gmb-orders-ps-mh-2026`; they are not public
learner resources.

```bash
export AZURE_DEVOPS_EXT_ORG_SERVICE_URL="https://dev.azure.com/YOUR_ORGANIZATION"
export AZURE_DEVOPS_EXT_PROJECT="YOUR_PROJECT"
```

```bash
az devops configure --defaults \
  organization="$AZURE_DEVOPS_EXT_ORG_SERVICE_URL" \
  project="$AZURE_DEVOPS_EXT_PROJECT"
```

```bash
export SERVICE_CONNECTION="YOUR_AUTHORIZED_SERVICE_CONNECTION"
export RESOURCE_GROUP="YOUR_RESOURCE_GROUP"
export APP_NAME="YOUR_APP_NAME"
export APPROVED_TARGET="$RESOURCE_GROUP/$APP_NAME"
export PRODUCTION_URL="https://YOUR_ACTUAL_PRODUCTION_HOST"
export STAGING_URL="https://YOUR_ACTUAL_STAGING_HOST"
```

`APPROVED_TARGET` is a typed guard, not proof of an approval. Obtain the actual
resource owner's authorization separately. Resolve both hosts from the real
app and slot; do not invent URLs.

## Read-only proof with Azure CLI and curl

Use the variables above in one Bash terminal at the application repository
root. These commands do not deploy, restart, route or swap anything. Run them
once and interpret the actual response; do not loop until a desired marker
appears. The thirty-second curl limit bounds a diagnostic request, not an
accepted latency target.

Confirm the signed-in subscription:

```bash
az account show --query name -o tsv
```

Inspect the app's management-plane state and production host:

```bash
az webapp show -g "$RESOURCE_GROUP" -n "$APP_NAME" \
  --query '{state:state,host:defaultHostName}' -o table
```

Inspect the separate staging slot:

```bash
az webapp deployment slot list -g "$RESOURCE_GROUP" -n "$APP_NAME" \
  --query '[].{slot:name,state:state,host:defaultHostName}' -o table
```

Check automatic production traffic routing before interpreting production's
marker. `[]` means no automatic staging allocation; explicit routing and old
client cookies are separate concerns:

```bash
az webapp traffic-routing show -g "$RESOURCE_GROUP" -n "$APP_NAME"
```

If a rule is active, an ordinary request to the production host may be served by staging, so a production marker
read can show the candidate without the production slot having changed. The deployment script's guards read the
production slot directly with the `x-ms-routing-name=self` cookie; do the same for a manual direct read
(`curl -fsS --max-time 30 -H 'Cookie: x-ms-routing-name=self' "$PRODUCTION_URL/release"`). The 100-request sample
deliberately sends no cookie, because it measures what ordinary requests receive.

Read each release directly:

```bash
curl -fsS --max-time 30 "$PRODUCTION_URL/release"
```

```bash
curl -fsS --max-time 30 "$STAGING_URL/release"
```

Before promotion, expect production `orders-baseline` and staging
`orders-candidate`. After a successful promotion, expect the reverse. Stop on
an error or mismatch; Azure's `Running` status is not proof of HTTP health,
and release markers are not proof of matching file hashes or business behavior.

For a direct staging business smoke check, use the supplied non-destructive
request fixture. The content-type header identifies JSON:

```bash
curl -fsS --max-time 30 -H 'Content-Type: application/json' \
  --data @deploy/order-validation-request.json "$STAGING_URL/orders/validate"
```

Expect HTTP success and `"valid":true` for that fixed order, not proof that
every order works. Keep build/source and `/release/build` evidence separately.
To inspect an already-completed staging pipeline without opening its UI,
replace the example ID with your actual staging run:

```bash
az pipelines runs show --id 69 \
  --query '{result:result,source:sourceVersion}' -o table
```

This last command uses the selected Azure DevOps organization/project. A
successful historical run does not prove the current app is healthy or that
a later hook-layout revision has executed.

## 1. Build the pair

In the browser, open `orders-release-pair`, select **Run pipeline**, choose
the intended branch and select **Run**. Finish the build off camera.
Equivalent CLI:

```bash
az pipelines run --name orders-release-pair --branch main
```

Open that completed run's `orders-release-pair` artifact. Retain the two ZIPs,
their `.files.json` hash manifests and `source-commit.txt`. Record the pipeline
definition ID, run ID and full source commit from the run, not the name of the
branch as it exists later.

```bash
export BUILD_DEFINITION="ACTUAL_RELEASE_PAIR_DEFINITION_ID"
export BUILD_RUN="ACTUAL_SUCCESSFUL_BUILD_RUN_ID"
export ARTIFACT_SOURCE="ACTUAL_FULL_BUILD_SOURCE_COMMIT"
```

Check the selected run before deployment:

```bash
az pipelines runs show --id "$BUILD_RUN" \
  --query '{result:result,sourceVersion:sourceVersion,definition:definition.id}'
```

Require `succeeded` and matching source/definition. Keep the known-good baseline
artifact and the production baseline available; never reseed a non-disposable
target merely to reproduce an example. The explicit `seed-baseline` operation
is documented in [README.md](README.md) and needs separate owner approval.

## 2. Stage that build once

Open `orders-stage` and its **Run pipeline** pane. Supply the selected build's
project/definition/run, service connection, target, both URLs and approved
target string. Two different commits are involved, and you set both once here:

- `ARTIFACT_SOURCE` (from step 1) is the source the retained pair was built from. It is passed as
  `releaseSourceCommit`, so the script still verifies the pair's `source-commit.txt`, ZIP digests and running
  build reports against it.
- `CONTROL_SOURCE` is the reviewed `main` commit that contains the pipeline YAML you intend to run. It must be
  the revision with the separate lifecycle hooks (`preDeploy`, `deploy`, `routeTraffic`, `postRouteTraffic`,
  `on:`) described above; an older commit would silently run the earlier single-`deploy`-hook layout. Take it
  from Azure Repos (the merged commit that introduced the hooks, or a later reviewed one) and use the same
  value in section 4. Do not replace it with `ARTIFACT_SOURCE` when the retained pair is older than the hooks.

```bash
export CONTROL_SOURCE="ACTUAL_REVIEWED_HOOK_PIPELINE_COMMIT"
```

The CLI selects the control commit and passes the artifact source separately:

```bash
az pipelines run --name orders-stage --branch main \
  --commit-id "$CONTROL_SOURCE" \
  --parameters serviceConnection="$SERVICE_CONNECTION" \
    buildProject="$AZURE_DEVOPS_EXT_PROJECT" \
    buildDefinition="$BUILD_DEFINITION" buildRun="$BUILD_RUN" \
    releaseSourceCommit="$ARTIFACT_SOURCE" \
    resourceGroup="$RESOURCE_GROUP" appName="$APP_NAME" \
    productionUrl="$PRODUCTION_URL" stagingUrl="$STAGING_URL" \
    approvedTarget="$APPROVED_TARGET"
```

If the exact commit cannot be selected in your browser's pane, use the CLI.
Do not silently check out a different commit or disable the source guard.

In the `Stage and validate the selected candidate` task, require configured-stack checks,
verified ZIP/source, baseline production, candidate deployment, process restart,
matching running rules/file hashes, readiness, the fixed USD order and
`STAGING_VALIDATED_UTC`. The script's build report is a self-report, not remote
attestation. USD smoke success does not prove every valid order works.
`check-runtime` reads `linuxFxVersion`; it does not inspect the running
process's exact runtime or patch version.

Save actual run links and timestamps in your private release record. Do not
repeat the deployment just to show a CLI or GitHub alternative.

## 3. Prepare the decision before exposure

Write the release's advance/hold criteria, required business variants,
minimum sample, telemetry freshness and rollback boundary before inspecting
exposure results. Have the responsible owner/reviewer accept those criteria.
The app pipeline does not read or enforce a private policy or evidence record.
Missing or insufficient evidence is a hold, not permission to promote.

The retained baseline must remain compatible with shared state. A slot swap
does not restore databases, messages or slot-sticky setting values.

## 4. Queue exposure and promotion

Select an independent reviewer. The release-control source is the same `CONTROL_SOURCE` you set in
section 2; do not redefine it:

```bash
export REVIEW_APPROVERS="YOUR_AUTHORIZED_INDEPENDENT_REVIEWER"
```

```bash
az pipelines run --name orders-promote --branch main \
  --commit-id "$CONTROL_SOURCE" \
  --parameters serviceConnection="$SERVICE_CONNECTION" \
    buildProject="$AZURE_DEVOPS_EXT_PROJECT" \
    buildDefinition="$BUILD_DEFINITION" buildRun="$BUILD_RUN" \
    releaseSourceCommit="$ARTIFACT_SOURCE" \
    resourceGroup="$RESOURCE_GROUP" appName="$APP_NAME" \
    productionUrl="$PRODUCTION_URL" stagingUrl="$STAGING_URL" \
    approvedTarget="$APPROVED_TARGET" reviewApprovers="$REVIEW_APPROVERS"
```

`releaseSourceCommit` defaults to the pipeline commit. Set it explicitly when
using reviewed YAML-only corrections with an already-built pair: the script
still verifies the selected pair's source, hashes and running build reports.
Record both commits rather than pretending the artifact was rebuilt.

The authorized human completes the production check **before** exposure.
The task routes ten percent to staging, waits 30 seconds for propagation,
then collects one fixed sample of 100 clean `/release` requests, spaced one
second apart with a 180-second sampling deadline. It does not force requests
to staging or retry until a candidate appears. Read actual counts; they do
not prove an exact ten-percent ratio or business health. The temporary rule
remains active during human review after a successful sample.

A route/sample failure attempts to clear and verify routing while preserving
the failed job result. If clearing fails or cannot be verified, the log keeps
an explicit manual-containment warning. This cleanup is not a promotion or a
substitute for the human decision.

## 5. Review and, only if justified, promote

Use the real exposure log and a fixed, recorded telemetry window. For an
Application Insights component, [queries/request-comparison.kql](queries/request-comparison.kql)
uses its `requests` table; replace both UTC placeholders before running.
Workspace Logs use a different schema (`AppRequests`), so do not paste it there
unchanged. Compare the actual evidence with the predeclared policy.

The query separates `/release` markers from `/orders/validate` requests.
The routing task generates only marker samples; collect the owner-approved
business observations separately while the bounded window is active. For a
non-destructive smoke request through the ordinary production route:

```bash
curl --fail-with-body --silent --show-error \
  -H 'Content-Type: application/json' \
  --data-binary @deploy/order-validation-request.json \
  "$PRODUCTION_URL/orders/validate"
```

One request is not a statistical health assessment. Use the policy's authorized
sample and variants, retaining each response's release identity. Direct staging
probes can validate the candidate but do not prove ordinary-route exposure.
If the window lacks sufficient business observations for both releases, hold.
`AgeAtQueryMin` measures age when the query runs; retain the query time with the
results. The app tags release labels, not immutable source/build IDs, so bind
the fixed window to your actual build/run record and exclude older deployments.

The named reviewer selects **Resume** or **Reject** in `ReviewExposure`.
Resume permits the later production stage to reach its separate environment
check; it is not itself a swap. The authorized production approver reviews and
approves that check only if the release decision supports advance.

A successful production task swaps once, clears routing, verifies production
candidate/staging baseline with matching running build reports, and executes the
fixed business request. Preserve `PROMOTED_UTC`, `PRODUCTION_VERIFIED_UTC`,
both markers, routing verification and actual decisions.

### If the swap completed but verification failed

Keep the failed run as evidence; do not retry its swap blindly. If production
is still expected to contain the promoted candidate, the read-only inspection
below performs no deployment, route clear or swap. Do not run it after reverting
to the baseline: its expected production state is candidate.

Use the exact pair downloaded from the selected build in step 1. Set `PAIR_DIR`
to its actual extracted folder (the Downloads location below is an example).
Keep the resource/URL variables from Select your context:

```bash
export PAIR_DIR="$HOME/Downloads/orders-release-pair"
```

```bash
export EXPECTED_SOURCE="$ARTIFACT_SOURCE"
```

```bash
bash deploy/deploy.sh validate-production
```

It fails closed on active/unreadable routing, wrong identity/build, readiness
or business failure. A successful later observation does not change the
historical run's result. The 30-second diagnostic timeout is not a latency SLO.
See [README.md](README.md#checking-an-already-completed-swap-without-repeating-it)
for exact behavior and [RUNS.md](RUNS.md) for the recorded failed attempt.

## Stop, containment and recording

Review rejection or timeout does not clear traffic. Hard cancellation can
prevent the route task's failure cleanup from completing. An authorized
operator must inspect and, if needed, clear it:

```bash
az webapp traffic-routing clear -g "$RESOURCE_GROUP" -n "$APP_NAME"
```

```bash
az webapp traffic-routing show -g "$RESOURCE_GROUP" -n "$APP_NAME"
```

Require no positive staging allocation before leaving an unattended target.
Zero automatic allocation is not denial of explicitly routed or pinned clients.
Do not retry a swap blindly.

For a recording, complete the slow actions and real approvals beforehand,
then show their actual run summaries/logs in chronological order. Explain the
Run pipeline inputs without submitting another run. If a stage is pending,
say pending; do not read successful promotion narration over it.

## Alternatives

The manual Azure CLI alternative calls the same `deploy/deploy.sh` operations
and requires the same authorization, exact pair and verified target. Use one
execution route per mutation.

For GitHub Actions, dispatch `orders-release-pair.yml` and retain its actual
GitHub run ID. Dispatch `orders-stage.yml` on the **same source commit** with
that ID as `build_run_id`. GitHub and Azure build numbers/artifacts are not
interchangeable. Configure `gmb-orders-staging`, protected environment access,
the workflow's `AZURE_*` identity secrets (IDs), target variables and Azure OIDC
federation separately. `id-token: write` requests a token; it does not grant an
Azure role. Use a separate authorized target, and do not claim live execution
merely because the workflow is published. This workflow implements staging,
not the complete exposure/promotion pipeline.

Set environment variables `RESOURCE_GROUP`, `APP_NAME`, `PRODUCTION_URL`,
`STAGING_URL` and `APPROVED_TARGET` in the GitHub environment. Set identity IDs
as secrets `AZURE_CLIENT_ID`, `AZURE_TENANT_ID` and `AZURE_SUBSCRIPTION_ID`.
The Azure federated credential must trust this repository's staging environment
subject, and the identity needs the target operations listed above. The
retained GitHub build must have succeeded and produced `orders-release-pair`;
verify its commit before dispatching staging. The existing
`orders-api-github.yml` and `github-environment-gate.example.yaml` are earlier
comparison examples, not additional steps in this release flow.

### AKS

Azure Kubernetes Service runs app instances in pods. A Deployment rolls out
a changed pod template; rolling pod replacement alone does not implement a
request-percentage canary. That needs separate traffic-routing controls.
Keep the lifecycle responsibilities, but use Kubernetes deployment and
validation operations instead of App Service slot commands.

### Azure Container Apps

Container Apps retains app versions as revisions. In multiple-revision mode,
ingress weights can split HTTP traffic between active revisions. A revision
and its ingress weight are different controls from a Kubernetes pod rollout
or an App Service slot swap.

### Azure Functions

Functions runs event-triggered code. Check the hosting plan before assuming
deployment slots are supported. HTTP traffic weights do not control
queue-triggered work; validation must also account for the actual trigger
and external side effects.

These are bounded comparisons, not deployments implemented or executed by
this App Service example. Hook names organize responsibilities; each target
still needs its own real commands and validation.

Sources: [AKS application concepts](https://learn.microsoft.com/en-us/azure/aks/concepts-clusters-workloads),
[Container Apps traffic splitting](https://learn.microsoft.com/en-us/azure/container-apps/traffic-splitting),
[Functions slots](https://learn.microsoft.com/en-us/azure/azure-functions/functions-deployment-slots).
