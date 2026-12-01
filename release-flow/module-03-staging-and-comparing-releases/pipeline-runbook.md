> **.NET release.** Build pipeline: `ci/orders-release-pair.pipeline.yml` (repo root; publishes artifact `orders-release-pair`, restores `Microsoft.OpenTelemetry` from nuget.org, **unverified on hosted agents**). Stage and promote pipelines live under `release-flow/module-03-staging-and-comparing-releases/`. Deploy only when BOTH slots run `DOTNETCORE|10.0`; coordinate changes with the platform owner. Query A reproduction: see `../README.md`.

# Module 3: Pipeline-led Orders release

**Draft; not live-verified.** These pipelines change a real App Service app.
Their YAML has not been compiled or run by Azure DevOps. Do not use
them against a real target until they have been independently reviewed and
rehearsed on a disposable app. Never run both platforms against the same
release or repeat a deployment, traffic change or swap to demonstrate an
alternative.

## What this builds

The instrumented Orders API source is in `../../src/Orders.Api/`. The sibling
`../module-04-defining-validation-signals/` contains the policy gate and queries.
The candidate intentionally rejects valid non-USD orders; the fixed USD smoke
test passes. A successful smoke test therefore does not establish overall
application health.

`ci/orders-release-pair.pipeline.yml` builds the baseline and candidate once and publishes
their ZIPs, manifests and source commit as `orders-release-pair`.
`orders-stage.pipeline.yml` downloads a **specific** build run, stages its
candidate and checks it. `orders-promote.pipeline.yml` downloads the same
pair, routes an illustrative 10% to staging, samples 20 clean requests,
pauses for a person to review evidence, then uses a separate production
environment stage to swap and verify. The small sample is not proof of an
exact traffic ratio or sufficient telemetry on its own.

## Preparation

1. Copy the complete learner repository, including `release-flow/`, into your own Azure DevOps repository. This
   workspace's parent Git repository ignores `repo/`; local files are not
   automatically published. Record the learner repository's commit.
2. Obtain an existing disposable App Service app with a slot-capable plan and
   a `staging` slot, authorized URLs, and an Azure Resource Manager service
   connection whose identity can read, deploy, route and swap that app. The
   identity needs network access to both endpoints. The plan and telemetry
   incur charges; ask the resource owner about teardown. Use no production
   customer workload.
3. In Azure DevOps create `gmb-orders-staging` and
   `gmb-orders-production` environments. On **the production environment**,
   configure an approval check with an authorized approver before running the
   promotion pipeline. The environment approval is configured outside YAML;
   the extra manual-validation task in the YAML is not a substitute for it.
   The person approving must be allowed to review the run and its evidence.
4. Create three pipelines from `release-flow/module-03-staging-and-comparing-releases/`:
   `ci/orders-release-pair.pipeline.yml` (repo root), `orders-stage.pipeline.yml`, and
   `orders-promote.pipeline.yml`. Authorize the service connection, secure
   files and selected build pipeline for these pipelines as your organization
   requires. Use Azure DevOps Services; pipeline artifacts are not supported
   by Azure DevOps Server's `DownloadPipelineArtifact@2`.
5. Run the build pipeline once. In its run summary, record the **pipeline
   definition ID**, **run ID** and **source commit**. Download
   `orders-release-pair`; it contains two ZIPs, two manifests and
   `source-commit.txt`. Queue both release pipelines using a branch whose tip
   is that commit and remains unchanged until both runs start. **[VERIFY at
   recording]** Confirm branch selection in your Azure DevOps Run pipeline
   pane; do not assume the pane can select a particular commit. The input
   check refuses a checkout at a different commit, a changed
   ZIP or a ZIP that does not match the record. A manifest hash proves
   consistency of the bytes, not independent provenance or remote attestation.
6. On your own machine, follow the existing [runbook](runbook.md) setup
   sections S1 and S4–S7, with the private-record and observation instructions
   below. Instead of rebuilding the pair in S2, place the
   downloaded build's two ZIPs and two `.files.json` files in
   `../module-04-defining-validation-signals/artifacts/` in a fresh learner
   checkout, then run `bash scripts/use-shared-artifacts.sh` in this module.
   Do not overwrite another retained pair. Pin both printed ZIP digests in
   your new release record. Complete and obtain owner approval of the policy,
   including its telemetry section, and record its hash **before** observing
   or seeding the baseline. Verify the app and both slot hosts, obtain any
   separate replacement authorization, and observe and record the real
   `baseline-confirmed` checkpoint as described below.
