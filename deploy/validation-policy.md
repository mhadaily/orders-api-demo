# Orders API validation policy

## Success criteria

| Signal | Check | Pass if |
| --- | --- | --- |
| Release identity | `GET /release` | The response matches the release selected for that slot. |
| Readiness | `GET /health/ready` | HTTP 200 and body `ready`. |
| Valid-order behavior | `POST /orders/validate` with a valid order | **HTTP 200 and `"valid":true`**, with the expected release label. |

A ready application has not necessarily passed the valid-order check.
For a valid order, a non-200 response or `"valid":false` fails that check.
A timeout leaves the check unverified; investigate rather than assuming success.

## Inputs and release labels

Use the included [USD request](order-validation-request.json) and
[EUR request](order-validation-request-eur.json). Both are valid synthetic orders;
the endpoint validates them without saving orders.

After the sample promotion, the expected labels are `orders-candidate` in
production and `orders-baseline` in staging. Read the actual labels rather
than assuming the slot name identifies a version. Release labels are not
immutable package hashes; keep those hashes in your own release record.

## Evidence and decision boundary

This publishes the sample's existing valid-order rule, not a new approval.
One passing request per input is a smoke check, not proof of overall health.
For telemetry comparisons, keep the selected releases, UTC window and capture
time explicit. Missing identity, too few requests or stale records must not
silently become a pass.

The workload owner must define the required sample size, freshness, latency
limits and decision authority before using this as a production gate. This
file supplies no owner approval or automatic rollback authorization.

Follow [the validation guide](VALIDATION-GUIDE.md) for the commands.
