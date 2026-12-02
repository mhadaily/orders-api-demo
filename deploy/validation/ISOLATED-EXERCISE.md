# Optional: isolated seeded-defect exercise

The [main validation guide](../VALIDATION-GUIDE.md) compares the already deployed
production and staging slots. No local builds are needed for that path.
This optional exercise reproduces the separately captured failure example
without deploying a defective build to either slot. All commands below run
from the application repository root. Do not deploy the older Node scaffold.

## What this exercise is, and is not

- It compares **two new, isolated, local builds** of the current source: `baseline`
  (`m4-exercise-baseline`) and a `candidate` built with `-p:SeededDefect=true`
  (`m4-exercise-candidate-seeded-defect`). The seeded build accepts only USD, so a valid EUR order is rejected.
- They are **not** the Module 3 release pair, not retained healthy pair 68
  (`8f84da37465e1779c92bcb537f149d7273cda42b`) and not the originally defective pair 59
  (`31b17c56e50e763b27c8f537f3ea0d7590aaf772`). They run on `127.0.0.1` and are never deployed.
  Nothing here touches an Azure slot, routing rule or production.
- The thresholds in `deploy/validation/criteria.illustrative.json` are **ILLUSTRATIVE isolated-exercise
  criteria**, not an owner-approved production policy, not an SLO and not a policy that existed before any
  earlier release exposure. The saved Module 3 `validation-policy.md` has the semantic rule (a valid order
  returns HTTP 200 and `valid:true`) but no telemetry minimum or freshness section; this guide does not edit
  or backfill it. A real team must replace every value with its owner-approved one.

## Prerequisites

| Need | Value / how to get it |
| --- | --- |
| .NET SDK | 10.0.x (`dotnet --version`; `global.json` pins it) |
| Python | 3.9+ |
| Azure CLI | signed in (`az login`) with **Reader** on the component to run queries, and permission to read its connection string to send telemetry |
| Component | `appi-ps-orders-mh-2026` in resource group `rg-ps-release-rollback` (subscription `a57b83e1-ecb4-4f9a-9a48-f16f519458ae`). Use your own component if you have one; the course component is shared and may incur charges |
| Offline option | Skip the telemetry step; steps 1-3 still run and show HTTP behaviour. Nothing leaves your machine |

You never need instructor credentials. If you cannot send telemetry, use your own component or stop after step 3.

## Emitted schema (what the app puts in the `requests` table)

Source: `src/Orders.Api/Release/Telemetry.cs`. Role `gmb-orders-api`, 100% sampling
(`SamplingRatio = 1.0`, `TracesPerSecond = null`), every HTTP status >= 400 marked `success = false`.

| Column | Meaning | Origin |
| --- | --- | --- |
| `cloud_RoleName` | `gmb-orders-api` | `AddService(RoleName)` |
| `application_Version` | release marker text | `release-marker.txt` inside the artifact |
| `customDimensions.releaseId` | **release identity** | same marker file, tagged on the request activity |
| `customDimensions.orderCurrency` | `USD`, `EUR`, ... or `other` | only on `POST /orders/validate`, 3 uppercase letters |
| `url`, `resultCode`, `success`, `itemCount` | path, status, pass/fail, represented requests | request telemetry |
| `timestamp`, `cloud_RoleInstance` | event time, host instance (a GUID, **not** controllable) | platform |

Identity mapping: **a record belongs to a release only through `customDimensions.releaseId`.** A record
without it cannot be assigned to any release, so it cannot support a verdict.

## Classification used by the queries

`INSUFFICIENT` is checked first and is never green: missing identity, thin sample (fewer than
`MIN_READINESS`=2 readiness, or `MIN_PER_CURRENCY`=3 per currency), sampled records (`itemCount != 1`),
unknown `success`, or stale (last record older than `MAX_AGE_MIN`=30 minutes at query time). Only then:
`RED` if any readiness probe or valid order failed, else `GREEN`. Readiness (`GET /health/ready`) alone never
decides; a valid order (HTTP 200 and `valid:true`) is the semantic signal.

## Steps (one action each)

Run from the repository root. Pick a scratch folder `OUT=/tmp/m4-exercise` (must not exist yet).

1. **Build the two isolated artifacts.** Expect `exercise-manifest.json` with the source commit and SHA-256 of
   the five files `/release/build` reports; the two `Orders.Api.dll` hashes differ.
   ```bash
   python3 deploy/validation/build_exercise.py --out "$OUT"
   ```
2. **Review the two request bodies.** Same order, only `orderId` and `currency` differ.
   ```bash
   diff deploy/order-validation-request.json deploy/order-validation-request-eur.json
   ```
3. **Offline smoke (no telemetry).** Starts each build on localhost, sends 2 readiness, 3 USD and 3 EUR
   requests per build, prints status codes. Expect baseline EUR `200`, candidate EUR `422`, readiness `200` for both.
   ```bash
   python3 deploy/validation/run_exercise.py --exercise-dir "$OUT" --out "$OUT/offline.json" --run-id offline
   ```