7. In **Pipelines > Library > Secure files**, upload the exact approved
   `validation-policy.md` and the baseline-confirmed record under distinct
   names. Grant only the intended pipeline access. Secure files cannot be
   edited in place: each later record revision needs a new secure file.
   Policy and record may contain sensitive operational information; do not
   commit or publish them as build artifacts.

For step 6, extract the downloaded `orders-release-pair` artifact. In a Bash
terminal at the module folder in your **fresh cloned learner repository**, set
`PAIR_DIR` to the actual extracted directory. This example uses a directory
named `orders-release-pair` in Downloads; replace it if your browser saved it
elsewhere:

```bash
export PAIR_DIR="$HOME/Downloads/orders-release-pair"
```

Confirm the artifact has the same source commit as this checkout:

```bash
test "$(git -C .. rev-parse HEAD)" = "$(cat "$PAIR_DIR/source-commit.txt")" && echo "Source commit matches"
```

If that does not print `Source commit matches`, stop. Do not copy or deploy.
Create the shared artifact directory:

```bash
mkdir -p ../module-04-defining-validation-signals/artifacts
```

Refuse to replace an existing retained pair:

```bash
for f in orders-baseline.zip orders-candidate.zip orders-baseline.files.json orders-candidate.files.json; do
  test -f "$PAIR_DIR/$f" && test ! -e "../module-04-defining-validation-signals/artifacts/$f" || { echo "Missing input or existing output: $f; stop"; exit 1; }
done
```

Run the preceding check in a dedicated Bash shell: its `exit 1` closes that
shell on a conflict. After it passes, copy the exact downloaded files:

```bash
for f in orders-baseline.zip orders-candidate.zip orders-baseline.files.json orders-candidate.files.json; do
  cp "$PAIR_DIR/$f" "../module-04-defining-validation-signals/artifacts/$f" || exit 1
done
```

Then verify and import those bytes to the Module 3 folder:

```bash
bash scripts/use-shared-artifacts.sh
```

Pin the two printed digests in the selected record, and complete S4–S7
without running the old S2 local rebuild.

For S4, choose a **new private** record path outside the learner checkout;
the following example refuses an existing path rather than overwriting it:

```bash
export RELEASE_RECORD="$HOME/orders-release-pipeline.json"
test ! -e "$RELEASE_RECORD" || { echo "Record exists; choose a different private path" >&2; exit 1; }
cp release-record.releaseflow.template.json "$RELEASE_RECORD"
```

Run this in a dedicated Bash shell: `exit 1` closes that shell if the path
exists. Paste the actual Module 1 `targetFit` section into this record, then
enter both printed ZIP digests. Complete the owner's policy, record its hash,
and run the S6 pre-baseline gate before observing or seeding a baseline.

After S7 confirms or seeds the actual baseline, observe it once:

```bash
bash scripts/20-confirm-baseline.sh
```

Continue only if it succeeds and prints `BASELINE_CONFIRMED_UTC`; then record
that observed timestamp, without inventing one:

```bash
bash scripts/record-baseline-checkpoint.sh
```

The script validates the checkpoint and preserves a backup. Confirm that
staging already serves the matching baseline too; if it does not, stop for
the owner's separate authorization and follow S7's staging-replacement
procedure. Only then upload the baseline-confirmed record as a secure file.

## Stage and validate: Clip 2

Queue the staging pipeline on the unchanged branch described in Preparation,
then verify the checkout matches the selected build's commit in the task log.
If the branch moves, the input check stops the run before deployment. Its run
parameters are:

| Parameter | Value |
| --- | --- |
| `serviceConnection` | Name of your authorized Azure Resource Manager service connection |
| `buildProject` | Azure DevOps project containing the build |
| `buildDefinition`, `buildRun` | The definition ID and exact run ID recorded in preparation |
| `policyFile`, `recordFile` | Secure-file names for the approved policy and baseline-confirmed record |
| `resourceGroup`, `appName` | Owner-approved disposable target |
| `productionUrl`, `stagingUrl` | The Azure-reported HTTPS hosts, without trailing slash |
| `approvedTarget` | Owner's exact `resource-group/app` target, typed by you |

The staging deployment job downloads that build and the two secure files.
The guard checks the policy hash, baseline checkpoint, pair digests, target
hosts and current slot state before the one deployment. It does not
authenticate an owner's approval. The subsequent check asserts the candidate
marker, readiness, fixed USD request and app-reported selected-file hashes.
Those file hashes are an app self-report, not attestation.

