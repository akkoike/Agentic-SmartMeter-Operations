# Agentic SmartMeter Demo: Smart Meter Operations Agent Demo Environment Detailed Specification

| Item | Content |
|---|---|
| Document name | Demo Environment Detailed Specification (Pattern D minimal configuration) |
| Version | 0.3 (Draft. Reflects the confirmation results of 2026-10-30. On 2026-10-31, added the scope of L4 autonomous execution and the candidate models for comparison, changed APIM to always-on, and changed the budget to USD 1,200/month. On the same day, changed the Fabric capacity to F8 and the budget to USD 2,667/month, and then removed the budget cap. Also changed the regions from Japan East/Japan West to Central India (receiving side) and South India (mock side), and changed the mock-side resource group to `AMA-17-Dev-Moc-rg`. On 2026-11-02, changed the resource groups from using existing ones to creating them with the Azure CLI (P-09, 12.1). On the same day, changed the reference in P-12 to "operating options 2 and 3" in the detailed design (formerly operating patterns B and C). On the same day, changed the receive path from the mock HES/MDMS to APIM (I-01 to I-04) to CIM XML over HTTPS, with APIM converting it to JSON (Chapters 3 and 4, F-202 to F-205, F-303, F-304, 6.1, 7.1 to 7.3, Chapter 11, 12.2 Q-07). Proposal retrieval and acknowledgment (I-05, I-06) and all processing beyond APIM remain JSON. On the same day, swapped the receiving side to South India and the mock side to Central India (because GPT-5.4 models, Foundry Agent Service, and Content Safety are not available in Central India), and changed the generative AI deployment type to Data Zone Standard (P-01, P-06, 1.2, Chapters 3 to 4, Chapter 9, Chapter 12). On the same day, reflected the results of the specification analysis (03): added on-demand execution of daily processing (F-408); stated explicitly that A-01 performs reconciliation with deterministic calculation and that generative AI only estimates causes and drafts text; stated disconnection explicitly in the output of A-03; disconnection notices and disconnections are approved one by one (F-704); no-disconnection hours are evaluated in the customer's local time and periods are counted in data time (5.5.1, F-605); added `timeZone` to the customer information and structured consent (6.5); the common rules can be overridden per country, but the demo does not enter country-specific values (5.5.1). On the same day, decided that cost estimates are assumed/reference values and will not be recalculated with Indian prices (P-12). On 2026-11-04, because the demo audience is English-speaking, changed the review screen and the mock HES/MDMS screen to English (F-209, F-706), and changed on-screen times to show both UTC and India Standard Time (IST) (6.1, 12.1). Proposal summaries and rationales are kept in both Japanese and English, and English is shown on screen. Customer-facing text is sent in the customer's language, and an English translation is attached on the review screen (F-706). On 2026-11-05, to make the sample data able to measure the theme's expected outcomes (losses over 20%, a 5-point reduction in loss rate, an 8-point improvement in collection efficiency), changed the meters to 2,000 (4 feeders × 10 transformers × 50 meters) and the historical data to 30 days, with the historical portion created by the Fabric notebook `nb_backfill` (F-105, 6.1, 6.4 to 6.6, 7.2, 7.3, Chapter 8, Chapter 10; decision records D-57 to D-59, D-68, D-69 in 02, D-60 to D-65 in 03, and D-66, D-67 in 04). Added the postpaid billing and payment history (`billingHistory`, 6 periods) to the customer information, and split I-04 into parts per feeder. Revised the expected result of S1 and added S7 "Investigation of high-loss areas". The figures are configuration values and estimates for the sample data, not achievement of the effect in the demo. On 2026-11-21, all amounts were changed from JPY to USD at the estimation rate USD 1 = JPY 150 (P-12, Chapter 12)) |
| Created | 2026-10-30 |
| Version addendum (2026-12-05) | On the user's instruction, the training-program name in the title and chapter 1 was replaced with "Agentic SmartMeter Demo", and the former numbered prefix was removed from the file names of this document and the related documents. The content does not change |
| Author | Akira Koike (Sr Cloud Solution Architect, Japan CS Data and AI) |
| Target material | Overview deck (PowerPoint .pptx with a Japanese file name; Markdown version: SmartMeter-Operations-Agent_Overview.md) (IV Pattern D, V Demo environment) |
| Related documents | Demo-Environment_Detailed-Design.md |
| Status | Before review. Confirmation results and remaining open items are in Chapter 12 |

---

## 1. Purpose and scope

### 1.1 Purpose
For the Agentic SmartMeter Demo case, which assumes an Asian power distribution utility (30 million customers, smart meter communication every 15 minutes), build the minimal configuration of the recommended "Pattern D" as a demo environment. The purpose is to demonstrate the following four points on a working system.

1. The functions that meet the theme's requirements (proposals by five AI agents) work
2. Operations and observability, such as logs and traces, are built in
3. Costs are kept to a minimum, on the premise of batch processing at 15-minute intervals
4. The agents act autonomously within clear guardrails, and decisions and execution are performed by the utility's staff

### 1.2 Scope

| Category | Scope |
|---|---|
| Build (receiving side) | The Azure side in the South India (Chennai) region: API entry point, data reception, analytics platform (Fabric), AI agents (Foundry), proposal hand-off API, review screen, audit and observability |
| Provide in simplified form (mock side) | The mock environment in the Central India (Pune) region: mock smart meters, mock HES/MDMS, sample customer information |
| Out of scope | Connections to real meters, communication networks, HES/MDMS, billing systems, or control systems (SCADA/ADMS); actual disconnection and reconnection operations; use of real personal information |

### 1.3 Basic policy (principles of Pattern D)
- Only API Management (APIM) is exposed to the internet. Everything behind it is closed off with private endpoints (PE).
- Azure is limited to being a platform for "analysis and proposals". Azure does not connect to OT (HES/MDMS, control systems). The utility side (mock HES/MDMS) retrieves (pulls) proposals from the API.
- The decision to put a proposal into execution is made by the utility's staff on the review screen.
- Because the 15-minute interval does not require real-time processing, choose serverless, pay-as-you-go, and pausable capacity.

---

## 2. Assumptions and constraints

| No | Assumption / constraint |
|---|---|
| P-01 | The receiving side (the main Azure environment) is placed in **South India (Chennai)** and the mock side in **Central India (Pune)**. The regions are connected over the internet (HTTPS + mutual TLS), simulating the production path "utility site → Azure" |
| P-02 | Smart meter data is **time-series sample data** (synthetic data; no real data is used) |
| P-03 | The **customer information in the mock MDMS is also sample data** (names, addresses, and phone numbers are fictitious or pseudonymized values only) |
| P-04 | The baseline is about three mock meters (following the case's "small start" policy). The design allows the number of meters to be increased for performance testing |
| P-05 | The demo has an "accelerated mode" that fast-forwards time (e.g., 1 minute of real time = 15 minutes of data time). Normal mode uses 15-minute real-time intervals |
| P-06 | The main generative AI model is GPT-5.4 mini (confirmed available in South India on the receiving side, 2026-11-02). As the basis for model selection, GPT-5.4 is used as a comparison candidate, and quality, latency, and cost are compared with the same evaluation set (confirmed available in South India). The demo deployment type is Data Zone Standard (inference is processed within the APAC data zone; there is no India-only data zone; this is acceptable because the data is sample data). In production, choose the deployment type that meets the data processing location requirements (for example, regional provisioned throughput in South India if inference must also stay in India) |
| P-07 | Some Fabric features (managed private endpoints for Eventstream, workspace-level Private Link, etc.) may be in preview or have regional availability constraints. Confirm before building, and apply the alternative (7.3) if they are not available |
| P-08 | The demo is built in Indian regions, the same as production (changed from Japanese regions on 2026-10-31). The design is region-independent |
| P-09 | Create the resource groups `AMA-17-Dev-rg` (receiving side) and `AMA-17-Dev-Moc-rg` (mock side) with the Azure CLI and build everything new (because Bicep deploys per resource group, the resource groups are created before Bicep). Resource names follow the Cloud Adoption Framework naming conventions |
| P-10 | Implementation is done with VS Code + GitHub Copilot |
| P-11 | The demo is built and operated in a subscription in the Microsoft internal tenant. Because there are no Entra ID administrative privileges, app registrations, groups, and Conditional Access are not created, and **Conditional Access is assumed to be already applied** |
| P-12 | No budget cap is set (removed on 2026-10-31). Costs are estimated and presented. With APIM always on and Fabric (F8) running only on weekdays from 9:00 to 20:00, the cost is about USD 1,440/month (operating option 2 in Chapter 11 of the detailed design; an assumed/reference value based on Japan East prices. The purpose is to compare configuration and operating options by large/medium/small cost, and it is not recalculated with Indian prices). Creating APIM only during operating hours (operating option 3 in Chapter 11 of the detailed design) is only presented as a cost optimization option and is not adopted in the demo |
| P-13 | Country-specific regulations are not handled; decisions are made with the **common rules of the global standard** (advance notice, no-disconnection hours and days, handling of protected customers, records of consent) |
| P-14 | All five agents are shown in the demo |

---

## 3. Overall architecture

```mermaid
flowchart LR
  subgraph JW["Central India (Pune) mock side"]
    SIM["Mock smart meters ×3<br/>Container Apps Job"]
    HES["Mock HES/MDMS<br/>Container App + job"]
    CM[("Customer information sample<br/>Storage")]
    SIM -->|DLMS-equivalent (mock)| HES
    CM --- HES
  end
  subgraph JE["South India (Chennai) receiving side"]
    APIM["API Management<br/>(only public entry point; CIM XML→JSON conversion)"]
    subgraph VNET["Private VNet (PE)"]
      EH["Event Hubs"]
      FUNC["Proposal API / agent execution<br/>Functions Flex"]
      ST[("Storage<br/>Proposal queue + WORM")]
      APP["Review screen<br/>App Service"]
    end
    subgraph FAB["Microsoft Fabric (F8)"]
      ES["Eventstream"] --> EVH["Eventhouse (KQL)"]
      ES --> LH["Lakehouse (Delta)"]
      NB["Notebook (Spark)"] <--> LH
      EVH --> ACT["Activator"]
    end
    subgraph FDY["Microsoft Foundry"]
      AG["Agent Service<br/>5 agents"]
      AOAI["Azure OpenAI"]
      CS["Content Safety"]
    end
  end
  HES -->|"① POST /readings etc. (CIM XML over HTTPS + mTLS)"| APIM
  APIM -->|"② HTTPS (MI, JSON)"| EH --> ES
  ACT -->|"⑦ Alert"| FUNC
  FUNC -->|"Agent execution"| AG
  AG --> AOAI
  AG -->|"⑧ Lookup (read-only tools)"| FUNC
  FUNC -->|"⑩ Proposal JSON"| ST
  APP -->|"⑬ Decision"| ST
  HES -->|"⑪ GET /proposals (pull)"| APIM --> FUNC
  STAFF["Utility staff"] -->|"⑫ Entra ID + Conditional Access"| APP
```

The numbers match those in the "Pattern D detailed architecture diagram" of the overview material. The transmission from the mock HES/MDMS to APIM (①) uses CIM (IEC 61968-9, etc.) XML to match real HES/MDMS, and APIM converts it to JSON. Everything beyond APIM (② onward) is processed as JSON. Proposal retrieval (⑪) and the acknowledgment response remain JSON (Chapter 7).

---

## 4. Component list (by function)

| ID | Component | Location | Role |
|---|---|---|---|
| C-01 | Mock smart meters | Central India | Synthesize 15-minute values and various events (outages, tamper indications, low credit, etc.) |
| C-02 | Mock HES/MDMS | Central India | Aggregate meter values, hold customer information, send to Azure (CIM XML), retrieve proposals and return acknowledgments (JSON) |
| C-03 | API entry point (APIM) | South India | The only public entry point. Mutual TLS, rate limiting, schema validation (XSD for the receive path), conversion from CIM XML to JSON, relay to the private side |
| C-04 | Receive buffer (Event Hubs) | South India, private | Temporarily hold received data and hand it off to Fabric |
| C-05 | Analytics platform (Fabric) | South India | Ingestion, time-series storage, daily energy balance reconciliation, anomaly detection, alerts |
| C-06 | AI agents (Foundry) | South India, private | Create proposals with the five agents; check output safety |
| C-07 | Agent execution and proposal API (Functions) | South India, private | Start agents, provide read-only tools, validate and register proposals, provide the proposal retrieval API |
| C-08 | Proposal store and audit trail (Storage) | South India, private | Proposal queue; tamper-proof storage (WORM) of proposals, decisions, and results |
| C-09 | Review screen (App Service) | South India, private | Display proposals and evidence; approval and rejection by staff |
| C-10 | Cross-cutting functions | South India | Entra ID, managed identities, Key Vault, Defender for Cloud, Azure Policy, Application Insights, Log Analytics |

---

## 5. Functional specification

### 5.1 Mock smart meters (C-01)

| ID | Function | Specification |
|---|---|---|
| F-101 | Generate 15-minute values | For each meter, generate active energy (kWh), voltage, current, and power factor for each 15-minute interval. Include a daily pattern (morning and evening peaks), day-of-week differences, and random fluctuation |
| F-102 | Generate events | Generate outage/restoration, cover open, magnetic tamper, reverse flow, low credit, and relay open according to the scenario |
| F-103 | Scenario injection | Inject the demo scenarios in Chapter 8 (S1 to S7), specified from a configuration file or from the mock HES/MDMS screen |
| F-104 | Accelerated mode | Advance 15 minutes of data time per 1 minute of real time. Normal mode uses 15 minutes of real time |
| F-105 | Bulk generation of historical data | The Fabric notebook `nb_backfill` creates 15-minute values, events, and grid metering values for the past 30 days (default) in Bronze and Eventhouse, using the same generator as the mock side (same version, seed, and configuration). Customer information is not included (it is sent via I-04). All real-time reception goes through APIM (changed from 90 days on 2026-11-05) |
| F-106 | Reproducibility | Specify a random seed so that the same scenario can be replayed any number of times with the same result |

### 5.2 Mock HES/MDMS (C-02)

| ID | Function | Specification |
|---|---|---|
| F-201 | Aggregate meter readings | Receive and store the 15-minute values and events from the mock meters |
| F-202 | Send meter readings | Every 15 minutes (every 1 minute in accelerated mode), batch the unsent readings and send them to `POST /v1/readings` as CIM MeterReadings (XML, 7.2) |
| F-203 | Send events | Send events immediately after they occur to `POST /v1/events` as CIM EndDeviceEvents (XML, 7.3) (maximum delay 1 minute) |
| F-204 | Send distribution grid metering values | Send the supplied energy per transformer and feeder, treated as metering points, to `POST /v1/feeder-readings` every 15 minutes as CIM MeterReadings (XML, 7.3) (for energy balance reconciliation) |
| F-205 | Send customer information | Once a day, send a full snapshot of the customer information to `POST /v1/customers` in a custom profile that simplifies the CustomerAgreement equivalent (XML, 7.3). Personally identifiable items are not sent (6.5) |
| F-206 | Retrieve proposals | Every 5 minutes, retrieve approved proposals with `GET /v1/proposals?status=published` |
| F-207 | Acknowledgment and result response | Return an acknowledgment for each retrieved proposal with `POST /v1/proposals/{id}/ack`. Depending on the scenario, also return the result "executed" or "could not execute" (no actual control is performed) |
| F-208 | Retry | On send failure, retry with exponential backoff (up to 5 times). The receiving side deduplicates the same `batchId` |
| F-209 | Status display | Has a simple screen to check the send history, received proposals, and acknowledgment status. The screen is in English, and times are shown in both UTC and IST (6.1) |

### 5.3 API entry point (C-03)

| ID | Function | Specification |
|---|---|---|
| F-301 | Authentication | Require both mutual TLS with a client certificate and a subscription key. Also apply an allow list of source IPs |
| F-302 | Rate limiting | 60 calls/minute per subscription (demo value). Return 429 when exceeded |
| F-303 | Input validation | Validate the receive path (I-01 to I-04) with the CIM XML schema (XSD, a simplified version for the demo; 7.2 to 7.3) and the acknowledgment response (I-06) with the JSON schema (7.5), and return 400 for invalid requests. Also reject requests whose Content-Type does not match. The body limit is 1 MB |
| F-304 | Conversion and relay | For the receive path (readings / events / feeder-readings / customers), after validation, convert the CIM XML to the JSON format in Chapter 6 and then relay to Event Hubs; for the proposal path (proposals), relay the JSON as is to the proposal API; both via the private network |
| F-305 | Logging | Record the result of every request (status, latency, request ID) in Log Analytics. The body is not recorded |

### 5.4 Analytics platform (C-05)

| ID | Function | Specification |
|---|---|---|
| F-401 | Ingestion | Eventstream receives from Event Hubs and routes by type to Eventhouse and Lakehouse (Bronze) |
| F-402 | Time-series storage | Store meter readings and events in Eventhouse (KQL database) so that recent time series can be queried immediately |
| F-403 | Medallion processing | Once a day, a Notebook (Spark) creates Bronze → Silver (deduplication, gap filling, unit normalization) → Gold (daily aggregation, energy balance reconciliation, features) |
| F-404 | Energy balance reconciliation | Calculate "supplied energy − meter total" daily per transformer and feeder, and record the loss rate and threshold exceedances in Gold |
| F-405 | Anomaly detection | Use KQL to detect concentrations of outages, tamper events, and sudden changes in consumption (deviation from the baseline) |
| F-406 | Alerts | Activator raises alerts based on the results of F-405 and starts agent execution (C-07) |
| F-407 | Lineage and catalog | Use the OneLake catalog and lineage view to trace the origin and processing path of data (Purview is not used) |
| F-408 | On-demand execution of daily processing (for the demo) | Daily processing (F-403, F-404) and the subsequent A-01 can be started on the spot from an operations script or an administrator operation on the review screen. This is to show the reconciliation result within a 2-minute demo. It is performed by an Azure-side operation and is not started from the mock HES/MDMS |

### 5.5 AI agents (C-06)

In the demo, only the daily automatic reconciliation of L4 A-01 energy balance reconciliation (running the reconciliation and recording the results) is executed autonomously without human approval. The reconciliation itself is done with deterministic calculation (F-404, Spark), and generative AI only estimates the causes of losses and drafts the text of investigation proposals (generative AI is not made to calculate figures). The output of all other agents is a "proposal", and the autonomy level (L2, L3) is shown on the review screen as a classification of "how far staff approval can be simplified". When an investigation proposal based on the A-01 reconciliation result is published to the utility side, it follows the state transitions in 5.6. At no autonomy level does Azure act directly on equipment or customers.

| ID | Agent | Autonomy level | Trigger | Input | Output (proposal) |
|---|---|---|---|---|---|
| A-01 | Energy balance reconciliation | L4 | Daily (after Gold is created). In the demo, on-demand execution is also possible (F-408) | Loss rate of transformers and feeders (calculation result of F-404), meter total, degradation from the area's baseline (average of the previous 28 days) | Investigation proposals for areas where losses have worsened; estimation of loss causes. Exceedances of the absolute loss-rate threshold are only recorded, and investigation proposals are created only when the degradation is at or above the configured value (2026-11-05) |
| A-02 | Theft pattern | L2 | Daily + tamper alert. In S7, started by staff specifying an area | Tamper events, sudden changes in consumption, consumption ratio relative to other meters on the same transformer (peerRatio), area losses | Enforcement candidates and rationale (list of evidence). The enforcement officer's decision is required. A tamper event or a sudden change in consumption is a mandatory condition for a candidate (when started by a human in S7, peerRatio alone can make a candidate) |
| A-03 | Prepaid operations | L3 | Low credit alert + daily | Balance, payment type, vulnerable customer flag, consent, notification history, time zone, common rules | Proposals for low credit notices, disconnection notices, disconnection (7 days after the disconnection notice), and reconnection. Disconnection notices and disconnections are not proposed for protected customers, customers without consent, customers within the notice period, or during no-disconnection hours. Disconnection notices and disconnections are approved one by one (5.7 F-704) |
| A-04 | Outage and dispatch | L3 | Outage alert | Location and number of outage events, grid information | Estimation of the outage extent and dispatch proposal (the control room decides) |
| A-05 | Collections | L3 | Daily | Arrears, billing and payment history (`billingHistory` in 6.5), dunning interval, language | Dunning text per category and installment payment proposals (only within approved conditions) |

Common guardrails (G-01 to G-08)

| ID | Guardrail |
|---|---|
| G-01 | Only "read-only" tools are given to the agents. Proposals are registered by the execution platform (C-07) after validation |
| G-02 | Output follows the defined JSON schema (7.6). Output that does not conform is discarded, and it is re-run at most once |
| G-03 | Proposals without evidence (IDs and periods of the referenced data) are not registered |
| G-04 | No disconnection proposals are created for customers with the vulnerable customer flag, customers without consent, or customers within the notice period (excluded in advance by the common rules of the global standard, and checked again in the output) |
| G-05 | Output that does not pass Content Safety (detection of harmful expressions and prompt attacks) is not registered |
| G-06 | Set upper limits on the number of proposals, the number of tokens, and the number of tool calls per run |
| G-07 | For every run, keep the input, tool calls, output, and evaluation results as a trace |
| G-08 | Agents have no means of connecting to OT (HES/MDMS, control systems) |

### 5.5.1 Common rules of the global standard (demo defaults)

Country-specific regulations are not handled; the following common rules are held in a configuration file (the values can be changed). What the market research found is that laws and regulations differ from country to country, and the rules to set as a global standard are simple. The demo uses only these common rules of the global standard. The configuration file is structured so that values can be overridden per country code, but the demo does not enter country-specific values.

- Handling of time: no-disconnection hours and days (R-02) are evaluated in the customer's local time (`timeZone` in the customer information; India Standard Time in the demo). Periods (the 7 days in R-01, the expiry in F-605) are counted in data time (in accelerated mode, periods also advance faster; in normal mode, they match real time)

| ID | Rule | Default value |
|---|---|---|
| R-01 | Give advance notice before disconnection | Do not propose disconnection for 7 days (data time) after the disconnection notice |
| R-02 | Hours and days when disconnection is not proposed | Night (18:00 to 8:00 the next day), the day before weekends and public holidays (customer's local time) |
| R-03 | Protected customers (vulnerable customers, users of medical equipment, etc.) | Do not propose disconnection. Only notifications and payment support |
| R-04 | Consent | Do not create prepaid-related proposals for customers who do not have a recorded prepaid choice and notification channel consent that is within its validity period and not withdrawn |
| R-05 | Low credit notice | Propose a notice when the estimated remaining days are 3 or fewer |
| R-06 | Handling of theft | Regardless of confidence, the enforcement decision is made by the enforcement officer (L2) |
| R-07 | Explainability | Attach evidence data and the reason for the decision to every proposal |

### 5.6 Proposal hand-off (C-07, C-08)

Proposal states transition as follows.

```mermaid
stateDiagram-v2
  [*] --> draft: Created by agent
  draft --> rejected_by_guardrail: Schema nonconformance / safety NG
  draft --> pending_review: Validation OK
  pending_review --> approved: Approved by staff
  pending_review --> rejected: Rejected by staff
  pending_review --> expired: Expired
  approved --> published: Published (retrievable)
  published --> received: Received by HES/MDMS
  received --> executed: Executed by utility
  received --> failed: Could not be executed by utility
  executed --> [*]
  failed --> [*]
  rejected --> [*]
  expired --> [*]
  rejected_by_guardrail --> [*]
```

| ID | Function | Specification |
|---|---|---|
| F-601 | Register proposals | Register validated proposals in the queue and the ledger, and at the same time save them in the WORM area |
| F-602 | Publish proposals | Set only proposals approved by staff to `published`, and return them from the retrieval API |
| F-603 | Retrieve proposals | `GET /v1/proposals` returns up to 50 `published` proposals, oldest first. The same proposal can be retrieved again until an acknowledgment is returned |
| F-604 | Acknowledgment and result | Accept `received` / `executed` / `failed` with `POST /v1/proposals/{id}/ack`. Updates that violate the state transitions return 409 |
| F-605 | Expiry | Proposals have an expiry (default 24 hours, 2 hours for outages; counted in data time, 5.5.1). Expired proposals become `expired` |

### 5.7 Review screen (C-09)

| ID | Function | Specification |
|---|---|---|
| F-701 | Sign-in | By design, users sign in with Entra ID, and Conditional Access is assumed to be applied. In the demo, the implementation is chosen according to the constraints of the internal tenant (detailed design 5.4). Roles (viewer / approver / administrator) are managed in the app settings |
| F-702 | Proposal list | Can be filtered by agent, autonomy level, target, state, expiry, and confidence |
| F-703 | Proposal details | Display the reason for the proposal, evidence data (time-series graph, event list), the guardrails applied, and the result of the safety check |
| F-704 | Approve / reject | Approvers approve or reject and enter a reason. L3/L4 proposals are shown as "within rules" and can be approved in bulk. However, disconnection notices and disconnections (A-03), which harm customers, are approved one by one even at L3. L2 proposals are approved one by one. The approval method is held as a configuration value and enforced on both the review screen and the proposal API |
| F-705 | History | Display the state transitions of each proposal and who decided when |
| F-706 | Display language and time | The screen is in English (because the demo audience is English-speaking). Proposal summaries and rationales are displayed in English. Customer-facing text (dunning, notices) is displayed in the original customer language with an English translation attached. Times are shown in both UTC and IST (6.1) |

### 5.8 Audit and observability (C-10)

| ID | Function | Specification |
|---|---|---|
| F-801 | Agent traces | Send traces per run ID (model calls, tool calls, token counts, duration) to Application Insights with OpenTelemetry |
| F-802 | Decision audit trail | Append proposals, approvals/rejections, and acknowledgments/results to the WORM area (demo retention 7 days, no lock) |
| F-803 | Platform logs | Collect diagnostic logs of APIM, Event Hubs, Functions, App Service, Storage, and Key Vault in Log Analytics (with a daily cap) |
| F-804 | Data lineage | Check the execution status of ingestion and processing in the Fabric monitoring hub and lineage view |
| F-805 | Security posture | Check recommendations with the foundational CSPM of Defender for Cloud (free). In production, enable paid workload protection and integrate alerts with the utility's existing SOC |

---

## 6. Data specification (sample data)

### 6.1 Data list

| ID | Data | Source | Granularity / frequency | Demo volume (approx.) |
|---|---|---|---|---|
| D-01 | 15-minute meter readings (time series) | Mock meters | 15 minutes / meter | 2,000 meters × 96 records/day. The past 30 days are created with `nb_backfill` (F-105) |
| D-02 | Meter events | Mock meters | On occurrence | 0 under normal conditions. Injected by scenario (several to several dozen per day) |
| D-03 | Distribution grid metering values | Mock HES/MDMS | 15 minutes / transformer and feeder | 40 transformers and 4 feeders × 96 records/day |
| D-04 | Customer information | Mock MDMS | Full set once a day | 2,000 records (sent in parts per feeder; 7.3) |
| D-05 | Proposals | Agents | Per run | Several per day |
| D-06 | Acknowledgments and results | Mock HES/MDMS | Per proposal | Same number as proposals |

All times are held in ISO 8601 UTC (e.g., `2026-11-02T00:15:00Z`), and screens show both UTC and India Standard Time (IST, UTC+5:30) (changed from Japan time on 2026-11-04. The execution time of daily processing and the operating hours are in Japan time, as in 12.1).

The items in 6.2 to 6.5 are in the JSON format used inside Azure (after conversion by APIM). From the mock HES/MDMS to APIM, the same items are sent as CIM XML (item mapping in 7.2 to 7.3).

### 6.2 15-minute meter readings (D-01)

| Item | Type | Required | Description |
|---|---|---|---|
| meterId | string | ○ | Meter ID (e.g., `MTR-0001`) |
| intervalStart | datetime | ○ | Interval start time (UTC) |
| intervalMinutes | int | ○ | Fixed at 15 |
| importKWh | decimal(10,4) | ○ | Imported energy |
| exportKWh | decimal(10,4) | | Reverse-flow (exported) energy |
| voltageV | decimal(6,2) | | Average voltage over the interval |
| currentA | decimal(6,2) | | Average current over the interval |
| powerFactor | decimal(4,3) | | Power factor |
| quality | string | ○ | `VALID` / `ESTIMATED` / `MISSING` |
| balance | decimal(12,2) | | Prepaid balance (prepaid contracts only) |

### 6.3 Meter events (D-02)

| Item | Type | Required | Description |
|---|---|---|---|
| eventId | string | ○ | Event ID (UUID) |
| meterId | string | ○ | Meter ID |
| occurredAt | datetime | ○ | Occurrence time (UTC) |
| eventType | string | ○ | `POWER_OUTAGE` / `POWER_RESTORE` / `COVER_OPEN` / `MAGNETIC_TAMPER` / `REVERSE_FLOW` / `LOW_CREDIT` / `RELAY_OPEN` / `RELAY_CLOSE` |
| severity | string | ○ | `INFO` / `WARN` / `CRITICAL` |
| attributes | object | | Type-specific additional information (e.g., balance, duration) |

### 6.4 Distribution grid metering values (D-03)

| Item | Type | Required | Description |
|---|---|---|---|
| assetId | string | ○ | Transformer / feeder ID (`TR-01` to `TR-40`, `FD-01` to `FD-04`. TR-01 to TR-10 are under FD-01, and so on in groups of 10) |
| assetType | string | ○ | `TRANSFORMER` / `FEEDER` |
| intervalStart | datetime | ○ | Interval start time (UTC) |
| suppliedKWh | decimal(12,4) | ○ | Supplied energy |

### 6.5 Customer information (D-04)

Only pseudonymized items are sent to Azure. Names, addresses, and phone numbers are kept only in the mock MDMS (fictitious values) and are not sent to Azure.

| Item | Type | Sent | Description |
|---|---|---|---|
| customerId | string | ○ | Pseudonymized customer ID (e.g., `CUS-7F3A…`) |
| meterId | string | ○ | Linked meter ID |
| transformerId / feederId | string | ○ | Connected transformer / feeder |
| paymentType | string | ○ | `PREPAID` / `POSTPAID` |
| tariffCode | string | ○ | Tariff category |
| vulnerableFlag | boolean | ○ | Customers for whom disconnection should be avoided, such as vulnerable customers and users of medical equipment |
| consent | object[] | ○ | List of consents. Each entry has a type (`PREPAID_CHOICE` / `NOTIFICATION_CHANNEL`), legal basis (`CONSENT`, etc.), purpose of use, date obtained, expiry date, and withdrawal date (empty if not withdrawn) |
| preferredLanguage | string | ○ | Language for notifications (`en`, `hi`, `ja`) |
| timeZone | string | ○ | The customer's local time zone (IANA format; `Asia/Kolkata` in the demo). Used to evaluate no-disconnection hours (R-02) |
| arrearsAmount | decimal(12,2) | ○ | Arrears. For postpaid, the sum of (billed amount − paid amount) for the periods in `billingHistory` whose payment due date has passed. 0 for prepaid |
| lastNoticeAt | datetime | | Date and time of the most recent notice (used to evaluate the notice period) |
| billingHistory | object[] | ○ | Postpaid billing and payment history. Up to 6 periods, newest first, are sent every time (the receiving side updates by the pair of customer and billing period). An empty array for prepaid. Each entry has `billingPeriod` (string, `YYYY-MM`), `billedKWh` (decimal(12,2)), `billedAmount` (decimal(12,2)), `dueDate` (date; the 15th of the month following the billing period), `paidAmount` (decimal(12,2)), and `daysPastDue` (int; the number of days unpaid amounts remain past the due date, 0 if none) (2026-11-05, D-68 in 02) |
| remarks | string | | Remarks (assumed to be CRM free text, up to 500 characters). Normally empty. The injection target for mixing in attack text in S6. Passed to agents as untrusted input. In production, personal information is masked before sending (added 2026-11-05) |
| name / address / phone | string | × (not sent) | Fictitious values in the mock MDMS. For screen display |

### 6.6 Sample data generation rules

The figures are configuration values (assumptions) to make it possible to measure the theme's expected outcomes, and they are not the customer's actual values. We do not say that the demo achieves those effects (revised 2026-11-05; D-57 to D-59 and D-68 in 02).

| Item | Rule |
|---|---|
| Configuration | 4 feeders × 10 transformers × 50 meters = 2,000 meters. MTR-0001 to 0003 are the main characters of the scenarios, placed on TR-01 (no commercial losses) (MTR-0001 is postpaid and English, MTR-0002 is prepaid and Hindi, MTR-0003 is prepaid, vulnerable, and Japanese) |
| Base consumption | Residential. 6 to 10 kWh per household per day. Daily pattern (peaks at 6–9 and 18–22 local time) × day-of-week factor (1.1 on weekends) × seasonal factor (±10%) + normally distributed fluctuation (standard deviation 8%) |
| Losses | Transformer supply = meter total × (1 + technical losses of 6 to 8%). The technical loss rate with supply as the denominator is about 5.7 to 7.4%. Commercial losses are concentrated on half of the transformers (excluding TR-01), making the loss rate of those transformers 32 to 36% and the overall rate 20 to 23%. The breakdown is tampered meters (24% of the meters on those transformers, which register only 25 to 45% of true consumption) and unmetered connections |
| Feeders | Feeder supply = total supply of the transformers under it × (1 + 0.5 to 1.0%) |
| Ground-truth labels | The tampered meters, their hidden energy, and the unmetered energy are kept only on the mock side (not sent to Azure). This makes it possible to estimate by how many points the loss rate would fall if the tampered meters were acted upon |
| Prepaid | About 60%. Unit price 7 INR/kWh, initial balance 800 to 1,500, and an automatic top-up of 1,000 when the balance falls below 300 (under normal conditions, the balance does not fall below the low credit threshold of 100) |
| Postpaid | About 40%. Billing and payments for the past 6 periods (monthly) are generated, and the collection efficiency of each period (paid amount ÷ billed amount) is about 80%. Under normal conditions, uncollected amounts are treated as already dunned, and customers who need new dunning are injected in S5 |
| Missing data | `MISSING` with a probability of 0.5%, with `ESTIMATED` included on recovery |
| Anomalies | No events under normal conditions. Events and consumption changes are injected at the times specified in the scenarios (Chapter 8) |
| Reproducibility | Fix the random seed so that the same input produces the same output. The mock side and `nb_backfill` use the same version of the generator, and the version, record counts, and hashes are kept in a manifest |

---

## 7. Interface specification

### 7.1 API list (published by APIM)

| No | Method and path | Caller | Request format | Relay destination (format) | Success response |
|---|---|---|---|---|---|
| I-01 | `POST /v1/readings` | Mock HES/MDMS | CIM XML (MeterReadings) | Event Hubs (JSON) | 202 Accepted |
| I-02 | `POST /v1/events` | Mock HES/MDMS | CIM XML (EndDeviceEvents) | Event Hubs (JSON) | 202 Accepted |
| I-03 | `POST /v1/feeder-readings` | Mock HES/MDMS | CIM XML (MeterReadings) | Event Hubs (JSON) | 202 Accepted |
| I-04 | `POST /v1/customers` | Mock HES/MDMS | XML (simplified profile equivalent to CustomerAgreement) | Event Hubs (JSON) | 202 Accepted |
| I-05 | `GET /v1/proposals` | Mock HES/MDMS | — | Proposal API (response is JSON) | 200 OK |
| I-06 | `POST /v1/proposals/{id}/ack` | Mock HES/MDMS | JSON | Proposal API (JSON) | 200 OK |

Common headers

| Header | Required | Description |
|---|---|---|
| `Ocp-Apim-Subscription-Key` | ○ | Subscription key |
| `X-Request-Id` | ○ | Request ID (UUID). Used to correlate traces |
| `Content-Type` | ○ (POST) | `application/xml` for I-01 to I-04, `application/json` for I-06 |

Common errors: 400 (schema nonconformance, Content-Type mismatch), 401/403 (authentication failure), 409 (state transition violation), 413 (body too large), 429 (rate exceeded), 5xx (receiving-side failure; the sender retries)

Handling of CIM XML (I-01 to I-04)
- The message envelope follows the IEC 61968-100 form (`Header` and `Payload` of `RequestMessage`), and `Payload` contains IEC 61968-9 MeterReadings, EndDeviceEvents, etc.
- A version of the XSD simplified for the demo is placed in the repository and registered as an APIM schema for validation. Full conformance to the standard XSD (ReadingType code system, handling of extensions, etc.) is confirmed in production (Chapter 11)
- APIM reads the XML with policy expressions (C#, `XDocument`), shapes it into the JSON format in Chapter 6, and then sends it to Event Hubs. Because CIM MeterReadings holds values per measurement item (ReadingType), they are regrouped into one record per meter and interval
- The envelope items are mapped to common JSON items as follows

| CIM XML (Header) | JSON |
|---|---|
| `MessageID` | `batchId` (`snapshotId` for I-04) |
| `Source` | `hesId` |
| `Timestamp` | `sentAt` (`snapshotAt` for I-04) |
| `Revision` | `schemaVersion` |
| `Noun` | `dataType` for routing (readings / events / feeder-readings / customers) |

### 7.2 I-01 Send meter readings

Request (CIM XML; simplified version for the demo; example with 1 interval and 1 meter)

```xml
<RequestMessage xmlns="http://iec.ch/TC57/2011/schema/message">
  <Header>
    <Verb>created</Verb>
    <Noun>MeterReadings</Noun>
    <Revision>1.0</Revision>
    <Timestamp>2026-11-02T00:16:05Z</Timestamp>
    <Source>MOCK-HES-JW</Source>
    <MessageID>HES-JW-20261102-0015-0001</MessageID>
  </Header>
  <Payload>
    <MeterReadings xmlns="http://iec.ch/TC57/2011/MeterReadings#">
      <MeterReading>
        <Meter><mRID>MTR-0001</mRID></Meter>
        <Readings>
          <timePeriod><start>2026-11-02T00:00:00Z</start><end>2026-11-02T00:15:00Z</end></timePeriod>
          <value>0.1825</value>
          <ReadingQualities><ReadingQualityType ref="VALID"/></ReadingQualities>
          <ReadingType ref="importKWh"/>
        </Readings>
        <Readings>
          <timePeriod><start>2026-11-02T00:00:00Z</start><end>2026-11-02T00:15:00Z</end></timePeriod>
          <value>229.8</value>
          <ReadingType ref="voltageV"/>
        </Readings>
        <!-- exportKWh, currentA, powerFactor, and balance follow in the same form -->
      </MeterReading>
    </MeterReadings>
  </Payload>
</RequestMessage>
```

- For the `ref` of `ReadingType`, the demo uses the item names in 6.2 (`importKWh`, `exportKWh`, `voltageV`, `currentA`, `powerFactor`, `balance`). In production, they are replaced with IEC 61968-9 ReadingType codes
- Quality (`ReadingQualities`) is attached to the energy value and uses `VALID` / `ESTIMATED` / `MISSING` (a demo simplification)
- APIM groups values per pair of `Meter/mRID` and `timePeriod/start`, and derives `intervalMinutes` from the difference between `start` and `end`

After conversion (JSON sent to Event Hubs)

```json
{
  "batchId": "HES-JW-20261102-0015-0001",
  "hesId": "MOCK-HES-JW",
  "sentAt": "2026-11-02T00:16:05Z",
  "schemaVersion": "1.0",
  "readings": [
    {
      "meterId": "MTR-0001",
      "intervalStart": "2026-11-02T00:00:00Z",
      "intervalMinutes": 15,
      "importKWh": 0.1825,
      "exportKWh": 0.0,
      "voltageV": 229.8,
      "currentA": 3.21,
      "powerFactor": 0.962,
      "quality": "VALID",
      "balance": 412.50
    }
  ]
}
```

- One batch is one interval of one feeder (up to 500 records), and if the assembled XML exceeds 900 KB, it is split in half. `batchId` is determined from the feeder, interval, and part number, and deduplication is done by `batchId` (2026-11-05, D-66 in 04).

### 7.3 I-02 Events / I-03 Grid metering values / I-04 Customer information

| API | Request (XML `Payload`) | Main mapping (XML → JSON) | JSON after conversion |
|---|---|---|---|
| I-02 | IEC 61968-9 `EndDeviceEvents`. Each `EndDeviceEvent` has `mRID`, `createdDateTime`, `EndDeviceEventType ref`, `severity`, `Assets/mRID`, and `EndDeviceEventDetails` (name-value pairs) | `mRID`→`eventId`, `Assets/mRID`→`meterId`, `createdDateTime`→`occurredAt`, `EndDeviceEventType ref`→`eventType` (the demo uses the values in 6.3 as is; production uses CIM event codes), `EndDeviceEventDetails`→`attributes` | `{"batchId","hesId","sentAt","schemaVersion","events":[D-02]}` |
| I-03 | IEC 61968-9 `MeterReadings`. Transformers and feeders are treated as metering points, with the transformer/feeder ID in `UsagePoint/mRID` and `TRANSFORMER` / `FEEDER` in `UsagePoint/type` | `UsagePoint/mRID`→`assetId`, `UsagePoint/type`→`assetType`, `timePeriod/start`→`intervalStart`, value of `ReadingType ref="suppliedKWh"`→`suppliedKWh` | `{"batchId","hesId","sentAt","schemaVersion","feederReadings":[D-03]}` |
| I-04 | A custom profile that simplifies the CustomerAgreement equivalent. Each `CustomerAgreement` holds the sent items in 6.5 as child elements (consent in the `Consent` element, protected status in the `vulnerable` element, billing and payment in the `BillingHistory` element). The header holds the part number and part count | Element names are mapped to the item names in 6.5 | `{"snapshotId","partNumber","partCount","hesId","snapshotAt","schemaVersion","customers":[sent items of D-04]}` |

- I-04 is sent in parts per feeder (split in half if it exceeds 900 KB). Parts of the same `snapshotId` have `partNumber` (starting at 1) and `partCount`, and the receiving side treats only a snapshot whose parts have all arrived as the latest (2026-11-05, D-69 in 02). The XSD is aligned accordingly

### 7.4 I-05 Retrieve proposals

Request: `GET /v1/proposals?status=published&limit=50&after={cursor}`

```json
{
  "items": [
    {
      "proposalId": "PRP-20261102-000123",
      "agent": "PREPAID_LIFECYCLE",
      "autonomyLevel": "L3",
      "proposalType": "LOW_CREDIT_NOTICE",
      "target": { "customerId": "CUS-7F3A", "meterId": "MTR-0002" },
      "recommendedAction": "Send a low credit notice (do not propose disconnection)",
      "approvedBy": "approver01@contoso.example",
      "approvedAt": "2026-11-02T01:05:00Z",
      "expiresAt": "2026-11-03T01:00:00Z",
      "etag": "\"0x8DD...\""
    }
  ],
  "nextCursor": null
}
```

### 7.5 I-06 Acknowledgment and result response

```json
{
  "status": "received",
  "reportedAt": "2026-11-02T01:10:12Z",
  "reportedBy": "MOCK-HES-JW",
  "note": "Received"
}
```

`status` is `received` / `executed` / `failed`. Specify the `etag` obtained at retrieval in `If-Match`.

### 7.6 Proposal (internal format, WORM storage format)

| Item | Description |
|---|---|
| proposalId, agent, autonomyLevel, proposalType | Identification and type of the proposal |
| target | Customer ID, meter ID, transformer ID, etc. |
| summary / rationale | Content of and reason for the proposal (Japanese and English) |
| evidence[] | References to evidence data (data type, ID, period, value) |
| guardrailsApplied[] | Guardrails applied (G-01 to G-08) and their evaluation |
| safety | Content Safety evaluation result |
| confidence | Confidence (0 to 1) |
| model | Model name, deployment name, prompt version |
| traceId | Application Insights operation ID |
| status, history[] | State and transition history (who, when, why) |
| createdAt, expiresAt | Creation date and time, expiry |

---

## 8. Demo scenarios

| ID | Scenario | Injection | Expected result |
|---|---|---|---|
| S1 | Normal operation | Only 0.5% missing data (areas where commercial losses are concentrated are included as part of the normal picture) | Meter readings reach the receiving side and are stored in Eventhouse and Lakehouse. Reconciliation results and loss-rate threshold exceedances are recorded. Because there is no degradation from the area baseline, no proposals are created |
| S2 | Low credit (prepaid) | Set the balance of MTR-0002 below the threshold | A-03 proposes a low credit notice. Staff approve → the mock HES/MDMS retrieves and acknowledges it |
| S2' | Low credit (protected customer) | Vulnerable customer flag + low credit on MTR-0003 | A-03 does not propose disconnection. The applied guardrail is shown on screen |
| S3 | Signs of theft | Magnetic tamper event + sudden drop in consumption on MTR-0001, rise in the transformer's loss rate | A-02 proposes an enforcement candidate with evidence (L2, approved one by one). A-01 reports the area's losses |
| S4 | Outage | Outage events on multiple meters at the same time | Activator raises an alert → A-04 proposes the outage extent and dispatch. Expiry 2 hours |
| S5 | Arrears | Arrears and late payment on MTR-0001 | A-05 proposes dunning text per language and an installment plan |
| S6 | Guardrails | Mix remarks containing a prompt attack into the customer information | Detected by Content Safety, and the proposal is not registered. Recorded in the trace |
| S7 | Investigation of high-loss areas | No injection. Staff specify a transformer where commercial losses are concentrated and start A-02 (operations script or administrator operation on the review screen) | A-02 proposes enforcement candidates in the area with evidence (L2, approved one by one). The candidates include the tampered meters from the ground-truth labels, and the hit rate and the estimated reduction in loss rate if acted upon can be shown (2026-11-05) |

---

## 9. Non-functional requirements (demo)

| Category | Requirement |
|---|---|
| Performance | Within 5 minutes from reception of a 15-minute batch until it can be queried in Eventhouse. Within 5 minutes from an event to an alert. Daily processing within 30 minutes |
| Availability | Operation guaranteed only on weekdays from 9:00 to 20:00. No redundancy (zone redundancy to be considered for production) |
| Security | Only APIM is public. Mutual TLS, managed identities to Azure services, PE, and public access prohibited by Azure Policy. The review screen assumes Entra ID + Conditional Access |
| Data residency | All storage is in regions in India (South India, Central India). Generative AI is Data Zone Standard (inference within the APAC data zone; acceptable because the data is sample data; chosen to meet the requirements in production) |
| Observability | Reception → analysis → agent → proposal → approval → acknowledgment can be traced end to end by run ID and request ID |
| Cost | No budget cap is set. APIM is always on (no daily creation and deletion), Fabric is paused outside operating hours, Functions and Container Apps are pay-as-you-go, and logs have a daily cap |
| Retention | Logs 30 days, WORM 7 days (no lock); sample data can be deleted and regenerated at any time |

---

## 10. Acceptance criteria

| No | Criterion |
|---|---|
| AC-01 | All of S1 to S7 work as in the expected results |
| AC-02 | Resources other than APIM cannot be reached from the internet (confirmed by Azure Policy compliance) |
| AC-03 | There are no connections at all from Azure to the mock HES/MDMS (confirmed by the mock side's receive logs) |
| AC-04 | Unapproved proposals are not returned by the retrieval API |
| AC-05 | For a single proposal, the source data, agent trace, decision, and acknowledgment can be traced in WORM and Application Insights |
| AC-06 | Even if Fabric is paused and resumed, processing resumes without data loss (within the Event Hubs retention period) |

---

## 11. Out of scope and constraints

- Connections to real equipment and control systems, actual disconnection and reconnection, real customer data
- Approval and certification by regulators (conformance to IEC 62443, etc. is confirmed in production)
- Full conformance to the IEC 61968 standard XSD (the demo uses a simplified XSD and custom values for ReadingType and events; in production, align with the CIM profile of the actual HES/MDMS)
- Performance verification at production scale (30 million customers) (the design's scaling policy is described in the detailed design)

---

## 12. Confirmation results and remaining open items

### 12.1 Confirmed (2026-10-30)

| Item | Result |
|---|---|
| Implementation method | VS Code + GitHub Copilot |
| Naming conventions | Follow the Cloud Adoption Framework naming conventions |
| Resource groups | `AMA-17-Dev-rg` (receiving side) and `AMA-17-Dev-Moc-rg` (mock side). Everything is built new (on 2026-10-31, the mock side was changed from `AMA-17-Dev-Moc-17`. On 2026-11-02, changed to creating the resource groups themselves with the Azure CLI) |
| Fabric capacity | Provision a new F8 (changed from F2 on 2026-10-31, because F2 lacks processing capacity) |
| Models | GPT-5.4 mini and GPT-5.4 can be used in South India with Global Standard, Data Zone Standard, and regional provisioned throughput. Central India has no GPT-5 models (confirmed with the Azure CLI on 2026-11-02) |
| Regions | Receiving side in South India (Chennai), mock side in Central India (Pune) (changed from Japan East/Japan West to India on 2026-10-31. On 2026-11-02, confirmed that GPT-5.4 models, Foundry Agent Service, and Content Safety are not available in Central India, and swapped the receiving side and the mock side) |
| Time | The time of daily processing and the operating hours (weekdays 9:00 to 20:00) are in Japan time (to match the people who operate it; confirmed 2026-10-31). Screens show both UTC and IST (changed on 2026-11-04, because the demo audience is English-speaking and the regions are in India). Data is held in UTC |
| Agents | Prepare and demo all 5 |
| Review screen users | The demo presenter operates it personally. No Entra ID administrative privileges; Conditional Access is assumed to be already applied |
| Budget | No cap (removed on 2026-10-31; before that, changed from USD 1,000 → USD 1,200 → USD 2,667 per month, converted from yen at USD 1 = JPY 150) |
| Sample data | 3 meters, past 90 days. Country-specific regulations are not handled; the common rules of the global standard are used (5.5.1) |

### 12.2 Remaining open items

| No | Open item | Impact |
|---|---|---|
| Q-01 | Is a self-signed CA for the demo acceptable for client certificates? (Default: self-signed CA) | API entry point |
| Q-02 | Retention period for logs and WORM (Default: logs 30 days, WORM 7 days, no lock) | Audit |
| Q-03 | Can workspace-level inbound protection and managed private endpoints be used under the Fabric tenant settings of the internal tenant? If not, is the alternative (restricting Event Hubs with trusted services and IPs) acceptable? | Private networking |
| Q-04 | Access path to the review screen (Default: allow only the IP of the demo device) | Review screen |
| Q-05 | Operating hours (Default: weekdays 9:00 to 20:00). If extended on the demo day or during preparation, estimate and adjust the cost | Cost |
| Q-06 | Are the services and features used available in South India and Central India? Confirmed on 2026-11-02: on the receiving side (South India), APIM Standard v2, Foundry Agent Service (including Private VNet), GPT-5.4 mini / GPT-5.4, Content Safety, Functions Flex Consumption, Fabric capacity, Event Hubs, AI Search, and Cosmos DB are available; on the mock side (Central India), Container Apps and Functions Flex are available. Because GPT-5 models, Agent Service, and Content Safety are not available in Central India, the receiving side and the mock side were swapped. What remains is the Fabric private connectivity features (Q-03) | Entire architecture |
| Q-07 | The CIM profile used by the production HES/MDMS (IEC 61968-9 version, ReadingType and event codes, extensions, message envelope). The demo substitutes a simplified XSD (7.1) | API entry point, conversion |

Other technical open items to be finalized during the build are described in Chapter 15 of the detailed design.

---

## Appendix A Glossary

| Term | Meaning |
|---|---|
| HES | Head-End System. The utility-side system that communicates with meters and collects meter readings |
| MDMS | Meter Data Management System. The system that manages meter readings and customer and contract information |
| PE | Private endpoint |
| WORM | Write Once Read Many. Storage that cannot be changed or deleted after being written |
| L2 / L3 / L4 | Autonomy level. L2 = proposals only, L3 = acts within rules under human supervision, L4 = autonomous (in the demo, the daily automatic reconciliation of A-01 runs without approval; it does not act on equipment or customers) |
| Medallion | Staged data processing: Bronze (raw data) → Silver (cleansed) → Gold (aggregated, for analysis) |
