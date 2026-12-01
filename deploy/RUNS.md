# Orders API deployment evidence

## Run 77 swapped, then failed a later smoke probe — 2026-12-01

[Promotion run 77](https://dev.azure.com/globomantics-devops/globomantics-orders/_build/results?buildId=77)
used release-control source `f2663d6abdc1a481e92c2cdd92779b61b8a060e5`
and retained pair build 68/source `8f84da37465e1779c92bcb537f149d7273cda42b`.
Exposure and manual review completed. Its production task performed a real
swap and logged `PROMOTED_UTC=2026-12-01T20:30:58Z`.

The task later logged production candidate identity/build verification at
20:34:34 UTC. That message did not include business validation. The subsequent
fixed-order POST exceeded its 10-second curl timeout and exited 28 before the
final staging check or `PRODUCTION_VERIFIED_UTC`. Run 77 therefore remains
**failed**, even though its swap took effect.

A separate subsequent observation returned production candidate and HTTP 200
`valid:true`, but the requests took about 12 seconds. A later read-only check
with the corrected 30-second diagnostic bound timed out on `/release`; it did
not complete validation. These are individual observations, not proof of
acceptable performance or a successful release.

The owner subsequently reported reverting the swap while the app was still
starting, and requested no further live checks. No post-reversal endpoint
state is asserted here. No second swap, redeployment or restart was performed
as part of the diagnostic correction.

The script now distinguishes identity/build checks from business validation,
reports endpoint-specific transport failures, and provides read-only
`validate-production` for an **already-promoted** candidate. Do not run that
command as a baseline-state check or rerun promotion merely to repair the
historical result. See [README.md](README.md) for its exact preconditions.

## Verified staging release, 2026-12-01

| Item | Observed value |
| --- | --- |
| Application source | `8f84da37465e1779c92bcb537f149d7273cda42b` |
| Release-pair build | [68](https://dev.azure.com/globomantics-devops/globomantics-orders/_build/results?buildId=68), succeeded |
| Staging run | [69](https://dev.azure.com/globomantics-devops/globomantics-orders/_build/results?buildId=69), succeeded |
| Candidate staged | `2026-12-01T19:00:30Z` |
| Staging validated | `2026-12-01T19:00:34Z` |
| Production at that checkpoint | `orders-baseline`, rules `baseline` |
| Staging at that checkpoint | `orders-candidate`, rules `candidate` |
| Temporary routing at that checkpoint | `[]` |

Baseline ZIP SHA-256:
`12f07c0e3e34555b5a8a271c2d8c6fc6496cc556e4306ba9cebdf6f0f04c01c5`.

Candidate ZIP SHA-256:
`b5ca8154eaf0359248abd64c45bb782743a3affaaf7c5451bf72da9397f6a54d`.

The corrected candidate accepts both USD and EUR valid orders. Run 69 verified
the running rules as well as file hashes after an explicit process restart.
Earlier run 65 did not catch a stale process; do not use it as evidence that
the corrected runtime guard ran.

These are historical observations, not a guarantee of current endpoint state:

- Production: <https://gmb-orders-ps-mh-2026.azurewebsites.net/release>
- Staging: <https://gmb-orders-ps-mh-2026-staging.azurewebsites.net/release>

## Exposure and promotion

[Run 74](https://dev.azure.com/globomantics-devops/globomantics-orders/_build/results?buildId=74)
used release-control source `1adb394` and the retained build 68/source above.
Its initial production check succeeded. The route task set 10% staging routing
at `2026-12-01T19:23:04Z`, then all 20 sampled responses reported baseline.
The task failed; `ReviewExposure` and `Production` were skipped. This is not
a successful canary or promotion, and the sample does not prove a broken app.
Follow-up inspection found that the temporary rule remained active.
The authorized operator cleared it; the subsequent routing query returned
`[]` during the follow-up ending at `2026-12-01T19:29:32Z`.
These observations are historical, not a current-state guarantee.

[Run 70](https://dev.azure.com/globomantics-devops/globomantics-orders/_build/results?buildId=70)
was canceled before exposure. It is not evidence of a promotion or approval.
No successful promotion is asserted by this staging evidence document.
Inspect the actual later release run and its review history before recording.

`LimitedExposure` changes production traffic routing and must use the production
logical environment. The corrected YAML protects both exposure and the later
swap with that environment's checks. `ReviewExposure` also requires an authorized
reviewer other than the run author. Do not approve on someone else's behalf or
bypass these checks.

Keep the selected artifact source pinned even after release-control changes:
use the corrected pipeline commit with `buildRun=68` and promotion parameter
`releaseSourceCommit=8f84da37465e1779c92bcb537f149d7273cda42b`.
This deliberately distinguishes the release-control code from the selected
application artifact; it does not claim the existing pair was rebuilt from the
later YAML commit.

After any unattended hold, rejection, cancellation or failure, an authorized
operator must inspect and contain routing:

```bash
az webapp traffic-routing clear \
  -g rg-ps-release-rollback -n gmb-orders-ps-mh-2026
```

Verify the actual current state:

```bash
az webapp traffic-routing show \
  -g rg-ps-release-rollback -n gmb-orders-ps-mh-2026
```

No positive staging allocation should remain unattended. Clearing the rule is
not a swap, and it does not prove pinned clients cannot reach staging.

## Telemetry and retained defect

Application Insights `appi-ps-orders-mh-2026` receives real application
telemetry. Compare a fixed UTC window for the selected release and source;
do not mix earlier defective-candidate requests with this healthy release or
call a release marker an immutable build identity.

The separate defective pair remains in build 59 at source
`31b17c56e50e763b27c8f537f3ea0d7590aaf772`; staging run 61 exercised it.
It intentionally rejected valid EUR orders. It is not the healthy pair above.
The source supports explicitly building that failure scenario with
`-p:SeededDefect=true`; doing so creates a different artifact.

The existing App Service plan, Application Insights and Log Analytics can
incur charges. No resource teardown is performed by these evidence steps.
