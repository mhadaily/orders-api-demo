# Module 3 runbook: Staging and comparing releases

> **Verification status: NOT live-verified.** This is the .NET Orders API adaptation of the course runbook. Local build and local HTTP checks only; **no Azure command has been run**. Every "Expect" for an `az` or Azure-hosted `curl` step is **illustrative (unobserved)**. The target app's runtime must be `DOTNETCORE|10.0` on BOTH slots before any deploy (see Prerequisite below); the scripts check this read-only and never change it. See the [execution ledger](#execution-ledger).

> **Revision in progress:** The pipeline-led demo and its setup are in
> [pipeline-runbook.md](pipeline-runbook.md). The commands below are the
> existing direct-CLI alternative, not the revised recording path. Neither
> release path has been live-verified.

## Orders release-pair build

[`orders-build.pipeline.yml`](orders-build.pipeline.yml) is a new Azure
Pipelines build definition for the instrumented Orders API source in the
Module 4 folder. It builds and publishes `orders-release-pair`, containing
both release ZIPs and their file-hash manifests. The candidate contains the
deliberate non-USD validation defect used later; a passing USD request does not
prove that every order is handled correctly.

To try the build, put the **complete learner repository** in an Azure DevOps
repository, create a pipeline from this YAML file, and run it manually. Open
that run's `orders-release-pair` artifact and retain the run ID, source commit,
ZIPs, manifests and SHA-256 digests. This is a new build, not the separate
Module 2 governance demonstration or Module 1's sample build. A real release
must consume the chosen run's exact artifacts rather than silently rebuilding
or selecting a different run.

The build pipeline has been parsed locally, and the builder has checked an
existing local pair against its source and manifests. The pipeline itself has
**not** been run or validated by Azure DevOps. It builds only. The separate
staging and promotion pipelines and private record handoff are described in
[pipeline-runbook.md](pipeline-runbook.md); they also remain unverified.

The direct-CLI steps below predate the revised recording script. **This repo
wins for file contents, names and procedure.**

## Objectives exercised

Supports **EO1.3** (map slots, staged promotion, traffic shifting and validation points into a release flow). Objective wording is verbatim in `ready-to-record.md`; not repeated here.

## Rules

* This runbook's manual alternative uses direct App Service operations by you,
  **not a pipeline run**.
* Mutations: setup S7 = at most one baseline deploy to `production`, only on a new target, only after the policy hash is recorded; Clip 2 = one deploy to `staging`; Clip 3 = one temporary routing rule, one swap, clearing the rules. Nothing else. Every mutating script needs `CONFIRM_MUTATION=yes`.
* **Stop** if production does not report `orders-baseline` before Clip 2, or if staging is not `orders-candidate` before Clip 3.
* No secrets anywhere. Sticky settings: **names only**.

## Prerequisites

| Item | Detail |
| --- | --- |
| Tools | Azure CLI, curl, Bash, Python 3.6+, .NET SDK 10 (builds the pair via `ci/build-release-pair.sh`), `shasum` or `sha256sum` |
| Target | An **existing** app on a slot-capable plan (billable) with a `staging` slot. **Runtime prerequisite / blocker:** production AND staging must report `linuxFxVersion` = `DOTNETCORE|10.0`. Coordinate runtime changes with the platform owner when the replacement is ready. `bash scripts/01-check-runtime.sh` is the read-only check. Whether ZIP deploy starts `Orders.Api.dll` on App Service is `[VERIFY-at-record-time]` |
| Actor | You, signed in with `az login` as yourself **before** recording; Contributor-level rights on the app (or equivalent that allows slot deploy/swap/routing) `[VERIFY roles]` |
| Inputs | `.env` (copy of `.env.example`): `RESOURCE_GROUP`, `APP_NAME`, `PRODUCTION_URL`, `STAGING_URL`. URLs are `https://<host>` with no path |
| Cost | Plan billable while it exists; no script creates or deletes it. Owner-run teardown: delete the throwaway resource group |

## Setup

**Order matters, and it is one chain:** import the shared pair (S2) → local check (S3) → create the record and pin the pair's digests (S4) → the owner approves the policy and **its hash is recorded** (S5) → pre-baseline gate (S6) → baseline state: use the existing one, or seed it (S7) → *then* Clip 2 observes the baseline (beat 2.1) and stages the candidate. Nothing is deployed to production or observed before the hash exists.

**One baseline and one candidate for the whole course.** The pair is built once from the .NET Orders API (`ci/build-release-pair.sh`, or the `ci/orders-release-pair.pipeline.yml` build) as two framework-dependent ZIPs plus manifests and `source-commit.txt`, and the same bytes are staged, validated and promoted here. The candidate rejects non-USD orders with 422; the fixed USD order in `fixtures/` still validates. `scripts/build-artifacts.sh` in this module only makes marker-only sample zips for the offline stubs.

