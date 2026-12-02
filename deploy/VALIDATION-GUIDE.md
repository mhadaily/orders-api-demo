# Validate production against staging

Compare the **already deployed** Orders API releases. No local build, redeployment,
slot swap or traffic change is needed. Use the real .NET app, not the old
`module-04-defining-validation-signals/app/server.js` sample.

Start with [validation-policy.md](validation-policy.md): a valid order must
return HTTP 200 **and** `"valid":true`.

Run curl from the application repository root. For telemetry, sign in to
Azure Portal with read access to your Application Insights component.
No Python runner, Azure CLI, connection string or shell timestamp is needed.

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

Stop on a timeout or unexpected response.

```bash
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
```

For the prepared healthy releases, both readiness checks return `ready`, and all
four orders return HTTP 200 with `valid:true`. The order response's `release`
field attributes each result. A ready app can still fail an order check.

## 4. Run the query in Application Insights

1. Open [validation-operations.kql](queries/validation-operations.kql) and copy
   the whole file. It is ready to paste; there are no placeholders to fill.
2. In [Azure Portal](https://portal.azure.com), open your Application Insights
   resource (course component: `appi-ps-orders-mh-2026`) and select **Logs**.
3. Dismiss the example-query dialog if shown and switch to **KQL mode**.
4. Paste the query. Set **Time range** to **Last 30 minutes**, then click **Run**.
5. Compare `Release`, `Operation`, `Currency`, `Requests`, `Failures` and
   `HttpCodes`. Both release labels must appear before comparing them.

The Portal supplies the time range. This is a recent-activity smoke check,
not an exact count of only the calls you just made: other matching traffic
in those 30 minutes also appears. The relative range moves when rerun.
For a fixed release evaluation, use the Portal's **Custom** absolute range
covering that release's requests; retain the same bounds on retries and record
the selected range, timezone and query time with your result.

For individual request rows, paste
[validation-records.kql](queries/validation-records.kql) instead, keeping the
same time range. It shows timestamp, release, operation, currency and HTTP code.
These queries read the Application Insights component's `requests` table,
not the workspace's differently named `AppRequests` table.

If expected records have not arrived, wait 30 seconds and click **Run** again;
allow at most three such waits before reporting insufficient evidence.
Do not widen the range to find a preferred result or substitute a saved result.

[Portal query interface](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/log-analytics-overview).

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
The optional CLI runner still uses parameterized files under
`deploy/validation/templates/`; those templates are not the Portal queries.