4. **Send the same 16 requests as Azure Monitor telemetry (optional).** The connection string stays in this
   process's environment only: never echo it, put it in a file, or pass it on a command line.
   ```bash
   export APPLICATIONINSIGHTS_CONNECTION_STRING="$(az monitor app-insights component show \
     --app appi-ps-orders-mh-2026 -g rg-ps-release-rollback --query connectionString -o tsv)"
   date -u +%FT%TZ    # note the time: this is your window start
   python3 deploy/validation/run_exercise.py --exercise-dir "$OUT" --out "$OUT/run-results.json" --run-id my-run
   date -u +%FT%TZ    # window end; add ~10 seconds
   unset APPLICATIONINSIGHTS_CONNECTION_STRING
   ```
   Use a window that wraps the two timestamps. Ingestion takes about 1-3 minutes before rows appear.
5. **List the emitted records** (expect 16 rows, ids and currencies as in the schema table).
   ```bash
   W="--start <WINDOW_START> --end <WINDOW_END> --release m4-exercise-baseline --release m4-exercise-candidate-seeded-defect"
   python3 deploy/validation/run_query.py validation-records $W
   ```
6. **Compare readiness with the business operation.** Expect readiness `200` for both, valid EUR failing only on the candidate.
   ```bash
   python3 deploy/validation/run_query.py validation-operations $W
   ```
7. **Classify each release.** Expect baseline `GREEN`, candidate `RED`.
   ```bash
   python3 deploy/validation/run_query.py validation-comparison $W
   ```
8. **Read the evidence-quality checks** (one row per check, with observed versus required).
   ```bash
   python3 deploy/validation/run_query.py validation-insufficient $W
   ```
9. **Insufficient: missing identity.** The same 16 records: the queries first select the exercise cohort by the
   emitted `releaseId`, then this diagnostic deliberately maps identity from a field the app does not emit (`buildSha`). Every record becomes `(missing identity)`, so the verdict is `INSUFFICIENT`, not green.
   ```bash
   python3 deploy/validation/run_query.py validation-comparison $W --identity-key buildSha
   ```
10. **Insufficient: thin sample.** Same data, window cut after the first four baseline requests.
    ```bash
    python3 deploy/validation/run_query.py validation-comparison --start <WINDOW_START> --end <START+7.5s> --release m4-exercise-baseline
    ```
11. **Insufficient: stale (different, historical scope).** The recorded stale example is **not** the isolated
    exercise and is not a pure stale case. It reads the *older production* releases `orders-baseline` and
    `orders-candidate` in the fixed real window `2026-12-01T22:48:00Z` to `23:20:00Z`, read-only, and is not evaluated
    as a release. It is `INSUFFICIENT` for **stale (age 41.9 min) and thin data** (no USD/EUR validations for the
    baseline, no EUR for the candidate): two violations, not one. It only shows that a window with old or thin
    data is never green. For a pure stale case on the isolated releases, re-run step 7 for your own window after
    more than 30 minutes (the query uses the server's `now()`); that was not waited for or recorded here.
    ```bash
    python3 deploy/validation/run_query.py validation-comparison --start 2026-12-01T22:48:00Z --end 2026-12-01T23:20:00Z --release orders-baseline --release orders-candidate
    ```

`run_query.py` only substitutes the `<PLACEHOLDERS>` from `criteria.illustrative.json` into
`deploy/validation/templates/validation-*.kql` and calls `az monitor app-insights query`; `--print-query` shows the
exact KQL. The earlier `request-comparison.kql` is unchanged.

## Fixed recorded evidence (the author's run)

The author's evaluated run used the window below. Run ids such as `m4-20261202b` are labels only; the actual
UTC date was 2026-12-01. An earlier smoke run (`m4-20261202a`, 23:52Z) was not evaluated. Use your own window.

```bash
python3 deploy/validation/run_query.py validation-comparison \
  --start 2026-12-01T23:54:15Z --end 2026-12-01T23:54:40Z \
  --release m4-exercise-baseline --release m4-exercise-candidate-seeded-defect
```

Arguments: `--start` / `--end` UTC window (end exclusive); `--release` repeated once per release identity;
optional `--identity-key` (diagnostic only); `--save FILE` raw JSON; `--print-query` shows the KQL.
Saved copies from that run are local-only in `deploy/recording/module-04/` (gitignored).

## What the responses and files retain

- `GET /health/ready` returns the plain text `ready` with HTTP 200. There is no status JSON, no `READY=true`
  and no release marker in that body.
- `POST /orders/validate` returns JSON `valid`, `orderId`, `total`, `checks[]` and `release` (the marker). The
  seeded-defect EUR rejection shows `currency is supported` with `ok:false`, `valid:false`, HTTP 422.
- `run_exercise.py` saves every request's status and body in its results file. Telemetry keeps only the schema
  columns above, never bodies.
- The EUR request is `deploy/order-validation-request-eur.json`. The rule under test is
  `src/Orders.Api/Release/OrderValidator.cs` (`CandidateRules`; the `SEEDED_DEFECT` branch accepts only USD).

## Unrun / out of scope

Nothing here approves a release or proves production safety. Local runs prove the code path; the Azure rows
prove the telemetry schema and your query, for this isolated exercise only.