### S1. Export the variables

```bash
set -a; . ./.env; set +a
```

**Why:** the manual commands below use these four names. **Expect:** no output. Also export `APPROVED_TARGET=<resource-group>/<app>` exactly as written in the owner's approval record (your typed copy; scripts compare strings, they cannot verify the approval). Verify the actor and the real target (read-only): `bash scripts/show-target.sh` prints the subscription **name**, the signed-in user, `RESOURCE_GROUP/APP_NAME`, the production host and the `staging` slot host that Azure reports, and compares them with `PRODUCTION_URL`, `STAGING_URL` and `APPROVED_TARGET`. Only `TARGET: CONFIRMED` (exit 0) lets you continue; any mismatch or unreadable host prints `TARGET: NOT CONFIRMED` (exit 1): stop. Mutating scripts 10, 21, 30 and 31 refuse (exit 3) on a host mismatch or an unset `APPROVED_TARGET`; containment scripts 32 and 90 refuse on a host mismatch or a disagreeing typed target.

### S2. Import the shared pair (local only)

Build the pair once from the repository root: `bash ci/build-release-pair.sh <empty-dir>`. Copy ONLY the four ZIP/manifest files (`orders-baseline.zip`, `orders-candidate.zip` and their `.files.json`) into `release-flow/module-04-defining-validation-signals/artifacts/`, then here:

```bash
bash scripts/use-shared-artifacts.sh
```

**Why:** verifies each pair zip against its manifest `zipSha256`, then copies both **byte-identical** into `artifacts/`. **Expect:** two lines `<64 hex>  artifacts/orders-baseline.zip` / `orders-candidate.zip`. It refuses to overwrite a different zip already in `artifacts/` (a zip you deployed or recorded is evidence); with `REPLACE_LOCAL_ZIPS=yes` it **moves** the old one to `artifacts/previous/<utc>/`, never deletes it. `bash scripts/use-shared-artifacts.sh --check` verifies only. **Not executed live:** see ledger L6j.

**ONE baseline and ONE candidate travel the whole course.** The approved outline has Module 3 validate the fixed `USD` test and Module 4 later find the `EUR` variant the candidate rejects, against the same release. So this module does not build its own zips: it stages the exact Module 4 pair, and Module 4 probes `EUR` on those same bytes with the same release record. `bash scripts/build-artifacts.sh` is a local sample only (`artifacts/local-sample/`), not the release pair. Choose one deployment route per artifact: the manual path below, this module's guarded scripts (10 for baseline, 21 for candidate), or Module 4's deploy script under its own prerequisites. Never repeat a deployment through another route. The manual path's guard is not equivalent to Module 4's additional target and replacement checks; the operator must independently verify authorization and target.

### S3. Local check

```bash
bash scripts/00-local-check.sh
```

Exit 0 required. It makes no Azure call, cannot verify the live target, and reports whether `artifacts/` is the shared pair.

### S4. Release record: pin the pair

```bash
cp release-record.releaseflow.template.json release-record.json   # then paste your Module 1 targetFit section over the placeholder
export RELEASE_RECORD="$PWD/release-record.json"   # the ONE selected record: scripts, checks, editor and Module 4 all use it
```

**The selected record is the single source of truth.** Every Module 3 script, `validate_release_flow.py` (with no path argument) and Module 4's gate, deploy and render scripts read `$RELEASE_RECORD` when it is set, and the module default `./release-record.json` otherwise; a relative value is made absolute from the folder you run in, so always export an absolute path. The validator prints the record it checked (`RECORD: <path>`) and the gates print theirs: confirm it is the one you mean. **Retake:** keep the finished record, then `cp release-record.releaseflow.template.json release-record.take2.json`, paste the targetFit section, pin the same pair's digests (S4), `export RELEASE_RECORD="$PWD/release-record.take2.json"`, and redo S5-S7 against it. Open it with `${EDITOR:-code} "$RELEASE_RECORD"`. Export the **same** variable in every terminal and in the Module 4 folder; a new shell without it silently falls back to the default record, so run `echo "$RELEASE_RECORD"` first.

Set `releaseFlow.baselineArtifact.sha256` and `releaseFlow.candidateArtifact.sha256` to the two digests S2 printed. **The pair is fixed here, before anything is deployed:** never edit a digest to match a different build. Leave `policy.sha256` and every checkpoint empty for now. `RELEASE_RECORD=<path>` makes every script use another record; a finished run's record is **preserved**, and a retake starts a new record at a new path (the pre-baseline gate refuses a record that already holds promotion checkpoints).

