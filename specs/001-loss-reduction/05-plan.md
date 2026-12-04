---
step: 05-plan
status: approved
iteration: 6
rubric: [A4, A5, B3, B5]
sources:
  - specs/001-loss-reduction/01-problem.md
  - specs/001-loss-reduction/02-spec.md
  - specs/001-loss-reduction/04-architecture-review.md
  - docs/cowork-docs/Theme17_Demo-Environment_Detailed-Design.md (chapters 11–13)
  - docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md (slide 25)
  - Azure Retail Prices API (https://prices.azure.com, 2026-11-02, South India; model unit prices only)
  - T-11 in 06 (early check D-Q05, 2026-11-04) and iteration 2 of 04 (D-27 revised, D-46–D-48)
  - T-12 in 06 and iteration 7 of 04 (D-52–D-55, conclusions of the M0 early checks, 2026-11-04)
  - T-18 in 06 and D-56 in 04 (moving Fabric to Central India, 2026-11-04)
  - D-57–D-59, D-68, D-69 in 02, D-60–D-65 and GAP-30 in 03, D-66, D-67 in 04 (2,000 meters, 30 days, S7, 2026-11-05)
  - Iteration 17 of 04 (D-86: seven pages and app roles for the review screen, demo-only role switch. Request 34 to the planner, 2026-11-29) and T-83 to T-96 in 06
---

# 05 Execution plan

The presentation is on 2027-01-10 (D-03 in 01), 69 days from today (2026-11-02). The demo environment is deployed to Azure as early as possible so that it actually runs and problems are found early (the user's policy, 2026-11-02; D-37). So in M0 we deploy the resource groups and the platform first, and run the early checks (open issues in 04) in the real environment too. After that, the app is built feature by feature, repeating "build locally → deploy → run and fix" (the "How to proceed when deploying early" section of the `implementation` skill).

## Milestones

The deadlines were confirmed by the user (2026-11-02). No work over the year-end holidays (2026-12-26 to 2027-01-04). 12-19 to 12-25, after M3, is a buffer for fixing problems found by running the system.

| # | Name | Done criteria (FR/NFR IDs) | Deadline |
|---|---|---|---|
| M0 | Early deployment of the platform and early checks | The 2 resource groups and the platform (network, private DNS, Key Vault, monitoring, APIM, Event Hubs, Storage, Foundry and models, Fabric capacity, the Container Apps environment on the mock side) are deployed, and the roles in design 5.2 between platform resources are assigned (those involving the Foundry project and Fabric workspace are permissions added later in M1). In that environment, design D-Q01 (mutual TLS), D-Q02 (Fabric inbound protection and managed private endpoints), D-Q03 (Agent Service subnet requirements), D-Q05 (app registration) and D-Q08 (formatting CIM XML with APIM policy expressions) have conclusions, and for those that fail, switching to the default options in 04 has been decided. NFR-04 and NFR-05 are met | 2026-11-13 |
| M1 | Minimum configuration for the 2-minute demo (end to end) | One path works from ingestion to receipt of a proposal: FR-01–FR-11, FR-14–FR-18. Sample data is 2,000 meters and the past 30 days (historical data via `nb_backfill`; D-66 in 04), and S2, S2' and S3 behave as expected. NFR-01 (latency within 5 minutes, daily processing within 30 minutes), NFR-06 (no connection from Azure to the mock side) and NFR-07 (traceability) are met. The review screen is protected by both Easy Auth (only allowed users) and IP restrictions, and the approver is recorded from the sign-in (FR-17; D-46 in 04, D-48 records the adoption decision) | 2026-12-04 |
| M2 | All scenarios and all agents | In addition to M1, FR-12 (A-04), FR-13 (A-05), FR-19, FR-20. S1–S7 all behave as expected (spec AC-01; S7 is D-65 in 03). NFR-08–NFR-12 are met | 2026-12-11 |
| M3 | Evaluation and governance | FR-21 (comparison of 2 models); in the evaluation set, 0 missed approval gates and 0 missed protection rules (success metrics in 02). Step 7 (07-evaluation) is PASS, and the draft final decision of step 8 (08-governance) is out | 2026-12-18 |
| M4 | Rehearsal and freeze | The 2-minute demo succeeds end to end 3 times. Fallbacks for breakage (below) are ready and the recording is captured. Configuration and data are frozen, and certificate expiry is after the presentation date | 2027-01-08 (rehearsals 01-06 to 01-08) |

## Demo scenario (2 minutes) and fallbacks when it breaks

The scenes are the same as the "so what" in 02. Before starting (30 minutes before), resume the Fabric capacity, enable the mock-side jobs and initialise the data (design 12.2). Also sign in to the review screen on a PC disconnected from the corporate VPN (D-46 in 04; open issue #10 in 06).

| Time | Scene | Action | Fallback when it breaks | What to say then |
|---|---|---|---|---|
| 0:00–0:20 | Meter readings arrive in accelerated mode, and A-01 reconciles the loss rate of an area (S3) | Run daily processing immediately (spec F-408) | Show the reconciliation result made the day before with the same action | "Reconciliation is a fixed calculation; generative AI only writes the explanation of the causes." |
| 0:20–0:50 | A-02's enforcement candidates and their evidence. An officer approves each one | Approve on the review screen | Show approval with candidates made the day before (left as `pending_review`) | "A case becomes a candidate only when two or more signs line up. People make the decision." |
| 0:50–1:20 | S2 and S2': even with the same low balance, no disconnection is proposed for a protected customer | Inject a low balance (mock HES/MDMS screen) | Play the recording (captured in M4) | "The agent runner enforces the consumer protection rules as settings." |
| 1:20–1:40 | The mock HES/MDMS comes to fetch the approved proposal and returns a receipt | Show the mock-side screen | Show the mock side's receive log (no connection from Azure) | "Azure does not connect to the utility side. The utility side comes to fetch." |
| 1:40–2:00 | Trace one proposal from source data → trace → decision → receipt | Show the Application Insights trace and the WORM store | Screenshot of the trace | "Every decision is recorded, and we can also measure the cost per business unit." |

Overall fallback: if nothing works because of a network or Azure failure, play the 2-minute recording captured in M4 and state clearly, "This is the record of the run from the day before."

## Cost estimate

Amounts are **assumed, reference values** for comparing configuration options and operating options as large/medium/small in cost (Japan East prices in design chapter 11, estimated in USD; no recalculation at Indian prices; user decision, 2026-11-02). Actual amounts are checked in Cost Management. All amounts are in USD (2026-11-21): amounts previously shown in yen were converted back at the rate used in the estimates (USD 1 = JPY 150). The market rate on 2026-11-20 was about USD 1 = JPY 159 (ECB reference rate 158.64), which is not used because the estimates were made in USD.

### Demo (monthly, operating option 2)

| Item | Monthly | Per business unit | Assumption |
|---|---|---|---|
| API Management Standard v2 (always on) | $700 | — | 730 hours |
| Fabric F8 (weekdays 9:00–20:00; placed in Central India; D-56 in 04) | $388 | Almost no additional cost per daily processing run (fixed capacity cost) | 231 hours per month. Compared at Japan East prices even though the region changed (no recalculation). While the old capacity (South India) remains during the move, it is paused, so no compute cost is assumed (assumption; OneLake storage cost is separate, but the old environment holds almost no data). Cross-region transfer cost is not recalculated, per D-26 in 04 |
| AI Search Basic (standard setup of Agent Service) | $97 | — | If the standard setup is adopted (D-15 in 04) |
| About 12 private endpoints | $88 | — | Rough estimate at a typical unit price |
| Log Analytics | $43 | — | Receiving side 0.5 GB/day, mock side 0.1 GB/day |
| NAT Gateway + static IP (mock side) | $36 | — | — |
| GPT-5.4 mini (Data Zone Standard) | About $32 | About $0.022 per proposal | 25 runs per day × 12,000 input and 2,000 output tokens, doubled for demos and tests. Unit price is 1.2 times Global (model selection in 04) |
| Event Hubs Standard 1 TU | $22 | — | — |
| App Service B1 | $14 | — | — |
| Other (Functions, Container Apps, Storage, Key Vault, Cosmos DB, Container Registry, Content Safety) | $24 | — | Small-scale use |
| **Total** | **About $1,444** | About $2.6 per reconciliation/proposal run | Divided by 22 business days × 25 runs = 550 runs per month. Almost all fixed cost (75% is APIM and Fabric) |

- Using GPT-5.4 for evaluation (a few dozen runs for comparison) costs about $0.072 per proposal, an impact of a few dollars on the monthly total.
- The amount per business unit is high because the demo has few runs dividing the fixed cost; it falls as the volume grows.
- Easy Auth on the review screen and the app registration (D-46 in 04) add no cost to the table above (assumption: included in the App Service B1 price with no additional cost).
- **Impact of moving to 2,000 meters and 30 days (2026-11-05; (g) of D-66 in 04):** APIM, Event Hubs (1 TU) and Fabric (F8) do not change, so the category and ranking of operating option 2 do not change. What grows is the model: with more runs and input tokens going from 12,000 to 20,000–30,000 (assumption; within the 32 KB cap on tool output and the cap on record counts), it goes from $32 to about $50–100 per month (value from 04), for a total of about $1,460–1,510. Per proposal it is about $0.029–0.038 (calculated at $0.90 input and $5.40 output per million tokens, with 2,000 output tokens). OneLake and Table storage and transactions are a few GB and a few dollars or less per month (assumption). If measurement (T-69 in 06) shows F8 is not enough and F16 is needed, Fabric goes from $388 to $776 and the total to about $1,830 (an increase of just over 20%; value from 04), but the ranking of operating options and the conclusion of pattern D do not change. The amount per reconciliation/proposal run stays an assumption until the value of the record cap (T-22 in 06) is decided (with fixed costs at 75%, it falls as the volume grows).
- **Role-based pages and app roles on the review screen (2026-11-29; D-86 in 04, T-83 to T-96 in 06):** no Azure resources are added, so the monthly cost and the amount per business unit (about $2.6 per reconciliation/proposal run) do not change. App roles and direct assignment to users add no cost (assumption; group assignment requires Entra ID P1 or higher, a production prerequisite; (i) of D-86 in 04). Stages 1 and 2 (T-83 to T-90) are done with the Fabric capacity kept stopped, so capacity cost does not increase. T-95 (integration) and T-96 (re-recording) run the capacity for 16 hours in total (assumption: 2 days × 8 hours), which at about $1.68 per hour for F8 ($388 ÷ 231 hours above; reference value) is about $27. Done within the 231 hours of weekdays 9:00–20:00, the monthly estimate does not increase. The model cost is under $1 for 10–20 proposals (assumption) × about $0.029–0.038.

### Production (annual, reference values; overview slide 25)

| Item | Annual | Per business unit | Assumption |
|---|---|---|---|
| Pattern D (30 million records) | About USD 0.49 million | About USD 0.016 per customer per year | Generous estimate at Central India list prices |
| Pattern D (after optimisation) | About USD 0.21–0.31 million | About USD 0.007–0.010 per customer per year | Fabric reservation, savings plan, Batch API, DDoS IP Protection, log tiering |
| (Comparison) Value of 1 point of loss given by the customer | About USD 36–50 million per year | — | "Expectations given by the customer" in 01 (unverified) |

The production cost is around 1% of the value of 1 point of loss given by the customer. However, the value side is an unverified expectation, and whether the effect materialises is a hypothesis for when it scales ("What the demo shows and the hypotheses for when it scales" in 01).

## Known gaps (not implemented)

| Gap | Reason | Handling in production |
|---|---|---|
| Performance verification at production scale (30 million records) | Out of the demo's scope (spec chapter 11). The normal sample data is now 2,000 meters, exceeding the old load test (1,000 meters), so no separate load test is run; it is replaced by measurements of normal 2,000-meter operation and accelerated mode (T-15, T-17, T-20, T-54, T-65, T-66 in 06; evaluated in T-69) (GAP-30 in 03; approved by the user, 2026-11-05; open issue #2) | Verify with APIM Premium, Event Hubs Premium, Fabric F64 or higher (D-35 in 04) |
| Ingesting historical data through the API entry point | The past 30 days are generated by the same generator in Fabric's `nb_backfill` and do not go through APIM ((c) of D-66 in 04; approved by the user 2026-11-05). All real-time ingestion goes through APIM. In the demo, explain that "the past 30 days are the initial data at introduction" (R-21 in 03) | Design separately as a bulk migration from the MDMS |
| Connection to real HES/MDMS, billing systems and control systems | Spec 1.2, chapter 11 | Connect according to the utility's specifications |
| Standard-compliant CIM (IEC 61968) XSD and code | The demo uses a simplified XSD (spec 7.1) | Match the utility's CIM profile |
| Country-specific regulations (reporting deadlines, etc.) | Position of the market research (common instructions). Only a form that can override the common rules is built | Put in a step to check per country of introduction |
| Private network for the review screen (the public endpoint remains; sign-in is Easy Auth + IP restrictions, no Conditional Access is created) | There is no path from the operator's PC into the VNet (D-46 in 04, revised 2026-11-04). App registrations can be created (T-11), so the earlier "IP restrictions only if it cannot be created" was dropped | Disable public access and make it private with PE (+ Entra Private Access) and Conditional Access (MFA, etc.) |
| Entra ID authentication for app-to-app calls (stays with function keys) | The user's choice (D-47 in 04). Establishing M1 communication comes first. The proposal API cannot itself verify the approver (`operator`) (remaining risk of D-48 in 04) | Replace with Entra ID and managed identities, and verify the user's token in the proposal API too |
| Entra ID authentication from Eventstream → Event Hubs (connect with a Listen-only SAS and enable local authentication on Event Hubs) | Option A of D-55 in 04 (user decision, 2026-11-04). Eventstream Basic, which can use managed PEs, supports only SAS. The network stays private (Event Hubs public access is disabled). The key is stored only in the Fabric connection; `RootManageSharedAccessKey` is deleted right after enabling or both keys are regenerated, the `sas-fabric-listen` key is always rotated after the demo, and it is reverted at teardown (T-52, T-53, T-33, T-56, T-57 in 06). No additional cost | Replace with a configuration that can connect with Entra ID, such as VNet injection of streaming connectors and workspace identity (option B of D-55) |
| WORM lock and retention for the legal period | Demo deviation (7 days, no lock) | Retention for the legal period with a lock |
| Azure Monitor Private Link Scope (private network for logs and traces) | Demo deviation (D-39 in 04). Storage is in the country; ingestion uses Entra ID authentication | Make it private with AMPLS |
| WAF, DDoS protection, Defender paid plans | Design chapter 14 | Add in production |
| Batch API for daily processing | Response time needs checking, and the value for the demo is small | Consider in production as an optimisation |
| Evaluating the naturalness of Hindi text | No evaluator (R-09 in 03) | Check by local evaluators |
| Power BI dashboards and data alerts | Conditions on Fabric metadata (D-36 in 04) | Consider in the utility's tenant |
| Deployment that keeps inference inside India (regional provisioned capacity) | Too expensive for the demo (D-24 in 04) | Choose according to data processing location requirements |
| Real separation of duties (one role per person) | The operator has only one account and cannot create users, so one person is assigned all seven roles and acts them out with a demo-only role switch ((h) of D-86 in 04; a known demo deviation; added to the deviation table of the common instructions). The audit keeps both the real person and the role acted | Manage one role per person by assigning app roles to groups, and do not use the role switch (do not put `AMA17_ROLE_SWITCH` in production parameters) |
| Validation of the user's roles in the proposal API (On-Behalf-Of) | The demo proposal API only checks the role declared by the review screen (`actingRole`) against the table and does not verify its authenticity with a token ((e) ③ of D-86 in 04; same as the remaining risk of D-48) | Pass the user's token to the proposal API with On-Behalf-Of and validate `roles` |
| Changing rules from the settings page | Only shows values and records change proposals; values are not changed ((g) of D-86 in 04; changes go through the repository and an approved deployment). Items whose scope is undecided are not shown | Same (different people propose and approve) |

## Decision records

| ID | Decision | Reason | Rejected options and reasons |
|---|---|---|---|
| D-37 | Deploy the demo environment to Azure as early as possible. Deploy the platform first in M0, run the early checks in the real environment, and then repeat "build → deploy → fix" feature by feature for the app (the user's policy, 2026-11-02) | To find early the problems that only show up when things actually run (private network paths, service constraints, formatting performance, etc.) and secure time to fix them | Build everything locally and deploy at the end: problems are found late and there is no time to fix them before the presentation |
| D-38 | Deadlines are M0 11-13, M1 12-04, M2 12-11, M3 12-18, buffer 12-19 to 12-25, M4 01-06 to 01-08. The demo presenter plays every role | Confirmed by the user (2026-11-02) | — |

## Open issues

| # | Topic | Default option (assumption) | Next step |
|---|---|---|---|
| 1 | Resolved (2026-11-04, T-12 in 06): items to switch to default options based on M0 results | "Conclusions of the M0 early checks" in iteration 7 of 04: D-Q01, D-Q03, D-Q05 and D-Q08 proceed with the verified options; D-Q02 does not use inbound protection (D-51); the Eventstream connection uses a Listen-only SAS (option A of D-55) | 06 has been updated. At the start of M1, check D-Q04 (T-55 in 06) and whether Eventstream flows in South India (T-18, T-54 in 06; if not, move the Fabric capacity to Central India). Neither changes the milestone deadlines (assumption: if T-55 needs a virtual network data gateway, the impact on cost and deadlines will be shown again). **Added 2026-11-04:** T-18 could not connect in South India, so all of Fabric moves to Central India (D-56 in 04). Added T-58–T-62 to 06 and ordered it so verification comes first (capacity → workspace and PE → connection gate ① → data gate ② → deleting the old environment and the rest of ingestion). The M1 deadline (12-04) does not change (assumption: Fabric holds almost no data or items, and rebuilding takes a few days. If a gate is not passed, report to the user and show the impact on deadlines again) |
| 2 | Resolved (2026-11-05, the user approved the default option): whether to run a load test (1,000 meters) | Since normal operation is now 2,000 meters, no separate load test is run; it is replaced by measurements of normal 2,000-meter operation and accelerated mode (request 21 in 04; evaluated in T-69 in 06) (GAP-30 in 03, send-back proposal 11) | If measurements show no headroom, the architect decides in T-69 |
| 3 | Running cost of the platform deployed early | APIM (always on) costs start in M0 (reference value of about USD 700 per month). The Fabric capacity is paused when not in use | Proceed with the user's awareness (no budget ceiling, spec P-12) |
| 4 | Resolved (2026-11-05, the user approved the default option): whether to include S7 "Investigating high-loss areas" (D-65 in 03) in the 2-minute demo | Build it in M2 (T-68 in 06) and do not include it in the main 2 minutes; show it in Q&A or as a supplement together with "the drop in loss rate if action is taken (estimate)" (the main part stays S3, S2, S2'). State clearly that the figures are synthetic settings and estimates (R-24 in 03) | Prepare how to show the supplement in T-44 (fallback material) and T-45 (rehearsal) |
| 5 | Timing of stage 3 and later (T-91 to T-96 in 06) of D-86 in 04 (role-based pages on the review screen) | Do stages 1 and 2 (T-83 to T-90; no change to Azure, Fabric capacity kept stopped) in the first half of 2026-12 (assumption), and do stage 3 and later after stage 2, within the Fabric capacity's operating hours (weekdays 9:00–20:00). If T-92 shows the operator cannot assign app roles, stop (open issue #28 in 06) | The user decides the timing after stage 2 |
