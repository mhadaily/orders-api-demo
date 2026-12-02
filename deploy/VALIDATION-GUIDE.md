# Validate production against staging

Compare the **already deployed** Orders API releases. No local build, redeployment,
slot swap or traffic change is needed. Use the real .NET app, not the old
`module-04-defining-validation-signals/app/server.js` sample.

Start with [validation-policy.md](validation-policy.md): a valid order must
return HTTP 200 **and** `"valid":true`.

Run Bash commands from the application repository root. You need curl; the final
telemetry query also needs Python 3 and Azure CLI signed in with read access to
your Application Insights component. No connection string is needed.

## 1. Check which release each slot serves

These are the existing course URLs; substitute your own if following along.

```bash
PRODUCTION_URL=https://gmb-orders-ps-mh-2026.azurewebsites.net
STAGING_URL=https://gmb-orders-ps-mh-2026-staging.azurewebsites.net

curl -sS --max-time 20 -b 'x-ms-routing-name=self' "$PRODUCTION_URL/release"
curl -sS --max-time 20 "$STAGING_URL/release"
```

The prepared state is production = `orders-candidate`, staging = `orders-baseline`.
Read the actual markers; slot names are not release identities. The production
cookie bypasses any percentage routing so this check targets production.
Stop if a request fails or the markers differ from the selected release record.

## 2. Open the two sample requests

- [USD request](order-validation-request.json)
- [EUR request](order-validation-request-eur.json)

These are synthetic orders, not customer data. Items and prices match; currency
and order ID differ. Both are valid inputs. Curl's `--data @file` sends the file
as the JSON request body; `/orders/validate` does not persist an order.

## 3. Compare readiness and order validation

Record one UTC window around these checks. Stop on a timeout or unexpected response.

```bash
START=$(date -u +%FT%TZ)

curl -sS --max-time 20 -b 'x-ms-routing-name=self' "$PRODUCTION_URL/health/ready"
curl -sS --max-time 20 "$STAGING_URL/health/ready"

# Production: USD, then EUR.
curl -sS --max-time 20 -b 'x-ms-routing-name=self' \
  -H 'Content-Type: application/json' --data @deploy/order-validation-request.json \
  -w '\nHTTP %{http_code}\n' "$PRODUCTION_URL/orders/validate"
curl -sS --max-time 20 -b 'x-ms-routing-name=self' \
  -H 'Content-Type: application/json' --data @deploy/order-validation-request-eur.json \
  -w '\nHTTP %{http_code}\n' "$PRODUCTION_URL/orders/validate"

# Staging: the same inputs.
curl -sS --max-time 20 \
  -H 'Content-Type: application/json' --data @deploy/order-validation-request.json \
  -w '\nHTTP %{http_code}\n' "$STAGING_URL/orders/validate"
curl -sS --max-time 20 \
  -H 'Content-Type: application/json' --data @deploy/order-validation-request-eur.json \
  -w '\nHTTP %{http_code}\n' "$STAGING_URL/orders/validate"

sleep 1
END=$(date -u +%FT%TZ)
printf '%s to %s\n' "$START" "$END"
```

The one-second pause keeps the last request inside the query's exclusive end bound.
For the prepared healthy releases, both readiness checks return `ready`, and all
four orders return HTTP 200 with `valid:true`. The order response's `release`
field attributes each result. A ready app can still fail an order check.

## 4. Review the matching telemetry

Keep the same terminal/window. Allow for ingestion delay; do not widen the window
to find a preferred result.

```bash
python3 deploy/validation/run_query.py validation-operations \
  --start "$START" --end "$END" \
  --release orders-baseline --release orders-candidate
```

This helper runs [validation-operations.kql](queries/validation-operations.kql)
against Application Insights' `requests` table. It groups readiness and USD/EUR
results by emitted `releaseId`. Add `--print-query` to inspect the exact KQL;
use `--app YOUR_COMPONENT --resource-group YOUR_GROUP` for your own resource.

## 5. State what the evidence supports

Apply the existing [valid-order rule](validation-policy.md):
HTTP 200 **and** `valid:true`. Both releases may pass these smoke checks; do not
invent a failure. One request per input does not establish a production SLO or
approve a release. Missing identity, too little data or stale records means
insufficient evidence, not success.

The main path does not use the example GREEN/RED classifier's illustrative
thresholds as production policy. For the separately labelled, captured EUR
failure and diagnostic exercises, see the optional
[isolated exercise](validation/ISOLATED-EXERCISE.md). It is not a production incident.
