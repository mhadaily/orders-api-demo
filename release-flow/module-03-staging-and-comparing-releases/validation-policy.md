# Orders API validation policy (prepared; Module 4 explains how to design it)

Written **before** any exposure. Applies to candidate `orders-candidate` with
retained baseline `orders-baseline`.

## Signals and criteria

| # | Signal | Where | Advance if | Hold if |
| --- | --- | --- | --- | --- |
| 1 | Readiness | `GET <staging>/health/ready` | HTTP 200 | anything else |
| 2 | Identity | `GET <staging>/release` | body is exactly `orders-candidate` | any other body |
| 3 | Semantic check | `POST <staging>/orders/validate` with a request that satisfies the Orders API valid-order contract; `fixtures/order-validation-request.json` is one pre-exposure smoke input | HTTP 200 and `"valid":true` for a valid order | non-200 or `"valid":false` for a valid order |
| 4 | Exposure sample (optional) | 20 clean requests to production while `staging=10` | at least one `orders-candidate`; no request errors | any request error, or zero `orders-candidate` |

## After promotion

Production `/release` is `orders-candidate`; staging `/release` is
`orders-baseline`; routing rules cleared; the semantic check on production is
HTTP 200 with `"valid":true`.

## Roll back / restore boundary

**Rollback** here means: swap the same two slots again so production serves
`orders-baseline`, and clear any routing rule. The retained baseline is the
release now in `staging` after the swap, plus `artifacts/orders-baseline.zip`.
**Not restored by a swap:** anything the candidate wrote outside the app
(databases, queues, external systems), and slot-sticky settings (they stay with
the slot). This sample writes nothing.

## Notes

* Routing sample size: 20 requests cannot show an exact 90/10 split. Use the
  count only to see that both releases answer. A client already carrying an
  `x-ms-routing-name` cookie is pinned to that slot and is not a clean sample.
* Warm-up proves the app started, not that it behaves correctly: criteria 1-3
  are the application's own signals.
* The fixed USD fixture is one smoke input, not complete semantic coverage.
  The valid-order rule applies to any request that satisfies the API contract;
  add representative variants when revising the policy or validating future candidates.
* Percentages here are illustrative, not recommendations.
