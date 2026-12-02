# App Service recovery options: example reference

This example maps an observed release state to an option worth investigating.
It is a starting point for your own team's runbook, not an Azure-generated
report, an approval, or proof that an operation is safe. Confirm the current
state, application compatibility, permissions and owner before acting.

| State to establish | Possible option | Evidence and limits |
| --- | --- | --- |
| A routing rule exposes staging, but no swap occurred | Correct the unintended routing rule | Verify which rule and remaining traffic distribution are intended. Clearing all rules removes every configured split; pinned clients and direct slot requests also need consideration. |
| A swap preview is pending | Complete or reset the preview | Confirm the actual preview state and compatible settings before choosing. Do not treat the slots as a completed swap. |
| A swap completed and the baseline remains in staging | Consider a same-slot swap back | Confirm swap history, retained baseline identity and health, and compatibility of data and effective settings. Markers alone are not proof. |
| Staging was overwritten, or its contents cannot be established | Consider redeploying a retained artifact or fixing forward | Verify artifact provenance, availability, configuration and compatibility. Do not swap an unverified staging release into production. |

These are possible paths, not commands to run blindly. A slot operation does not
undo database changes or external side effects. Keep unknowns visible in your
own decision record and verify application behavior after any approved recovery.

Microsoft reference: [Set up staging environments in Azure App Service](https://learn.microsoft.com/en-us/azure/app-service/deploy-staging-slots).
