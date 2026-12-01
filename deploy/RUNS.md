# Recorded runs (operations evidence)

Lives on branch `recording-evidence`, not `main`, so `main` still matches the
artifacts built by run 64.

## Module 3 pair (healthy candidate)

Source commit `3de37aee1b4347820332f3b0e2afbb9c6c556fc8` (PR 15).

| Pipeline | Run | Result |
|---|---|---|
| orders-release-pair | 64 | succeeded (retained artifact `orders-release-pair`) |
| orders-stage | 65 | succeeded |

Observed after run 65 (2026-12-01):
- Production: `orders-baseline`, rules `baseline`. Staging: `orders-candidate`,
  rules `candidate` (a slot stop/start was needed; before it the slot reported
  rules `baseline` for the candidate files).
- `/orders/validate`: USD and EUR both 200 on production and staging.
- Traffic routing `[]`. `orders-promote` not run.
- Application Insights: rows for `orders-baseline` and `orders-candidate`.

## Defect pair (separate failure/recovery scenario)

Source `31b17c56e50e763b27c8f537f3ea0d7590aaf772`: release-pair run 59, stage
run 61 (succeeded). Candidate rejects valid non-USD orders (EUR 422). Not the
same artifact as run 64. Source can reproduce it with `-p:SeededDefect=true`.

## Earlier failed stage runs

44 YAML `env` placement; 48 production baseline hash differed; 52 warm-up
timeout; 56 same-size DLL skipped by zip deploy; 60 staging already held a
candidate (guard refused).
