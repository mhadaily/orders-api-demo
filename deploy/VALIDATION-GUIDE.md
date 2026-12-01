# Module 4 validation guide: define validation signals (learner path)

This is the **main path** for Module 4. It uses the real .NET Orders API in this repository
(`src/Orders.Api`) and Application Insights. The older Node scaffold under
`module-04-defining-validation-signals/` is superseded; do not deploy it.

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
9. **Insufficient: missing identity.** Same records, but the identity is mapped from a field the app does not
   emit (`buildSha`). Every record becomes `(missing identity)`, so the verdict is `INSUFFICIENT`, not green.
   ```bash
   python3 deploy/validation/run_query.py validation-comparison $W --identity-key buildSha
   ```
10. **Insufficient: thin sample.** Same data, window cut after the first four baseline requests.
    ```bash
    python3 deploy/validation/run_query.py validation-comparison --start <WINDOW_START> --end <START+7.5s> --release m4-exercise-baseline
    ```
11. **Insufficient: stale.** Re-run step 7 once the records are more than 30 minutes old (the query uses the
    server's `now()`), or query an older real window. Expect `stale` in `InsufficientReasons`.

`run_query.py` only substitutes the `<PLACEHOLDERS>` from `criteria.illustrative.json` into
`deploy/queries/validation-*.kql` and calls `az monitor app-insights query`; `--print-query` shows the
exact KQL. The earlier `request-comparison.kql` is unchanged.

## Unrun / out of scope

Nothing here approves a release or proves production safety. Local runs prove the code path; the Azure rows
prove the telemetry schema and your query, for this isolated exercise only.
