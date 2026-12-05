# Health of the demo environment (detect and check failures)

When something seems wrong, look at the sections **from top to bottom**. The text above each table says what to suspect and where to fix it. Change the period with "Period" above (default: 1 day).

| Order | Section | What it tells you |
|---|---|---|
| 1 | Stages of the data path | Where the flow stopped, including failures that raise no error (a paused Fabric capacity, a stopped mock job, a broken eventstream connection) |
| 2 | Resource health, Azure service health, Fabric capacity | Whether the cause is in the Azure platform or in our own configuration |
| 3 | Errors (API Management, apps, Azure services) | What is failing: an expired certificate, a schema violation, a quota limit, a failed connection |
| 4 | Flow of proposals | Whether the business is running. Many expired proposals mean decisions are not keeping up |

**This workbook is for looking only. It does not notify anyone when nobody is watching.** Notifications need alert rules and action groups; in this demo there is only Application Insights' detection of a sudden rise in failures. The demo is supported on weekdays from 9:00 to 20:00 Japan time (02 NFR-03).

**How to fix** (scripts in `infra/scripts/ops/`; usage in the README of that folder):

- The Fabric capacity is paused, or the mock jobs are stopped: `demo-power.ps1`
- Inbound requests get 403 (expired client certificate): `demo-certs.ps1`
- Fabric cannot read from Event Hubs (for example after the shared access key changed): `evh-sas-rotate.ps1`
- The daily run did not start: run it now with `demo-daily.ps1`

**Not visible here:** failures inside Fabric (pipelines, notebooks, Activator rules) do not reach Azure Monitor. Check them in the Fabric portal's Monitoring hub. If stage 4 "Agent launched" in section 1 has stopped, suspect Fabric first.