From the **actual run logs**, update a private copy of the same record:
`candidate-staged` gets the printed `CANDIDATE_STAGED_UTC` after staging
identity and production baseline checks, and the observed
baseline/candidate markers; `staging-validated` gets the printed
`STAGING_VALIDATED_UTC` after all checks pass and the observed markers.
Record the run link and sticky-setting **names**, never values. Validate it:

```bash
python3 scripts/validate_release_flow.py "$RELEASE_RECORD" --through staging-validated --policy-file validation-policy.md
```

Stop on failure. Upload this updated record as a **new** secure file for the
promotion pipeline; preserve the baseline record. Do not re-run the staging
pipeline merely to show another interface.

## Limited exposure and promotion: Clip 3

Queue the promotion pipeline on the same unchanged branch with the same build
identifiers, target and approved policy; `recordFile` now names the
staging-validated record. The input check again rejects a different commit.
`reviewApprovers` is the authorized reviewer or group for the YAML's manual
validation; self-approval is disabled there.

Before running exposure, configure Application Insights for both slots using
the owner's approved workspace, and confirm the actual AppRoleName and
release identity as described in the telemetry evidence policy section in `telemetry-evidence-policy-section.template.md`. Decide the
fixed comparison window from the policy **before inspecting results**. The
task log prints `ROUTING_ACTION_STARTED_UTC` immediately before invoking the
guarded routing script and `SAMPLE_FINISHED_UTC` after it completes: the
first is an action-start boundary, not proof of the time the rule took effect.
The owner may choose a later fixed end if the approved observation period
requires it; wait for that end and ingestion, without widening the window
after seeing results. The window must start at or after the recorded
`candidate-staged` time and fit the policy's maximum.

After the limited-exposure job, inspect its real sample output. In a terminal
at `module-04-defining-validation-signals/`, with `RELEASE_RECORD` pointing
to the private staging-validated record, replace these values with the
preselected actual UTC boundaries and the policy's exact AppRoleName:

```bash
export WINDOW_START_UTC="<actual fixed start, for example ROUTING_ACTION_STARTED_UTC>"
export WINDOW_END_UTC="<actual fixed end>"
export APP_ROLE_NAME="<owner-approved AppRoleName>"
```

Render the policy-bound comparison query locally:

```bash
python3 scripts/render_queries.py --start "$WINDOW_START_UTC" --end "$WINDOW_END_UTC" --role "$APP_ROLE_NAME" --policy-file ../release-flow/module-03-staging-and-comparing-releases/validation-policy.md --release-record "$RELEASE_RECORD" a
```

Copy the rendered output into **Logs** for the approved Log Analytics
workspace and run it. Check the actual release identities, counts, failures,
freshness, sampling and all other policy-required signals; missing, stale or
insufficient evidence means hold and contain. Query A's arithmetic flags do
not make the decision. The pipeline's 20 sample requests are to `/release`;
they are not business-transaction tests and cannot establish order health.
The candidate has a deliberately seeded non-USD defect. Use this disposable
example only with the owner's explicit acceptance of that risk; if the
approved criteria require a passing non-USD order, hold rather than promote.
For full evidence interpretation and validation, use
the telemetry policy. No live telemetry result has been observed here.

The separate manual
validation must be resumed only if the policy permits advance. A different
production environment approval check then gates the **Production stage
before it begins**. A configured approval does not automatically evaluate
health; the approver must inspect the evidence. Rejection, timeout, cancellation
or an error can leave the 10% rule active. An authorized operator must inspect
and contain it; the pipeline does not automatically clear it on failure.

For containment, after confirming the approved app and that clearing **all**
routing rules is authorized:

```bash
az webapp traffic-routing clear --resource-group "$RESOURCE_GROUP" --name "$APP_NAME"
```

Read `az webapp traffic-routing show` afterwards. Do not blindly retry a
failed swap. Check both direct slot identities and ask the owner before any
swap-back; follow the existing runbook's recovery branch.

On successful promotion, the pipeline clears routing, verifies both direct
markers and the USD request, and sends a separate manually pinned-cookie
request. Record the actual sample counts and timestamps, the approval evidence,
`PROMOTION_DECISION_OBSERVED_UTC` (observed after approvals and before swap),
swap log times, `PRODUCTION_VERIFIED_UTC`, markers and pinned-cookie result in
the same release record. Record what the cookie request actually returned; this final request does not
assert the HTTP status or slot identity, and manually supplied-cookie behavior
is **[VERIFY at recording]**. Zero automatic allocation alone is not proof
that existing or explicitly routed clients cannot reach staging. Validate the completed record with
`python3 scripts/validate_release_flow.py "$RELEASE_RECORD" --filled --policy-file validation-policy.md`.
Keep the baseline and record for later investigation and recovery.