### S5. Owner completes and approves the policy sections, and the approved policy is hashed (BEFORE the baseline is deployed or observed)

The release record pins `validation-policy.md` by SHA-256, and Module 4's gate requires the telemetry section inside **this same file**. Chronology: owner approves, **the approved policy's hash is recorded in `release-record.json` before the baseline is deployed or observed** (step 4 below), then the baseline state is settled (S7: reuse the existing one or seed it) and really observed (Clip 2 beat 2.1, UTC captured inside the check), then the baseline checkpoint and the remaining checkpoints are recorded (Clip 2 beat 5), then validate and gate, then exposure (Clip 3). The baseline UTC and markers are only ever real observations, never filled in early. Nothing here is invented by the course.

1. Copy `## Telemetry evidence policy` from `telemetry-evidence-policy-section.template.md` (in this folder; every value is a `<placeholder>` that the policy gate rejects until the owner fills it) to the end of `validation-policy.md`. Optionally (only if your Module 6 recovery plan applies) also copy `## Post-recovery observation policy` from `../module-06-recovery-decisions-and-handoff/post-recovery-policy.template.md`.
2. The **owner** replaces every `<...>` placeholder (scope, window, minimum samples, freshness, owner) and records their own approval reference and `approved_utc`. Do this before the hash is recorded (step 4) and before any baseline deploy or observation; any edit after the hash is recorded changes the hash and the gate stops.
3. Keep private owner data (names, ticket links, workspace ids) out of version control: `validation-policy.md` is a tracked starter file here, and an ignore rule would not untrack it. Edit a private clone or copy, or run `git update-index --skip-worktree validation-policy.md` yourself, and never commit the filled file.
4. **Record the hash now.** Set `releaseFlow.policy.sha256` in the record from S4 to `shasum -a 256 validation-policy.md` (Linux: `sha256sum`). Leave every checkpoint empty: `baseline-confirmed` is filled right after the real baseline observation (beat 2.3, `scripts/record-baseline-checkpoint.sh`) and **before** the candidate is staged; the later checkpoints at beat 5. Module 4's baseline deploy (`--baseline-deploy`) and this module's pre-baseline gate refuse without this recorded hash.

The gate checks completeness and consistency only. A timestamp cannot prove who approved or that approval came first; that remains the owner's attestation. The sibling `../module-04-defining-validation-signals/` is the single source of truth and is **not** vendored here. If it is missing, `scripts/05-policy-gate.sh` stops (exit 2) and exposure and promotion are not allowed.

### S6. Pre-baseline gate (read-only)

```bash
bash scripts/05-policy-gate.sh --pre-baseline
```

