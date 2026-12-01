<!--
Telemetry evidence policy section - TEMPLATE (Module 4). NOT approved. No value below is a default.

WHAT THIS IS
  The section the decision owner adds to Module 3's validation-policy.md so the policy that
  gates exposure also says: which telemetry counts, the evidence window, the minimum sample,
  the freshness limit, who may advance / hold, and who approved it and when.

ORDER (this is the point - do it BEFORE Module 3 records the hash)
  1. The owner fills every <...> below and records the approval somewhere durable (ticket,
     pull request, change record) -> approval_reference.
  2. The owner also finishes any other section Module 6 will need
     (for example '## Post-recovery observation policy') so the file is COMPLETE.
  3. Paste this block (from BEGIN to END, without the markers) into Module 3's
     validation-policy.md. Nothing outside the block is changed by Module 4.
  4. Only then compute: shasum -a 256 validation-policy.md and record it as
     releaseFlow.policy.sha256 in release-record.json, with the baseline-confirmed
     checkpoint (Module 3, step 5).
  5. bash scripts/05-policy-gate.sh must print OK before any exposure.

NEVER RETROFIT
  Do not add or change this section after the policy hash has been recorded. The gate will
  stop: the file no longer matches releaseFlow.policy.sha256. Start a NEW approved release
  record (new hash) or, if you must add telemetry rules later, use a properly described
  later addendum (telemetry-policy.template.md). An addendum is not the policy that was
  used to gate exposure and must never be described as if it were.

approved_utc must be no later than the baseline-confirmed checkpoint in the release record.
This module checks completeness and consistency; it cannot confirm a person approved it.
One `key: value` per line inside the section; the section ends at the next heading of the
same or a higher level, so a separate '## Post-recovery observation policy' (Module 6) is
not read here and does not collide.
-->
<!-- BEGIN telemetry evidence policy section -->
## Telemetry evidence policy

Owner-approved before the policy hash is recorded and before any exposure. One `key: value` per line.

- telemetry_scope_workspace_label: <masked workspace label, never IDs>
- telemetry_scope_app_role_name: <AppRoleName the app reports; the value every query filters on with AppRoleName ==>
- telemetry_scope_release_identity_field: <Properties["releaseId"] or AppVersion>
- window_rule: <one sentence: when the window starts and how long it runs, for example "starts after the candidate-staged checkpoint">
- window_minutes_max: <whole number of minutes, at least 1>
- minimum_attributed_requests_per_release: <whole number, at least 1, counted for EACH release>
- freshness_limit_minutes: <whole number: the newest candidate row may be at most this old when the queries run>
- decision_owner: <named person or accountable role who makes the advance, hold or recover decision>
- approved_by: <named person who approved this section>
- approved_utc: <UTC time of approval, for example 2026-01-31T14:05:09Z; no later than baseline-confirmed>
- approval_reference: <ticket, pull request or change-record identifier>
<!-- END telemetry evidence policy section -->
