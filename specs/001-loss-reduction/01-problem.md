---
step: 01-problem
status: approved
iteration: 1
rubric: [C1, B1]
sources:
  - docs/Case-theme17/theme17.md
  - docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md (slides 4–6, 12, 25, 27)
  - docs/cowork-docs/Theme17_Demo-Environment_Detailed-Specification.md (chapters 1, 2, 8–11)
  - docs/cowork-docs/Theme17_Demo-Environment_Detailed-Design.md (chapter 11)
  - Additional information from the user (2026-11-02; decision records D-01–D-03)
  - Early check D-Q05 (T-11 in 06, 2026-11-04) and user decisions (D-46, D-47 in 04). The "Tenant" row of the constraints and the open issues were aligned with the facts (applied after a send back from the implementer)
  - 'Implementer check (2026-11-04; "About Fabric" in the Fabric portal, Microsoft Learn "Configure Multi-Geo support for Fabric" and "Move your Power BI tenant to a different region"): the tenant''s home region is Central US (Iowa); "India", written the same day, was wrong. User decision (2026-11-04): no remapping; treat this as a known demo deviation. Corrected the "Tenant" row of the constraints and the open issues (applied after a send back from the implementer)'
  - User decision (2026-11-05; 2,000 meters, 30 days of historical data; D-57–D-59 in 02). Aligned the "Scale" row of the constraints and the preface of "What the demo shows" (2 places; applied on instruction)
  - D-56 in 04 (2026-11-04; all of Fabric moved to Central India, the Azure receiving side stays in South India). Corrected the Fabric region in the "Tenant (home region)" row of the constraints (applied on the user's instruction, 2026-11-05)
---

# 01 Problem definition: loss reduction and smart meter operations for a power distribution utility

## Problem (one sentence)

A power distribution utility that has already installed millions of smart meters keeps losing more than 20% of the power it supplies, because it can only turn meter data into action through quarterly analysis and manual work. What is missing is an operating mechanism that turns daily data into daily action while keeping human approval and consumer protection.

Position of this deliverable: what this repository builds is a demo (the minimum configuration of pattern D) that shows, for the problem above, "what we assume and what we show". Figures such as the loss rate given by the customer are not targets the demo achieves. We write what the demo shows separately from the hypotheses for when it scales (the two tables below).

## Stakeholders

| Role | Concern | Definition of success | Decision rights |
|---|---|---|---|
| Managing Director (MD; executive sponsor) | Whether the investment in the installed meters can be recovered | The loss rate and collection efficiency improve, and recovering the investment within one year looks achievable | Decides on the investment and whether the programme continues |
| CIO | Integration with the existing head-end (HES), MDMS and billing systems; data sovereignty; operational load | Can be added on top without rebuilding existing systems, and data stays in the country | Adoption of the IT platform and cloud |
| CTO | Scaling to 30 million records every 15 minutes; the OT boundary; AI reliability | A path is shown to grow the demo configuration to production scale, and AI does not touch control systems | Approval of the technical approach and architecture |
| Regulatory and compliance officer | Consumer protection (advance notice, vulnerable people), evidence standards for enforcement, explaining to audits | Every adverse decision goes through human approval and leaves a tamper-proof record | Decides the rules for disconnection and enforcement; whether operations may start |
| Enforcement (monitoring) team officer | Quality of theft cases and not wrongly suspecting anyone | Cases arrive with evidence, and only the ones they approve go ahead | Approves or rejects enforcement cases |
| Control room | Grid safety; authority over the grid | Outage scope and crew dispatch proposals arrive quickly, and it keeps grid operation authority | Final decisions on grid operations and crew dispatch |
| Prepaid operations and bill collection operators | Workload of manual stops/restarts and payment reminders | Can approve or reject proposals within the rules in bulk | Approves prepaid notices, advance notices of disconnection, payment reminders and instalment plan offers |
| Customers (including vulnerable people) | Not being disconnected suddenly; explanations in a language they understand | Notice periods and protections are kept, and payment options are offered | None (they are protected; they have a path for complaints and appeals) |
| Demo judges | How assumptions are set, how things are shown, the line of argument | The line problem → options → recommendation → cost → risk holds, and results are visible in a 2-minute demo | Evaluation (under D-02, treated as people viewing from the standpoint of the MD / CIO / CTO / regulatory officer above) |

## Constraints

| Type | Content | Source |
|---|---|---|
| Data sovereignty | Consumption data and customer data stay in the country; only anonymised indicators go out. The demo does not name a country and treats staying in the two Indian regions (Central India, South India) as "in-country retention" | Theme (data residency), spec P-01, P-08, D-01 |
| Data sovereignty (demo deviation) | Generative AI deployments use Data Zone Standard (inference may be processed within the APAC data zone; there is no India-only data zone). Accepted because only sample data is used. All data storage is in the country (changed from Global Standard on 2026-11-02; D-24 in 04). However, Fabric tenant metadata is stored outside the country (Central US) (see "Tenant (known: home region)" below) | Spec P-06 and chapter 9, common instructions "Deviations allowed in the demo environment" |
| OT | Azure does not connect to OT (HES/MDMS, control systems). The utility side comes to fetch proposals (pull). The control room holds grid authority | Theme (orchestration), spec 1.3 |
| Regulation (consumer protection) | Disconnection and enforcement require officer approval where the rules demand it. Advance notice periods and protection of vulnerable people take priority over automated processing. The demo does not handle country-specific regulations and decides with the common rules of global standards | Theme (transformation goals, governance), spec P-13 |
| Regulation (evidence) | Enforcement cases meet evidence standards and every decision is recorded | Theme (governance), overview slide 6 |
| Data | Both meter data and member information are synthetic data (fictitious or pseudonymised values). No real personal information is used | Spec P-02, P-03 |
| Scale | 2,000 mock meters (4 feeders × 10 transformers × 50 meters), 30 days of historical data. Sized so that the theme's impact metrics (loss rate, collection efficiency, conversion rate) can be calculated as ratios. Production is 30 million records | Spec P-04, theme (customer profile), user decision (2026-11-05; D-57, D-58 in 02) |
| Budget | No upper limit; shown by estimate. Operating option 2, which was adopted, is about USD 1,440 per month (an assumed, reference value at Japan East prices; used to compare configuration options and operating options as large/medium/small in cost; no recalculation at Indian prices) | Spec P-12, design 11.1, 11.2 |
| Tenant (known) | Recreating the subscription on 2026-11-03 changed the tenant, and the user is now a member (previously a guest in the corporate tenant). App registrations and service principals can be created (early check D-Q05 on 2026-11-04; the test ones were deleted after the check). This differs from spec P-11 (corporate tenant). User decision in response: the review screen uses Easy Auth (Entra ID) + IP restrictions, and app-to-app calls keep using function keys | Spec P-11 (difference), T-11 in 06, D-46, D-47 in 04 |
| Tenant (known: home region) | The new tenant's home region is Central US (Iowa), which differs from the user's original understanding (India). Fabric capacity, OneLake and compute are in Central India (in the country; moved from South India by D-56 in 04; the Azure receiving side stays in South India), but tenant metadata (permissions, workspace and item names, etc.) is stored in Central US. User decision: the demo does not remap the tenant and treats this as a known demo deviation (D-36 in 04; revision owned by 04). In production or when needed, the tenant's Global Administrator can ask Microsoft Support for a remap to move the home region to India so that metadata is also kept in the country (content is lost in the move, so a backup is needed beforehand) | "About Fabric" in the Fabric portal (implementer check, 2026-11-04), Microsoft Learn "Configure Multi-Geo support for Fabric" and "Move your Power BI tenant to a different region", user decision (2026-11-04) |
| Tenant (unconfirmed) | Whether Conditional Access is applied in the new tenant has not been checked. The earlier version's "Conditional Access is already applied" is not assumed | Open issues in 04 (rechecking assumptions after the tenant change) |
| Timeline | The presentation is on 2027-01-10 (69 days from 2026-11-02). The demo environment expires on 2027-03-31 | D-03, design 2.2 (expires tag) |

## Value at stake and the cost of doing nothing (expectations given by the customer)

The figures in this table are expectations given by the customer in the theme and the overview, and the demo cannot verify them. The breakdown of the current values (such as the ratio of technical to commercial loss) is not given either.

| Metric | Current state given by the customer | Target given by the customer | Monetary value | Source / why unverified |
|---|---|---|---|---|
| Loss rate (technical + commercial) | Over 20% | −5 points in 24 months (to the 15% range) | 5 points recover USD 180–250 million in revenue per year. About USD 36–50 million per year per point (divided by 5) | Theme (expected outcomes, business case), overview slides 4, 5. The breakdown of loss, the base year and the measurement method (per feeder or company-wide) are not given |
| Bill collection efficiency | Unknown (no figure) | +8 points | Unknown (only described as on top of loss reduction) | Theme (expected outcomes). The current collection rate and the value per point are not given |
| Outage restoration time | Unknown (complaints flood the call centre) | Cut by one third | Unknown | Theme (business problem, expected outcomes). The current average restoration time is not given |
| Frequency of theft analysis | Once a quarter | Daily | Unknown | Theme (business problem), overview slide 4 |
| Enforcement conversion rate | Unknown | Tracked as a metric (no target value) | Unknown | Theme (success metrics) |
| Payback | Meters are installed but generate almost no value | Payback within 1 year | Production pattern D is about USD 0.49 million per year (about USD 0.21–0.31 million after optimisation). Can be compared with the value per point above | Theme (business case), overview slide 25. The production cost is a generous estimate at Central India list prices |

Cost of doing nothing (the customer's view): losses continue, and tens of millions of dollars per point keep being lost each year. The installed meters depreciate without being used, theft methods evolve, and the debt burden grows (theme "Cost of doing nothing").

Reference (axis of comparison): Japan's transmission and distribution loss rate is 4.9% (2024); theft is negligible and the need for prepaid is low (overview slide 12). The case country differs from Japan in both loss level and problem structure, so Japanese operations are not applied as is; prepaid operations and consumer protection are placed at the centre.

## What the demo shows and the hypotheses for when it scales

The demo shows only up to "the mechanism works and its effect can be measured". The normal loss rate (20–23%) and collection efficiency (about 80%) of the synthetic data (2,000 meters) are settings at generation time, and the drop in loss rate when action is taken is only an estimate. Whether we got closer to the customer's numeric targets cannot be judged with synthetic data (D-59 in 02, "Showing the theme's impact metrics with sample data").

| Metric | What the demo shows (mechanism, measurement method) | Hypothesis when it scales | Data and method needed to verify the hypothesis |
|---|---|---|---|
| Loss rate | The reconciliation agent (L4) automatically calculates and records the loss rate per transformer and feeder every day. It issues investigation proposals for areas with large losses (spec 5.5 A-01, scenario S3) | Turning quarterly analysis into daily reconciliation may find commercial loss (theft, tampering, missed billing) earlier and lower the loss rate | The customer's actual loss rate (per feeder, monthly), the breakdown into technical and commercial loss, and a baseline period before introduction. Introduce first on some feeders and compare with feeders without it |
| Theft detection and enforcement | Creates enforcement candidates with evidence from tampering events and sudden changes in consumption. An officer approves each one, and only approved ones are passed to the utility side (A-02, L2, S3) | If cases with evidence arrive daily, the number of enforcement actions and the conversion rate may rise | Past enforcement cases and their results (converted, wrong), the current number of days from detection to action. Precision and recall against officers' decisions |
| Bill collection efficiency | Creates payment reminder text per language and instalment plan offers within approved terms (A-05, L3, S5) | Outreach per customer segment in the local language may raise the collection rate | Collection rate and payment history per customer segment, the channel and language of reminders. Compare with and without outreach |
| Outage restoration time | Creates an outage scope estimate and a crew dispatch proposal from outage events on several meters. Measured against a target of within 5 minutes from event to alert (A-04, L3, S4, spec chapter 9) | Detecting from meter signals without waiting for complaints may speed up crew dispatch and shorten restoration time | Records of current outage detection, dispatch and restoration times. The difference from the detection time by meter signals |
| Consumer protection | No disconnection proposal is created for customers with a vulnerable flag, customers without consent, or customers within the notice period. No proposal is registered for inputs containing prompt attacks (S2', S6) | Holding the rules as settings allows switching to each country's regulations and reduces gaps in protection | The regulations of the country of introduction (notice period, time windows when disconnection is allowed, protected people) and the number of complaints and appeals |
| Traceability and audit | For one proposal, the source data, the agent's records, the decision and the receipt can be traced by run ID (spec chapter 10 AC-05) | Recording every decision can withstand evidence standards for enforcement and audits | The evidence items and retention periods that regulators and legal require |
| Operating cost | Measures the cost per business unit (per reconciliation run, per proposal) from token counts and call counts (design chapter 11) | A configuration with 15-minute batches and pay-as-you-go may keep cost growth down even as scale increases | Load testing with production-scale volumes (amounts are treated as reference values for comparing configuration options) |

## Out of scope

- Connecting to real meters, communication networks, HES/MDMS, billing systems or control systems (SCADA / ADMS), and actual disconnection and reconnection operations (spec 1.2, chapter 11)
- Using real customer data (spec P-02, P-03)
- Implementing country-specific regulations, and regulator approval and certification (compliance with IEC 62443, etc.) (spec P-13, chapter 11)
- Performance verification at production scale (30 million records). Only the design approach to scaling is shown (spec chapter 11)
- Showing in the demo that the customer's numeric targets (loss rate −5 points, etc.) are achieved (treated as hypotheses for when it scales, as in the table above)

## Decision records

| ID | Decision | Reason | Decided by / date |
|---|---|---|---|
| D-01 | The country of "in-country" is not named. In the demo, staying in the two Indian regions is treated as "in-country retention" | The theme only says "Asia Pacific", and spec P-13 does not handle country-specific regulations. The demo regions are in India (spec P-01, P-08) | User, 2026-11-02 |
| D-02 | Demo judges are treated as people viewing from the standpoint of the customer's executives (MD / CIO), the CTO, and the regulatory and compliance officer | The definition of success and how things are shown change depending on who the demo asks to decide what | User, 2026-11-02 |
| D-03 | The presentation is on 2027-01-10. The demo environment expires on 2027-03-31 | Used for the milestone deadlines of the plan (step 5) and the scheduled deletion date of the environment (expires tag) | User, 2026-11-02 |

## Open issues

| Topic | What is unknown | How to find out / next step |
|---|---|---|
| Basis of the loss rate | The breakdown of loss (technical / commercial), the base year and the unit of measurement are not given | Put into the gaps of step 3 as items to confirm with the customer |
| Current values of collection efficiency and restoration time | Without current figures, the improvement cannot be converted into money | Same as above. The demo shows only the measurement mechanism |
| Agent names | The theme calls it the "energy accounting agent", while spec A-01 calls it "reconciliation" | Align names in the agent list of step 2 and write both in a mapping table |
| Meaning of autonomy levels | In the theme, L3 means "execute", but in the demo Azure does not execute, and all L2 and L3 outputs go through operator approval as proposals (spec 5.5) | In step 2, state the difference between the theme's autonomy levels and their meaning in the demo |
| Where generative AI processes data | The demo uses Data Zone Standard (inference may be processed within the APAC data zone; there is no India-only data zone), which is outside the data sovereignty constraint | Handled in D-12 in 03 and D-24 in 04. How to choose for production is written in 04 |
| Handling of cost | About USD 1,440 per month is an assumed, reference value at Japan East prices, for comparing configuration options and operating options as large/medium/small in cost | Resolved: no recalculation at Indian prices (user decision, 2026-11-02) |
| Service availability | Not yet confirmed whether the services and features used are all available in the Indian regions (spec 12.2 Q-06) | Put into the gaps of step 3 and confirm in step 4 |
| Assumptions affected by the tenant change | Whether Conditional Access is applied in the new tenant is unconfirmed (constraints table "Tenant (unconfirmed)"). The home region is confirmed as Central US ("About" screen in Fabric, 2026-11-04; GAP-21 in 03), and Fabric metadata is stored outside the country | Conditional Access is checked at implementation time as an open issue in 04 (GAP-22 in 03). Home region resolved: the demo treats it as a known deviation (D-36 in 04, R-17 in 03); in production or when needed, move it to India by a remap through Support |
