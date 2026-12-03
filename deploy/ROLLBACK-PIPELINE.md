# Manual rollback pipeline (`ci/orders-rollback.pipeline.yml`)

A manual, two-mode Azure Pipelines example using a native slot-swap task and locally fake-tested checks. It follows the shape of
`orders-stage` and `orders-promote` (lifecycle hooks, one duty per step, every hook checks out and downloads for itself,
handlers only report). **It has not been run on Azure Pipelines or against the live app.**

Module 5 Clip 2 only selects and shows this option and does not run it. Module 6 owns execution. The rollback stage has
a literal always-false condition; selecting `execute` cannot enable it. Changing that condition requires a reviewed code
change after independent access, approval and identity controls and an independently controlled pre-swap gate for
baseline health and data/schema/settings compatibility are established and tested. The script does not check these
compatibility conditions or baseline health before the swap; its health check runs afterwards.

## Files

| File | Role |
| --- | --- |
| `ci/orders-rollback.pipeline.yml` | The pipeline; the header comment lists the sequence |
| `ci/orders-rollback-step.yml` | One `AzureCLI@2` step: identity gate first, then one fixed script, pinned target env |
| `ci/check-owner-subscription.sh` | Identity gate: signed-in subscription == the owner's secret `OWNER_SUBSCRIPTION_ID` (no ID printed) |
| `ci/check-rollback-inputs.sh` | Local-only pins: control commit == checkout, 40-hex release commit, execute needs approvers + reference |
| `deploy/deploy.sh` | `check-runtime`, `check-rollback`, `verify-rollback` (new, read-only), `rollback` (kept, no longer called by the pipeline), `report-state` |
| `ci/orders-release-inputs.steps.yml` | Unchanged: checkout plus pair download by exact run id |

`check-rollback` and `rollback` share a `rollback_checks` function; `rollback` and the new `verify-rollback` share a
`rollback_verify` function (read-only polling and fixed-order validation), so they cannot drift.

## Setup the owner does (not created or proven by the file)

1. If reviewing this example in a disposable project, create the pipeline from `ci/orders-rollback.pipeline.yml` only after review.
2. Add secret pipeline variable `OWNER_SUBSCRIPTION_ID` (the owner types it; never a parameter, never in the repo).
3. Restrict who can queue it and use the existing service connection limited to the app's resource group.
4. `gmb-orders-production` approvals/checks apply to the Rollback stage; this file does not configure them.
5. Establish and verify a separately controlled pre-swap evidence gate for baseline health and data/schema/settings
   compatibility. A typed reference or the checks in this example do not prove these conditions.

## Run controls

```bash
az pipelines run --name orders-rollback --branch main --commit-id "$CONTROL_SOURCE" \
  --parameters mode=preview serviceConnection="$SERVICE_CONNECTION" \
    buildProject="$AZURE_DEVOPS_EXT_PROJECT" buildDefinition="$BUILD_DEFINITION" buildRun="$BUILD_RUN" \
    controlSourceCommit="$CONTROL_SOURCE" releaseSourceCommit="$ARTIFACT_SOURCE" \
    resourceGroup="$RESOURCE_GROUP" appName="$APP_NAME" \
    productionUrl="$PRODUCTION_URL" stagingUrl="$STAGING_URL" approvedTarget="$APPROVED_TARGET"
```

`mode=preview` (default) compiles only the read-only `Preflight` stage. `mode=execute` additionally needs
`rollbackApprovers` and `rollbackApprovalReference` and adds `ReviewRollback` (ManualValidation) and the hard-disabled
`Rollback` stage. Neither mode performs a swap as written. Service-side compilation and conditions have not been tested.

Pinning: pipeline code by `--commit-id` and checked against `controlSourceCommit`; the pair by exact `buildRun` id; its
source by `releaseSourceCommit` (no default), compared with the pair's `source-commit.txt`; ZIP digests against the pair's
manifests; the running slots against those manifests through `/release/build`.

## Sequence

Identity gate, Check 1 (pins), Check 2 (pair download), Check 3 (`check-runtime`), Check 4 (`check-rollback`), review,
Re-check 3 and 4, Final check 4 (the step directly before the swap), then the single swap as the built-in task
`AzureAppServiceManage@0` (`Action: Swap Slots`, `SourceSlot: staging`, `SwapWithProduction: true`, no retry), then
`deploy.sh verify-rollback` (read-only bounded polling for the baseline in production, fixed USD order 200/`valid:true`,
candidate visible in staging), then `report-state` in the failure/success handlers.

Task inputs were checked against the AzureAppServiceManage@0 reference page (Action, WebAppName, ResourceGroupName,
SourceSlot, SwapWithProduction; `TargetSlot` is only for `SwapWithProduction: false`). The reference says the swap directs
the target slot's traffic to the source slot and that initialisation happens on the source slot. The pipeline was not
compiled or run, so treat the input spelling as documented, not proven.

What is YAML and what is script: the swap and its inputs are readable pipeline YAML. The checks and the verification stay
in `deploy.sh` because they share guards (host cross-check against Azure, fail-closed routing parse, manifest comparison,
cookie-pinned production reads, bounded polling) that the local tests cover.

### Safety difference from the earlier `deploy.sh rollback` swap

`deploy.sh rollback` (still present and tested) required `CONFIRM_MUTATION=yes` and a typed `ROLLBACK_APPROVAL` in the same
process as the swap and re-ran the checks inside it. The pipeline no longer uses it, because a built-in task cannot enforce
those. Remaining controls: the hard-false stage condition, `ManualValidation`, the environment, Check 1's format check of
approvers and reference, and Final check 4 in the step before the swap. Gaps: the check and the swap are separate steps
(seconds apart, not atomic); the owner-subscription gate runs in the preceding `AzureCLI@2` step, not inside the task; the
typed reference is no longer enforced next to the swap. If the swap task fails, or verification fails, the state is
unknown: do not rerun, read the report, and an owner decides with an independent gate.

## Platform and agent

Agent jobs run on the Microsoft-hosted `ubuntu-latest` agent; `ManualValidation` runs in an agentless server job.
`AzureAppServiceManage@0` is a built-in task; its input names
do not depend on the agent OS. The `AzureCLI@2` check steps use `scriptType: bash` because `deploy.sh` is Bash; a Windows
agent would need Git Bash or WSL, which is not tested. A PowerShell rewrite of the checks is not provided.

## Limits

* Typed `rollbackApprovalReference` and `approvedTarget` are string checks, not proof of approval. The example declares
  ManualValidation (`allowApproversToApproveTheirOwnRuns: false`), but its behavior and any separately configured
  environment checks have not been verified. Queue-supplied approvers are not independent authorization.
* A swap restores no data, messages, schemas or slot-sticky setting values.
* No automatic recovery: handlers only run `report-state`. After a failed Rollback do not rerun; a second swap would undo
  a successful first one.
* Local tests use fake `az`/`curl`; the YAML is parsed, not compiled by Azure DevOps (template expansion, `ManualValidation`
  and environment checks are unverified).