**Expect:** `POLICY GATE (pre-baseline): OK ...`. It passes only when the record exists, `policy.sha256` equals the current `validation-policy.md`, both artifact digests are recorded, **no checkpoint from `promotion-decided` on is filled** (a finished run's record is refused: preserve it, start a new one), and Module 4's gate accepts the owner-approved telemetry section. It needs no checkpoint, because the baseline is observed *after* it. Scripts 10, 20 and 21 run this themselves and refuse, changing nothing, if it fails. Manual path: run it yourself before S7 and before beat 2.1.

### S7. Baseline state: pre-existing, or seed a new target (after S6)

Look first; this is read-only: `curl --silent --show-error --max-time 10 --write-out '\nHTTP %{http_code}\n' "$PRODUCTION_URL/release"`.

* **Production already reports `orders-baseline` with HTTP 200:** look at the build too, read-only: `bash scripts/check-build-report.sh production baseline` (production's own `/release/build` self-report must equal the shared baseline manifest). **Match:** pre-existing baseline, deploy **nothing**, go to Clip 2 beat 2.1. **Missing (404), malformed, empty or mismatched report:** **stop for owner review**; a marker alone is never accepted and nothing here replaces it. The report is the app's self-report about five selected files, not remote attestation (`node_modules`, runtime and platform not covered); the owner still confirms the target.
* **Production reports `orders-candidate`:** **stop.** Never deploy the baseline over it as setup; reset with script 90 and the owner.
* **Anything else (a new or unknown target):** one deployment to **production** is needed, off camera, and it **replaces whatever runs there**. Only on a disposable demo target:

```bash
CONFIRM_MUTATION=yes TARGET_HOLDS_NO_NEEDED_CONTENT=yes bash scripts/10-seed-baseline.sh
```

It re-runs the pre-baseline gate and the shared-pair check, deploys `artifacts/orders-baseline.zip` to production once, waits a bounded time (12 checks, 10 s apart) until `/release` says `orders-baseline` **and** production's `/release/build` self-report matches the baseline manifest (otherwise it stops, no loop), and **never prints `BASELINE_CONFIRMED_UTC`**: that only comes from beat 2.1 / script 20, a separate later observation. Manual equivalent (same gate first): `az webapp deploy --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --src-path artifacts/orders-baseline.zip --type zip`, then `bash scripts/check-build-report.sh production baseline`. A plain `az` command consumes no confirmation variable, so **the owner's separate explicit authorization to replace the target must exist, and you must have it in hand, BEFORE you type any manual seed command** (production or staging); the scripts cannot check it. Staging rule: the slot must serve `orders-baseline` **with a matching build report** before beat 3.2 (deploy `artifacts/orders-baseline.zip` to `staging` off camera if you must, only after that same separate authorization if the slot holds anything but a verified baseline, then `bash scripts/check-build-report.sh staging baseline`). An empty or unknown staging slot, or a baseline marker whose report is missing or mismatched, is **refused** by the guard and by script 21, and an already-`orders-candidate` slot is never redeployed. Replacing unknown staging content needs the owner's separate explicit authorization, passed to the guard and script 21 as `STAGING_OVERWRITE_APPROVAL=<owner reference>`; the scripts cannot verify it. **Not executed live.**

## Choose one path

* **Manual (matches the recording):** the beats below.
* **Optional automation (order matters; the gate needs a staging-validated record):** (0) setup S2-S7 first (`use-shared-artifacts.sh`, record with the pair's digests, owner-approved policy hash, `05-policy-gate.sh --pre-baseline`, then `10-seed-baseline.sh` only if the baseline is not already there); (1) `bash scripts/20-confirm-baseline.sh` (prints `BASELINE_CONFIRMED_UTC=` only after `orders-baseline` with HTTP 200 **and** production's `/release/build` self-report matches the shared baseline manifest), then `bash scripts/record-baseline-checkpoint.sh` (writes only `baseline-confirmed` from `evidence/baseline-confirmed.utc`, validates on a copy with the candidate-stage gate, keeps a backup); (2) `CONFIRM_MUTATION=yes bash scripts/21-stage-candidate.sh` (runs the candidate-stage gate `05-policy-gate.sh --pre-stage`, which includes Module 4's ordinary gate; a staging slot that already serves the candidate is a STOP for owner review, not a success: nothing is deployed, no checkpoint is written, and the marker alone is never taken as this take's deployment; unknown staging is refused; after the deploy it verifies staging serves `orders-candidate` with a `/release/build` self-report equal to the candidate manifest, bounded wait 12 x 10 s, else exit 1 with no checkpoint suggestion), then `bash scripts/22-validate-staging.sh` (asserts release identity, readiness, fixed order and the candidate build report; exits non-zero on any failure, and then you record nothing and expose nothing); (3) record the selected record `"$RELEASE_RECORD"` (the hash was already recorded in S5 step 4 and `baseline-confirmed` in step 1; now `candidate-staged` and `staging-validated`, UTC taken when you record them) and run the validator with `--through staging-validated --policy-file validation-policy.md`; (4) `bash scripts/05-policy-gate.sh` (read-only, must print `POLICY GATE: OK`); (5) `CONFIRM_MUTATION=yes bash scripts/30-route-sample.sh`, then decide against `validation-policy.md` and, only on advance, run the beat 3 `DECISION_UTC` block (scripts do not decide for you or capture it); (6) `CONFIRM_MUTATION=yes bash scripts/31-promote-candidate.sh` (re-gates itself); (7) `CONFIRM_MUTATION=yes bash scripts/32-verify-production.sh`. Run **instead of** the manual mutations, not in addition. Each script prints its target and reset command first. Running the gate right after the baseline is wrong: it stops, because no staging-validated record exists yet.

Bounded retry: if a `curl` fails or times out, wait 10 s and retry **once**; if it fails again, stop and investigate. Do not loop. A swap or deploy that errors: read the message, do not re-run blindly; check both markers first.

## Clip 2 — Stage and validate candidate

Helper for every curl below: `curl ... --write-out '\nHTTP %{http_code}\n'` prints the body, then the status.

| Beat | Command (exact) | Script | Expect (illustrative) |
| --- | --- | --- | --- |
| **1** Read policy | Open `validation-policy.md` | - | Signals, advance/hold criteria, recovery boundary |
| **2.1** Production marker | The guarded block below (one paste) | 20 | Prints `production /release/build equals the shared baseline manifest (<n> selected files)` (the app's self-report, not attestation), then `orders-baseline HTTP 200` and `BASELINE_CONFIRMED_UTC=<utc>`. Any other body, status or curl error, or a missing, malformed or mismatched build report, prints `REFUSED` and leaves `BASELINE_UTC` empty: take **no** UTC, stop. The UTC comes only from inside the check, after both the marker and the report passed, never from a separate `date` |
| **2.2** List slots | `az webapp deployment slot list --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --query "[].{slot:name, host:defaultHostName, state:state}" --output table` | 20 | A `staging` row with its own host name |
| **2.3** Record the baseline checkpoint | `BASELINE_UTC="${BASELINE_UTC:-}" bash scripts/record-baseline-checkpoint.sh` | record-baseline-checkpoint.sh | Prints `RECORDED baseline-confirmed utc=<the 2.1 UTC>`; the 3.2 guard needs this. No Azure call, no network. Refuses (record unchanged) when the UTC is empty, malformed or future, when any checkpoint is already filled, or when the candidate-stage gate (incl. Module 4's ordinary gate) rejects the result |
| **3.1** Fingerprint | `shasum -a 256 artifacts/orders-candidate.zip` | 21 | Digest equal to the S2/S4 digest (and Module 4's manifest `zipSha256`). Linux: `sha256sum` |
| **3.2** Deploy to staging | `bash scripts/guard-pre-stage.sh && az webapp deploy --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --slot staging --src-path artifacts/orders-candidate.zip --type zip` | 21 (guarded) | Guard prints `POLICY GATE (pre-stage): OK`, both artifacts verified, production and staging both `orders-baseline` (staging's own build report matching the baseline manifest: this is the **pre-deployment** staging baseline report, not the candidate), a fresh `Target check: OK` with the app and slot hosts, `PRE-STAGE GUARD: OK`; then the deployment succeeds (restart wait possible). A staging slot that already serves the candidate, unknown or unreadable staging, or a target mismatch stops the line before `az deploy`: STOP for owner review; do not continue this take from there. The deploy command succeeding proves nothing about the running build: beat 4.5 does |
| **3.3** Production unchanged | `curl --silent --show-error --max-time 10 --write-out '\nHTTP %{http_code}\n' "$PRODUCTION_URL/release"` | 21 | `orders-baseline` / `HTTP 200` |
| **4.1** Staging identity | `curl --silent --show-error --max-time 10 --write-out '\nHTTP %{http_code}\n' "$STAGING_URL/release"` | 22 | `orders-candidate` / `HTTP 200` |
| **4.2** Readiness | `curl ... "$STAGING_URL/health/ready"` (same flags) | 22 | `ready` / `HTTP 200` |
| **4.3** Fixed order | `curl --silent --show-error --max-time 10 --header 'Content-Type: application/json' --data @fixtures/order-validation-request.json --write-out '\nHTTP %{http_code}\n' "$STAGING_URL/orders/validate"` | 22 | JSON with `"valid":true`, `"release":"orders-candidate"`, `HTTP 200` |
| **4.4** Sticky names | `az webapp config appsettings list --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --slot staging --query "[?slotSetting].name" --output tsv` | 22 | Setting **names** only (may be empty if none are sticky) |
| **4.5** Assert the staging evidence | `bash scripts/check-staging-candidate.sh` | 22 | Read-only; four `PASS` lines (release identity `orders-candidate` HTTP 200; readiness `ready` HTTP 200; fixed order HTTP 200 with `valid=true` and release `orders-candidate`; staging `/release/build` equals the shared **candidate** manifest) and `STAGING CANDIDATE CHECKS: all passed`. Any `FAIL` line exits non-zero: **do not** record `candidate-staged` or `staging-validated`, do not expose; stop and ask the owner. The build report is the app's self-report about five selected files, not remote attestation (`node_modules`, runtime and platform not covered) |
| **5** Record | Fill `releaseFlow` in the selected record (`${EDITOR:-code} "$RELEASE_RECORD"`): `policy.sha256` (already recorded in S5 step 4; re-check it still equals `shasum -a 256 validation-policy.md`), `baselineArtifact.sha256` and `candidateArtifact.sha256` (both already pinned in S4; re-check they equal the zips), `slotStickySettingNames`, checkpoints `candidate-staged` and `staging-validated` (`baseline-confirmed` is already recorded at beat 2.3; do not touch it), **only after beat 4.5 (or script 22) passed**, (UTC taken when you record them, never earlier than the baseline UTC) with both markers | - | Check (draft step 6.11): `python3 scripts/validate_release_flow.py "$RELEASE_RECORD" --through staging-validated` prints `OK` and `RECORD: <your path>`; later checkpoints may stay empty |

**Beat 2.1 guarded block (narrator pastes exactly this):**

<!-- baseline-block -->
```bash
unset BASELINE_UTC
baseline_check() {
  local out code body
  out="$(curl --silent --show-error --max-time 10 --write-out '\nHTTP %{http_code}' "$PRODUCTION_URL/release")" || { echo "REFUSED: curl failed; baseline NOT confirmed, no UTC captured" >&2; return 1; }
  code="${out##*HTTP }"; body="$(printf '%s' "${out%$'\n'HTTP *}" | tr -d '\r\n ')"
  if [ "$code" != 200 ] || [ "$body" != orders-baseline ]; then
    echo "REFUSED: got '$body' with HTTP $code, need exactly orders-baseline with HTTP 200; no UTC captured" >&2; return 1
  fi
  bash scripts/check-build-report.sh production baseline || { echo "REFUSED: the marker is served but production's /release/build self-report does not match the shared baseline manifest; baseline NOT confirmed, no UTC captured" >&2; return 1; }
  BASELINE_UTC="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '%s HTTP %s\nBASELINE_CONFIRMED_UTC=%s\n' "$body" "$code" "$BASELINE_UTC"
}
bash scripts/05-policy-gate.sh --pre-baseline && baseline_check
```
<!-- /baseline-block -->

The last line chains the S6 **pre-baseline policy gate** (`&&`) in front of the observation: if the approved policy hash is missing or stale, the gate prints `POLICY GATE: STOP` and `baseline_check` never runs, so no marker is read and `BASELINE_UTC` stays unset. The gate is read-only and does not close your shell.

The function returns non-zero (exit status 1) on any refusal, in your current shell, without closing it, and `BASELINE_UTC` stays unset. Use `$BASELINE_UTC` in beat 5. If the variable is unset, repeat the observation once after the bounded wait; do not type a time by hand.

**Beat 3.2 guard (still one action on camera).** `scripts/guard-pre-stage.sh` is read-only, not network-free: it makes three `curl` GETs (production `/release`, staging `/release`, staging `/release/build`) and read-only `az` target checks; it does not deploy or mutate. It runs the **candidate-stage gate** (`05-policy-gate.sh --pre-stage`: current `validation-policy.md` hash, both digests, `baseline-confirmed` recorded with production `orders-baseline`, no later checkpoint filled, and Module 4's **ordinary** gate, the one its candidate deploy needs), checks **both** `artifacts/orders-baseline.zip` and `artifacts/orders-candidate.zip` against Module 4's manifests and the digests in the release record, and requires production to still serve exactly `orders-baseline` (a curl failure, a non-200, or any other body such as `orders-candidate` refuses). Then it **reads staging**: a staging slot that serves `orders-baseline` is OK **only when the app's own `/release/build` report also equals the shared baseline manifest** (a second read-only GET; Module 4's manifest fingerprints of the five selected files). That is the app's self-report about those files, not attestation: `node_modules`, the runtime and the platform are not covered, and the marker alone is never evidence of which bytes run. A missing (404), non-JSON, empty or **mismatched** report, or a manifest with no fingerprints, is treated as unknown content, and so is any other response. An already-`orders-candidate` slot, a 5xx or a transport error stops regardless of replacement authorization. Unknown content, including an empty/404 slot, 403 or a baseline marker without a matching report, is refused unless the owner separately authorized replacement and you exported `STAGING_OVERWRITE_APPROVAL=<reference>`; the guard cannot verify that approval. Finally it reruns `show-target.sh` to compare the approved target and Azure-reported hosts before printing `PRE-STAGE GUARD: OK`. These checks are snapshots: a change between the guard and deploy is still possible. It needs the S1 variables exported (or `.env`). Any failure exits non-zero, and because it is joined with `&&` the `az webapp deploy` is never reached. The deploy itself is the plain CLI command, unchanged. Run it from the module folder with the same selected absolute `RELEASE_RECORD` used throughout the take. Illustrative until observed live: the exact on-screen text of the guard.

**Reset/rollback (Clip 2):** redeploy the same artifact, or `az webapp deploy ... --slot staging --src-path artifacts/orders-baseline.zip --type zip`. Production is untouched.
**What it proves:** the candidate answers at its own endpoint while production still answers baseline. **Does not prove:** behaviour under real traffic, state compatibility, or that warm-up passed.

## Clip 3 — Expose and promote candidate

**Pre-exposure gate (run before beat 1; nothing has been exposed yet).** Needs the record from Clip 2 beat 5 and the completed policy from S5:

```bash
bash scripts/05-policy-gate.sh
```

This wrapper is the required gate for **every** exposure or promotion, including a manual `az` command: it runs `validate_release_flow.py --through staging-validated --policy-file validation-policy.md` (record complete, hash equal to the current policy) **and then** Module 4's telemetry gate. Module 4's gate alone does **not** check the `staging-validated` checkpoint, so it is not sufficient. Containment (clear, reset) is never gated.

`POLICY GATE: OK` is required. On failure: stop, fix the record or ask the owner; do not set a routing rule. The gate is order-safe: policy approved and hashed (S5), pre-baseline gate (S6), baseline state settled (S7), baseline observed with its real UTC (2.1), checkpoints recorded (Clip 2 beat 5), validate and gate (here), then exposure. Scripts 30 and 31 run it again themselves.

| Beat | Command (exact) | Script | Expect (illustrative) |
| --- | --- | --- | --- |
| **1** Current distribution (start condition: no positive percentage, no rule for a slot other than `staging`; script 30 refuses otherwise because `clear` removes ALL rules) | `az webapp traffic-routing show --resource-group "$RESOURCE_GROUP" --name "$APP_NAME"` | 30 | No rule with a percentage above 0 for `staging`. A new slot may list a `staging` rule at 0 percent: that is "no exposure", not an error |
| **2.1** Set 10 percent | `az webapp traffic-routing set --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --distribution staging=10` | 30 (guarded) | A `staging` rule at 10 |
| **2.2** Count | `for i in $(seq 1 20); do curl --silent --show-error --max-time 10 --write-out ' HTTP %{http_code}\n' "$PRODUCTION_URL/release"; done \| sort \| uniq -c` | 30 (guarded automation of this beat; it also HOLDs on any non-2xx or curl error) | Illustrative: `  18 orders-baseline HTTP 200` / `   2 orders-candidate HTTP 200`; not exactly 18/2. **Any non-200 line or curl error = HOLD** per `validation-policy.md` |
| **3** Decide | Compare checkpoints and counts with `validation-policy.md`. **Only when you decide to advance**, capture the decision time with the block below, before the re-gate and live-rule review | - (script 30 prints the sample; you decide) | Advance, or hold: `az webapp traffic-routing clear --resource-group "$RESOURCE_GROUP" --name "$APP_NAME"` and stop (no `DECISION_UTC` on a hold) |
| **4** Swap (re-run the gate first; if a sample rule is still live you must have reviewed it, then add `LIVE_RULE_REVIEWED=yes` to script 31) | `date -u +%Y-%m-%dT%H:%M:%SZ && az webapp deployment slot swap --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --slot staging --target-slot production && date -u +%Y-%m-%dT%H:%M:%SZ` | 31 (guarded) | Start time, success, end time |
| **5.1** Clear | `az webapp traffic-routing clear --resource-group "$RESOURCE_GROUP" --name "$APP_NAME"` | 32 (guarded) | No error |
| **5.2** Confirm | same as beat 1 | 32 | Script 32 verifies **no positive routing percentage remains** (zero-percent entries are accepted) and **fails (exit 1) on unreadable output** |
| **6.1** Production | curl `"$PRODUCTION_URL/release"` (as 2.1) | 32 | `orders-candidate` / `HTTP 200` |
| **6.2** Staging | curl `"$STAGING_URL/release"` (as 4.1) | 32 | `orders-baseline` / `HTTP 200` |
| **7** Semantic check | as 4.3 but against `"$PRODUCTION_URL/orders/validate"` | 32 | `"valid":true`, `"release":"orders-candidate"`, `HTTP 200` |
| **8** Pinned client | `curl --silent --show-error --max-time 10 --cookie "x-ms-routing-name=staging" "$PRODUCTION_URL/release"` | 32 | `orders-baseline` (cookie names the slot `staging`, which now holds baseline) `[VERIFY-at-record-time]` |
| **9** Record | Add `exposureSample` (20 requests, the two counts), `affinityCheck`, checkpoints: `promotion-decided` with utc = `$DECISION_UTC` (from beat 3, never the swap time), `promoted` with the swap time from beat 4 (not earlier than `DECISION_UTC`), `production-verified` with the time you record it | - | Check (draft step 9.9): `python3 scripts/validate_release_flow.py "$RELEASE_RECORD" --through production-verified` prints `OK` and `RECORD: <your path>` |

**Beat 3 decision-time block (exact; run only at the moment you decide to advance):**

```bash
DECISION_UTC="$(date -u +%Y-%m-%dT%H:%M:%SZ)"; echo "DECISION_UTC=$DECISION_UTC"
```

`DECISION_UTC` is the **decision** time. It is **not** the swap start or end time printed by beat 4; those belong to the `promoted` checkpoint. Order: sample (2.2), decide and capture `DECISION_UTC` (3), re-gate and live-rule review, swap (4, its own start and end times). Keep `DECISION_UTC` in the same shell, or write it down, until beat 9.

**If the promotion gate fails after exposure started:** a 10 percent rule may already be live. Run `az webapp traffic-routing show ...`; clearing it is protective and is **never gated** (`az webapp traffic-routing clear ...`, an operator-authorized action). Do **not** swap anything back unless you have verified both markers and have approval.

**Reset/rollback (Clip 3):** `az webapp traffic-routing clear ...` before the swap is only for aborting or restarting a take; in the normal flow routing is cleared **after** the swap at beat 5.1. A swap-back is **never** automatic or a routine rerun. First contain independently (an authorized operator clears routing if a rule is live), then read **both** slot markers (production and staging `/release`) and get the owner's explicit approval. Only if production is `orders-candidate` **and** staging is `orders-baseline`, and approval is recorded, may the swap be repeated, preferably via `CONFIRM_MUTATION=yes RESET_SWAP=yes bash scripts/90-reset-slots.sh` (it re-checks both markers and refuses otherwise). Afterwards confirm both markers again.

**Cookie facts (Microsoft Learn, fetched 2026-11-16):** a client automatically routed to a slot is pinned for **one hour** or until its cookies are deleted; `x-ms-routing-name=staging` means the staging slot, `self` the production slot; the same name works as a query parameter. The platform sets the cookie on a routed response, so a clean `curl` without a cookie jar never carries it. Beat 8 **supplies** the cookie by hand; whether a cleared rule still honours a hand-supplied cookie is **unobserved** until a live run.

**Sample-size note:** 20 clean requests prove only that both releases answer. They cannot show an exact split. The configured rule is not per-request evidence.

**Screen prep / start condition (Clip 3):** before beat 1 the routing list must hold no rule with a percentage above 0 and no rule naming a slot other than `staging`. `az webapp traffic-routing clear` removes **all** rules (in the normal flow it runs once, after the swap at beat 5.1; before the swap it is only for aborting or restarting a take), so script 30 (preflight) stops with exit 1 if either is present. Script 90 with `RESET_SWAP=yes` swaps back only when production is `orders-candidate` **and** staging is `orders-baseline`; it checks markers and prints the current routing before clearing.

## Normal flow vs emergency

* **Normal:** gate OK, expose, decide, re-gate, swap (review a live rule with `LIVE_RULE_REVIEWED=yes`), clear after the swap, verify.
* **Emergency or containment:** `traffic-routing clear` (manual or script 32), script 90 and its reset are **never behind the policy gate**; a failed gate must not trap anyone in unsafe traffic. They keep their own `CONFIRM_MUTATION`, marker and routing checks. Swap-back is never suggested automatically: verify both markers and approval first.

## Verify and clean up

Final state for the next take: production `orders-baseline`, staging not production-serving, no routing rule (`traffic-routing show`). No cloud resource is created by this module; teardown of the plan is owner-run (README).

## Command check against Microsoft Learn (2026-11-16)

| Command / flag | Result |
| --- | --- |
| `az webapp deploy --resource-group --name --slot --src-path --type zip` | All listed; `--type` accepts `zip` |
| `az webapp config appsettings list --slot` | Listed (`--slot -s`). `slotSetting` is a field in the JSON output; this repo only reads it through `--query`; **output shape unobserved** |
| `az webapp traffic-routing set --distribution staging=10`, `show`, `clear` | Listed; "unused traffic goes to production" |
| `az webapp deployment slot swap --slot staging --target-slot production` | Listed; `--action` defaults to `swap` |
| `x-ms-routing-name` | Behaviour as stated above |

No flag in the draft was wrong; no command text changed.

## Execution ledger

The course ledger for the Node sample (L1-L9) does not apply to this .NET adaptation and was removed.

| Level | Status |
| --- | --- |
| static/syntax | `bash -n` on every script and YAML parse of the pipelines (parsed with Python yaml only; **not compiled by Azure DevOps**) |
| local-smoke | .NET build of the pair and local HTTP checks (`/release`, `/release/build`, `/health/ready`, `POST /orders/validate`); offline stub `az`/`curl` suite carried over from the course |
| sandbox-integration | **not-run** |
| live-end-to-end | **PENDING (author-owned).** Needs the .NET runtime on both slots, Application Insights connection string, hosted-agent NuGet restore of `Microsoft.OpenTelemetry` (unverified) |
