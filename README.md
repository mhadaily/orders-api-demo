# Globomantics Orders API

A .NET 10 HTTP API with real App Service slot deployment, retained release
artifacts and request telemetry.

Start with [the release guide](deploy/RELEASE-GUIDE.md). It maps the four Azure
Pipelines definitions to their YAML, explains environment permissions and
approvals, and gives the build, staging and promotion sequence.

| Path | Purpose |
| --- | --- |
| `src/Orders.Api/` | Running HTTP API and optional Application Insights telemetry |
| `src/Orders.Contracts/` | Shared order contracts |
| `tests/Orders.Checks/` | Application checks |
| `azure-pipelines.yml` | `orders-api-ci`: build/check/package; optional staging deployment |
| `ci/orders-release-pair.pipeline.yml` | Build baseline and candidate ZIPs once |
| `ci/orders-stage.pipeline.yml` | Stage and validate a selected build |
| `ci/orders-promote.pipeline.yml` | Protected exposure, evidence review, protected swap |
| `deploy/deploy.sh` | The actual guarded Azure CLI operations |
| `.github/workflows/orders-release-pair.yml` | GitHub build alternative |
| `.github/workflows/orders-stage.yml` | GitHub staging alternative, not a second production release |

## Local checks

Install the SDK pinned by `global.json`, then run:

```bash
dotnet run --project tests/Orders.Checks/Orders.Checks.csproj
```

For retained baseline/candidate ZIPs, use a new output directory:

```bash
SOURCE_REVISION="$(git rev-parse HEAD)" bash ci/build-release-pair.sh ./release-pair
```

The builder refuses to overwrite a pair. The normal candidate accepts valid USD
and EUR orders. A separately built `SeededDefect=true` variant is intentionally
different and must never be confused with the healthy release.

## Safety and verification

Cloud operations require your own authorized account, a pre-existing
slot-capable App Service and the permissions described in the release guide.
No subscription, service connection, OIDC trust or approval is created by
cloning this repository. Do not use a customer production app for experiments.

Use your own pipeline logs and the checks in the
[release guide](deploy/RELEASE-GUIDE.md) to verify each release. Publishing
this repository does not prove that the GitHub Azure
login or staging workflow has run. The older `orders-api-github.yml` and
`github-environment-gate.example.yaml` files are preserved comparison material;
the latter intentionally contains no deployment implementation.

Keep local bindings, credentials, downloaded artifacts and private operational
records out of Git. App Service and telemetry resources incur charges until
their owner decommissions them; this repository performs no automatic teardown.
