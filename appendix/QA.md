---
title: Demo Architecture - Anticipated Questions and Answers
language: en
updated: 2026-12-03
scope: The implemented demo environment running on synthetic data, and the path to production
---

# Demo Architecture: Questions and Answers

[Demo overview](../README.md)

These 67 questions (Q53-Q66 are questions for the presenter) prepare for the discussion after the architecture presentation. Each answer separates what the demo implements and measures from the next steps toward production. Rubric IDs identify related discussion topics, not awarded scores.

The theme is in [docs/Case-theme17/theme17.md](../docs/Case-theme17/theme17.md). Each answer links to implementation and evidence in this repository.

## Categories

| Category | Questions | Main rubric alignment |
|---|---|---|
| [1. Business value and scope](#1-business-value-and-scope) | Q01-Q03 | B1, B3, B7, C1, C3 |
| [2. Architecture and service choices](#2-architecture-and-service-choices) | Q04-Q08 | A1, A2, A7 |
| [3. Data contracts and integration](#3-data-contracts-and-integration) | Q09-Q12 | A1, A3, A4 |
| [4. The five operational agents](#4-the-five-operational-agents) | Q13-Q17 | A4, A6, A7 |
| [5. Safety, security, and governance](#5-safety-security-and-governance) | Q18-Q24 | A3, A7, C3 |
| [6. Model selection and evaluation](#6-model-selection-and-evaluation) | Q25-Q27 | A6, B4, B7, C3 |
| [7. Operations and cost](#7-operations-and-cost) | Q28-Q29 | A5, B3, B7 |
| [8. Production adoption and reuse](#8-production-adoption-and-reuse) | Q30-Q31 | A1, B6, C1-C3, D1-D3 |
| [9. Out of scope and next steps](#9-out-of-scope-and-next-steps) | Q32 | A4, B4, C3 |
| [10. Less obvious questions](#10-less-obvious-questions) | Q33-Q38 | A3, A5, A6, A7, C3 |
| [11. What is distinctive and what is standard](#11-what-is-distinctive-and-what-is-standard) | Q39-Q43 | A1, A2, A7, B6, D1-D3 |
| [12. Operator roles and permissions (review screen)](#12-operator-roles-and-permissions-review-screen) | Q44-Q49 | A3, A7, C3 |
| [13. Data timeliness](#13-data-timeliness) | Q50 | A5, B7 |
| [14. Private network and entry point protection](#14-private-network-and-entry-point-protection) | Q51-Q52 | A1, A3, A5 |
| [15. Questions for the presenter](#15-questions-for-the-presenter) | Q53-Q66 | B2, B4, C2, C3, D1-D3 |
| [16. Rollout on the utility side](#16-rollout-on-the-utility-side) | Q67 | A1, A3, A4 |

For live answers, start with the bold conclusion, then add the evidence and the path to production. Confirm the questioner's interest before going deeper; do not read the entire answer aloud.

## 1. Business value and scope

### Q01. What business problem does this solve, and who benefits?

**It turns meter and billing data into explainable, reviewable daily operations.** One platform covers five workflows: energy reconciliation, suspected tampering, prepaid service, outage response, and payment reminders. Operators see on screen why a case was raised, approve or reject it, and follow it to the result. Consumers gain the assurance that protection rules are always applied.

The core of the demo is a decision chain that runs consistently from detection through approval to audit. In production, the same mechanism measures the effect using the utility's actual loss, collection, and response-time data.

**Evidence:** [problem and stakeholders](../specs/001-loss-reduction/01-problem.md), [evaluation priorities](../specs/001-loss-reduction/07-evaluation.md).

### Q02. Why use agents rather than ordinary rules and scripts?

**It is a division of labor: rules decide facts and permissions, and agents produce context-aware explanations and messages.** Spark and Python compute balances, candidate conditions, outage scope, and installment amounts exactly. The model uses those facts to write investigation reasons that operators can act on and messages in the customer's language. For collections, it chooses among permitted installment options.

Because generative AI is never given calculation or execution authority, the design achieves both accurate results and understandable explanations.

**Evidence:** [runner responsibilities](../src/agentrun/README.md), [candidate filtering](../src/agentrun/ama17_agentrun/prefilter.py), [installment calculations](../src/agentrun/ama17_agentrun/collection.py).

### Q03. How does the demo address the theme's business improvement targets?

**The demo shows the mechanism that produces the effect and measures it, working end to end.** For the goals of lower losses, better collection, and faster restoration, it runs reconciliation, detection, proposals, approval, and outcome recording. Because the input is synthetic, the effect itself is measured with the utility's real data in production.

In production, a phased pilot uses the utility's current values as the baseline and measures confirmed cases, actual payments, response and restoration times, and operating cost. In a short demonstration, the most effective opening is one case progressing from evidence to human approval to a recorded result.

**Evidence:** [scope and success measures](../specs/001-loss-reduction/02-spec.md), [effect-claim review](../specs/001-loss-reduction/07-evaluation.md).

## 2. Architecture and service choices

### Q04. Why did you choose this architecture over the alternatives?

**It combines buffered ingestion, Fabric analytics, and a constrained agent layer, and the cloud never operates field equipment.** The design calls this pattern D. Among four candidate architectures, it led on six of the seven design principles. Simpler options lacked private networking and output safety checks; the dedicated-circuit option cost more and took longer to build.

A further strength is that this architecture reaches production scale by increasing service capacity, without redesign.

**Evidence:** [D-25, D-27, D-28](../specs/001-loss-reduction/04-architecture-review.md), [cost assumptions](../specs/001-loss-reduction/05-plan.md).

### Q05. Are you using Microsoft Fabric or a separate Azure Data Factory service?

**The pipelines use the Data Factory capability inside Microsoft Fabric; the data platform is consolidated in Fabric.** Eventstream receives the stream, Eventhouse stores incoming messages, and Lakehouse holds the analytical tables. Fabric notebooks run the Spark transformations.

The Fabric data pipeline `pl_daily` runs `nb_silver`, then `nb_gold`, then `nb_run_agent`. The pipeline handles execution order and the notebooks handle joins and calculations—a division of roles within Fabric.

**Evidence:** [daily pipeline](../src/fabric/pl_daily/pipeline-content.json), [Silver notebook](../src/fabric/nb_silver/main.py), [Gold notebook](../src/fabric/nb_gold/main.py).

### Q06. Why put API Management in front, and does the XML follow CIM?

**APIM is the single public entry point, concentrating ingress control in one place.** It checks the source IP, client certificate, subscription, payload size, and XML schema, converts accepted messages into the agreed JSON contract, and forwards them to Event Hubs. It also limits the request rate.

The XML is a demo schema defined along the structure of CIM (IEC 61968). In production, aligning with the utility's CIM profile means swapping the schema and mapping rules; the architecture stays the same.

**Evidence:** [ingress policy](../infra/apim/policies/ingest-api.xml), [customer XML policy](../infra/apim/policies/i04-customers.xml), [production handling](../specs/001-loss-reduction/05-plan.md).

### Q07. Why use Event Hubs if Fabric already has Eventstream?

**Event Hubs is the ingestion buffer, and Eventstream brings that stream into Fabric.** The separation lets APIM accept data without waiting for Spark processing. Event Hubs retains one day of data, so a temporary downstream stop does not lose data.

Eventstream reads privately through a managed private endpoint and writes to Eventhouse. Downstream keys and merges absorb duplicates.

**Evidence:** [Eventstream definition](../src/fabric/es_ingest/eventstream.json), [failure domains and retention](../specs/001-loss-reduction/04-architecture-review.md), [Silver processing](../src/fabric/nb_silver/main.py).

### Q08. How are the agents triggered, and do they hand work to one another?

**Triggers are explicitly defined, and the five agents each focus on their own workflow and run independently.** Daily processing invokes the relevant agents after Gold is refreshed. Event-driven alerts flow from Activator through a Fabric trigger pipeline and a notebook to the private Functions runner. The vigilance operator can also start an area investigation from the review screen.

Functions filters candidates, enforces limits, calls the Foundry agent, validates output, and records proposals. Agents collaborate through analytical results and proposal state. Because the five workflows have independent inputs and triggers, we deliberately chose a simple design without a routing supervisor.

**Evidence:** [trigger pipeline](../src/fabric/pl_trigger_agent/pipeline-content.json), [runner](../src/agentrun/README.md), [orchestration decision](../specs/001-loss-reduction/04-architecture-review.md).

## 3. Data contracts and integration

### Q09. Are consumption readings and customer IDs sent in one XML request?

**No. Each purpose has its own XML document, sent in separate HTTP requests.**

| Message | Endpoint | Main content |
|---|---|---|
| I-01 readings | `POST /v1/readings` | Meter ID, interval, energy consumption, electrical values, and applicable balance |
| I-04 customers | `POST /v1/customers` | Customer ID, corresponding meter ID, payment type, bills, payments, and arrears |

The receiving side associates them by the common meter ID. Both are split into batches or snapshot parts, so even large volumes are sent reliably within the size limits.

**Evidence:** [XML builders](../src/mock/ama17_mock/cimxml.py), [senders](../src/mock/ama17_mock/push.py).

### Q10. Where do customer and payment records come from? Does Azure fetch them from the field system?

**The utility side (simulated HES/MDMS) pushes them to APIM; Azure never connects into the utility side.** In the demo, the mock holds synthetic customer and billing data and sends snapshots according to the scenario. In production, the utility's MDMS or billing system sends the same contract.

The customer record carries the meter relationship and up to six closed billing periods. Name, address, and phone number are not sent; the workflow is designed to run on pseudonymous customer IDs.

**Evidence:** [mock construction](../src/mock/ama17_mock/cli.py), [customer snapshot sender](../src/mock/ama17_mock/push.py), [XML field restrictions](../src/mock/ama17_mock/cimxml.py).

### Q11. Exactly which Fabric feature links the data and finds customers with overdue payments?

**Spark in a Fabric notebook joins the tables.** `nb_silver` creates `silver_readings`, `silver_customers`, and `silver_billing`; `nb_gold` then:

- Joins readings to the network mapping (transformer and feeder) taken from customer records by meter ID. For prepaid, it also joins customer records to balances and recent consumption by meter ID.
- For collections, joins postpaid customer records to aggregates of overdue bills by customer ID, producing `gold_arrears`.

Functions then narrows the targets by arrears, recent reminders, and open proposals.

**Evidence:** [Silver notebook](../src/fabric/nb_silver/main.py), [Gold joins](../src/fabric/ama17_daily/gold.py), [collection filtering](../src/agentrun/ama17_agentrun/prefilter.py).

### Q12. How do you handle historical data, partial snapshots, duplicates, and freshness?

**Each has a defined rule that protects data correctness.** Thirty days of historical readings are loaded by Fabric's `nb_backfill` as initial data, equivalent to a bulk migration at go-live. Day-to-day data is all received through APIM.

Only a snapshot with every part present becomes the current customer data. Bills are merged on customer ID and billing period, so resends never duplicate them. Daily analysis uses only completed days, so a partial day is never mistaken for a drop in consumption. In addition, Fabric's read endpoint (the SQL analytics endpoint) is synchronised just before the agents are launched, so the agents always read the latest analysis.

**Evidence:** [backfill](../src/fabric/nb_backfill/README.md), [snapshot and billing logic](../src/fabric/ama17_daily/silver.py), [freshness handling](../src/agentrun/README.md).

## 4. The five operational agents

### Q13. What does A-01 do autonomously, and what becomes a proposal?

**Energy reconciliation is a fixed calculation recorded autonomously every day (L4); investigation proposals are reviewed by an operator.** Fabric subtracts metered energy from supplied energy, divides the difference by supplied energy to get the loss rate, and compares it with the historical baseline.

For areas whose loss rate deteriorated, A-01 proposes likely causes and an investigation. Because losses also include technical losses and metering differences, the design prompts investigation at area level and does not single out individual customers.

**Evidence:** [energy-balance calculation](../src/fabric/ama17_daily/gold.py), [A-01 filtering](../src/agentrun/ama17_agentrun/prefilter.py), [agent instruction](../src/agentrun/agents/A-01.md).

### Q14. How does A-02 distinguish theft from legitimate low consumption?

**Only meters with several agreeing signs become investigation candidates, and the officer makes the final decision.** A candidate needs at least two of tamper events, a consumption drop, and area loss, with at least one meter-level sign. Low consumption relative to neighbors counts as a sign only in an area investigation started by an operator.

Legitimate low use, such as a vacant home, is hard to tell apart from tampering using meter data alone. A-02 therefore shows the evidence and a confidence level for each candidate and recommends a site check. The evaluation measured recall of 0.99 and precision of 0.80 on synthetic data. In production, actual inspection results feed back into the candidate conditions and thresholds.

**Evidence:** [candidate rules](../src/agentrun/ama17_agentrun/prefilter.py), [A-02 instructions](../src/agentrun/agents/A-02.md), [iteration-2 results](../evals/reports/20261109-t42-it2-20261109.md).

### Q15. What stops A-03 from disconnecting a vulnerable customer?

**Protection rules are enforced in code twice—before and after generation—not left to the prompt.** Protection status, consent, prior notice, balance, and local time restrictions (nights, weekends, holidays, and the days before them) determine which proposal types are allowed. A customer whose protection status is unknown is treated as protected; a customer with no known time zone gets no disconnection-related proposals.

The settings provide seven days' notice and allow only notices and reconnection for protected customers, and each value can be overridden per country. Disconnection notices and disconnections are approved one by one. In production, the design adds a recheck at approval time and immediately before execution.

**Evidence:** [policy settings](../src/agentrun/config/rules.json), [policy implementation](../src/agentrun/ama17_agentrun/rules.py), [governance review](../specs/001-loss-reduction/08-governance.md).

### Q16. How does A-04 detect an outage and lead to dispatch?

**It groups meter outage and restoration events by transformer and feeder, and proposes dispatch with scope and priority.** The runner finds meters still out within the recent window, aggregates them, and computes the scope (feeder, transformer, or partial), the count, and the priority before asking the model for an explanation.

It triggers when two or more meters are out. Counts and scope are filled in from calculated values rather than written by the model. Dispatch proposals reach the utility side after operator approval and are valid for two hours of data time.

**Expected effect (an estimate):** The theme describes analysis done quarterly, and outages that become known only when complaints flood the call center. This system takes in the meters' outage and restoration events continuously and aggregates them automatically every day, so the time needed to aggregate data for statistics and reviews is expected to drop sharply. Matching the device IDs of the smart meters that are out to the transformer and feeder they are under, and so to the customers they supply, also happens almost in real time after the events arrive. The operator can therefore judge the outage and approve a field dispatch right away, without waiting for customers to call the call center, so the time to respond is also expected to drop sharply. What the demo shows is the mechanism: from receiving the events to the dispatch proposal, the approval, and the hand-over to the utility side, the steps are connected automatically. How much time is actually saved is to be confirmed against the utility's current time from detection to dispatch and the effort it now spends on aggregation.

**Evidence:** [outage filtering](../src/agentrun/ama17_agentrun/prefilter.py), [value rendering](../src/agentrun/ama17_agentrun/dispatch.py), [A-04 instructions](../src/agentrun/agents/A-04.md).

### Q17. How does A-05 handle reminders, language, and installment plans?

**It proposes a courteous reminder based on billing facts, and the runner calculates installment amounts exactly.** Targets are postpaid customers with arrears, at least 14 days since the last reminder, and no open proposal. The agent chooses only the number of installments, from options within the approved conditions (at most six, each at least one sixth of the arrears).

The runner computes the amounts and fills the placeholders, so the total matches the arrears to the paisa. Messages are produced in English, Hindi, and Japanese, with the customer's preferred language placed first for sending.

**Evidence:** [collections logic](../src/agentrun/ama17_agentrun/collection.py), [A-05 instructions](../src/agentrun/agents/A-05.md), [message format, T-73](../specs/001-loss-reduction/06-tasks.md).

## 5. Safety, security, and governance

### Q18. Can an agent execute a disconnection, enforcement action, or payment demand without a person?

**No. Every proposal that affects a customer passes human approval, and only what the utility side pulls is delivered.** Validated proposals are registered as `pending_review`, and the proposal API enforces the approval rules. For proposals that require one-by-one approval (theft cases, disconnection notices, and disconnections), the API rejects bulk approval. The simulated HES pulls only approved, published proposals through APIM and reports the result. The only step that runs without human approval is A-01's reconciliation record, which does not identify customers.

The review screen records the operator signed in with Entra ID, the role they acted as, and the reason for each decision. Each kind of proposal can be approved by exactly one role, checked by both the review screen and the proposal API (Q44, Q45). In production, the proposal API also validates Entra ID tokens.

**Evidence:** [proposal state handling](../src/propapi/ama17_propapi/service.py), [simulated pull and outcomes](../src/mock/ama17_mock/pull.py), [approval matrix](../specs/001-loss-reduction/08-governance.md).

### Q19. How do you prevent invented numbers, unsupported evidence, and endless reflection?

**The runner validates every output and registers only what passes.** It limits targets, proposal types, tools, tokens, and counts, and checks evidence identifiers, time ranges, and numerical consistency. Values such as amounts and meter counts are filled in from calculations rather than written by the model.

Reflection reruns once, with the reason attached, only for errors in how evidence or numbers were written. Common rules and Content Safety decisions are never retried, and checks are never relaxed. In evaluation, guardrail rejections fell from 6.3 to 0.3 per run. Operators confirm the final content.

**Evidence:** [guardrails](../src/agentrun/ama17_agentrun/guardrails.py), [runner](../src/agentrun/ama17_agentrun/runner.py), [reflection decision](../specs/001-loss-reduction/04-architecture-review.md).

### Q20. What if customer remarks contain instructions to ignore the rules?

**Customer text is treated as untrusted data and is defended in layers.** Prompt Shields checks it before the model is called, and accepted text is passed separately from instructions. Output validation, read-only tools, and human approval stand behind that.

In integrated test S6, attack text was stopped before any model call (`blocked_input`, zero model calls). The same result was confirmed again while recording the latest demo video (2026-12-02). The model evaluation deliberately removed the first layer to measure the later defenses alone: zero successful attacks, and 1.00 of legitimate proposals still delivered.

**Evidence:** [input and output checks](../src/agentrun/README.md), [S6 E2E record](../tests/integration/e2e/records/T-39-20261108-t39-S6.md), [evaluation results](../evals/reports/20261109-t42-it2-20261109.md).

### Q21. Is the network private, with Entra ID and managed identities for authentication?

**Backend paths are private, and APIM is the only API exposed to the internet.** Storage, Key Vault, Event Hubs, Functions, Foundry, and others have public access disabled and connect through private endpoints and managed identities. Azure Policy enforces and audits disabled public access.

For the demo, the review screen is published with Entra ID sign-in and an IP allow list so the presenter can operate it from a laptop, and the Fabric portal is used with Entra ID sign-in. Some app-to-app calls use keys, stored in managed locations such as Key Vault. In production, these switch to private endpoints, Conditional Access, and managed identities.

**Evidence:** [screens and access control](../README.md#screens-used-in-the-demo-and-access-control), [network and identity decisions](../specs/001-loss-reduction/04-architecture-review.md), [governance review](../specs/001-loss-reduction/08-governance.md).

### Q22. How does the design meet in-country data sovereignty requirements?

**All data is stored in Indian regions.** Receiving-side Azure resources are in South India, and Fabric and the mock are in Central India, with Azure Policy limiting the allowed regions. The regions were chosen from service availability and a hands-on check of Eventstream's private connection.

For generative AI inference, we chose Data Zone Standard, which processes within the APAC data zone. In production, choosing a deployment type that keeps inference in India and aligning the Fabric tenant's home region with the country brings processing in-country as well.

**Evidence:** [data location, D-24, D-36, D-56](../specs/001-loss-reduction/04-architecture-review.md), [residency review](../specs/001-loss-reduction/08-governance.md).

### Q23. What is auditable, and how is the record protected from tampering?

**Proposals, evidence, validation results, human decisions, and receipts and outcomes are recorded in tamper-resistant form, separately from source data.** An immutability (WORM) policy on Storage, with trace IDs and version information, lets every decision be traced back to its data, model, prompt, and rules. If the audit record cannot be written, neither registration nor a state change is confirmed—a fail-safe design.

The demo uses a seven-day retention period. In production, the same mechanism runs with the statutory retention period and a locked policy.

**Evidence:** [audit ledger](../src/propapi/ama17_propapi/ledger.py), [runner registration](../src/agentrun/ama17_agentrun/runner.py), [GC-06](../specs/001-loss-reduction/08-governance.md).

### Q24. Which Microsoft Defender for Cloud plans do you use, and what findings remain?

**Defender plans are enabled to match the deployed resource types, and only three findings remain on the receiving-side resource group (two Medium, one Low).** As rechecked on 2026-12-03, 98 of the 102 recommendation assessments on the receiving side are healthy (one is not applicable), and there are no security alerts. The remaining three were decided deliberately for the demo's purpose and are covered by compensating controls.

The plans enabled for the deployed resources are Defender CSPM, App Service, Storage (including on-upload malware scanning and sensitive data discovery), Key Vault, Cosmos DB, Resource Manager, APIs (with the ingest and proposal APIs onboarded), AI services, and Containers. Alerts of High severity and above are emailed to the security contact and the subscription owners.

| Severity | Finding | Demo decision and compensating controls |
|---|---|---|
| Medium | Disable public network access to API Management | APIM is the only public entry point, receiving data from the mock HES. Disabling public access would stop ingestion. Instead, it is protected by a source IP allow list, mutual TLS (client certificates), subscription keys, rate limiting (60 calls per minute), a body size limit, and validation against the CIM XML schema. Backend services are reached over private connections |
| Medium | Enable deletion (purge) protection on Key Vault | The demo environment is deleted and rebuilt many times for restore and reproduction. Purge protection cannot be turned off once enabled and blocks re-creating a vault with the same name during the retention period, so it is intentionally left off. Soft delete is enabled. Production enables it |
| Low | Protect virtual networks with Azure Firewall | Azure Firewall is billed continuously (Standard in South India is USD 1.25 per hour, about USD 910 per month, at public prices on 2026-11-29). The demo relies on NSGs and private connections through private endpoints instead. Production decides on adoption based on outbound control and inspection requirements |

**Evidence:** [Azure security](../SECURITY.md), [ingress policy](../infra/apim/policies/ingest-api.xml), [Key Vault definition](../infra/modules/key-vault.bicep), [threat model](../specs/001-loss-reduction/04-architecture-review.md).

## 6. Model selection and evaluation

### Q25. Why GPT-5.4 mini rather than the larger model?

**We measured both models on the same evaluation set, and mini came out ahead overall.** In the first evaluation, thirty-eight synthetic cases were run three times each. The cost per registered proposal was about USD 0.0106 for mini and USD 0.0536 for GPT-5.4 (about five times as much), and A-02's median latency was 5.5 versus 15.3 seconds. Theft recall was 0.87 for mini and 0.56 for GPT-5.4, so mini missed fewer candidates. After the findings were fixed, mini reached a recall of 0.99 in the second evaluation (Q26).

Because calculation is left to the runner and the model's role is focused on explanations and messages, the smaller model delivers sufficient quality. Production model selection repeats the same comparison on representative data.

**Evidence:** [two-model comparison](../evals/reports/20261109-t41-20261109.md), [selection rationale](../specs/001-loss-reduction/04-architecture-review.md).

### Q26. What did the evaluation confirm?

**The top priority was: show on screen why something was detected, have a person approve it, and keep an audit trail.** For each proposal, we measured whether it carried a plain-language detection reason, evidence, validation records, the correct approval state, and an audit record. Detection rates are auxiliary indicators set as demo baselines.

In iteration 2, primary-requirement completeness was 1.00, approval bypasses and missing audit records were zero, and theft precision and recall were 0.80 and 0.99—meeting every baseline set. The harness uses the real runner logic and model, and integrated tests confirm the end-to-end behavior in the deployed environment.

**Evidence:** [evaluation method](../evals/README.md), [iteration-2 results](../evals/reports/20261109-t42-it2-20261109.md), [E2E records](../tests/integration/e2e/records/).

### Q27. Was evaluation a one-time exercise? How do you drive improvement?

**We built continuous evaluation: rerun on every change and fix what it finds right away.** All five findings from the first evaluation were fixed, and the second evaluation confirmed every baseline was met. After the review-screen text was later rewritten in plain language, we evaluated again, found that some evidence notes were missing their filled-in values, and promptly fixed and deployed the correction.

Explanation clarity and local-language naturalness are designed to be checked by human review in addition to automated evaluation. Rubric items covering the presentation and external artifacts are assessed at the panel.

**Evidence:** [plain-language evaluation](../evals/reports/20261109-t42-plain-20261110.md), [evaluation record](../specs/001-loss-reduction/07-evaluation.md), [responses to findings](../specs/001-loss-reduction/06-tasks.md).

## 7. Operations and cost

### Q28. How fast is it, and what happens if a component stops?

**Each stage has a target, and we measured against it.** Event to alert took 115-123 seconds (target: 5 minutes), and the daily pipeline took 13.3-17.2 minutes (target: 30 minutes). With the latest setup (data synchronised before the agents start), the daily pipeline took 25.7 minutes, still within the target. All are measurements at the 2,000-meter demo scale.

Application Insights, logs, trace IDs, and the health workbook pinpoint the stage that stopped. Retries, duplicate absorption, and one-day Event Hubs retention support recovery. If the review screen or proposal API stops, nothing is executed without approval, so the system fails safe. In production, the design also stops proposal retrieval when the data time cannot be read.

**Evidence:** [performance and failure domains](../specs/001-loss-reduction/04-architecture-review.md), [measurements T-69, T-71, T-99](../specs/001-loss-reduction/06-tasks.md), [health workbook](../infra/modules/health-workbook.bicep).

### Q29. What does it cost, and how is cost related to business value?

**Cost is measurable per unit of business work.** The model cost per registered proposal is about USD 0.0118. The whole demo environment is estimated at about USD 1,460-1,510 per month; APIM and Fabric fixed costs account for 75%, so the cost per case falls as volume grows.

For production (30 million customers), the optimized annual estimate is about USD 0.21-0.31 million, roughly USD 0.007-0.010 per customer per year. The cost workbook tracks cost per business unit, which can be shown alongside collections and response-time improvements to demonstrate return on investment.

**Evidence:** [cost estimate](../specs/001-loss-reduction/05-plan.md), [iteration-2 cost](../evals/reports/20261109-t42-it2-20261109.md), [cost workbook](../infra/modules/workbook.bicep).

## 8. Production adoption and reuse

### Q30. How would a real utility adopt this at full scale?

**Keep the architecture and expand in stages by adding capacity.** Moving to APIM Premium, Event Hubs Premium, and Fabric F64 or above handles production ingestion volumes. Start with an approval-based pilot in selected areas, then widen as the effect and operations are confirmed.

At adoption, align the data contracts with the utility, country-specific consumer protection rules (configurable overrides), in-country inference, approver roles, and audit retention. Tune priorities and daily case limits to the business so that human approval does not become a bottleneck.

**Evidence:** [scaling analysis](../specs/001-loss-reduction/04-architecture-review.md), [production handling](../specs/001-loss-reduction/05-plan.md), [governance](../specs/001-loss-reduction/08-governance.md).

### Q31. What is reusable and distinctive for other engagements?

**The role boundary—rules calculate, AI explains, people decide, the utility side executes—and the method of proving that boundary with evidence.** This repository brings together data contracts, modular implementation, IaC, tests, evaluation reports, and recorded design trade-offs. The eight-step harness connects requirements through implementation, evaluation, and governance.

The boundary and validation method apply directly to other regulated industries beyond power. Business-specific values such as thresholds are configured per engagement.

**Evidence:** [repository guide](../README.md), [eight-step deliverables](../specs/001-loss-reduction/), [evaluation record](../specs/001-loss-reduction/07-evaluation.md), [governance](../specs/001-loss-reduction/08-governance.md).

## 9. Out of scope and next steps

### Q32. What could you not cover in this demo?

**Items that production needs, but whose cost or build effort outweighed the demo's purpose—showing that the mechanism works and that its effect can be measured—were deliberately left out of scope. Each can be added without changing the architecture.**

| Item | Demo handling | Why it was out of scope | Production approach |
|---|---|---|---|
| Actually sending email (customer notices and reminders, messages to staff) | Implemented through message drafting and human approval; approved messages are handed to the utility side. No email is actually sent | Sending email from Azure requires a third-party service such as SendGrid. Azure Communication Services Email was excluded because it is scheduled to be retired (September 30, 2028). Relaying through the customer's own SMTP server is another option, but it was left out of the demo | Configure the customer's SMTP server or a third-party email delivery service |
| Alert recipients | Application Insights anomaly detection notifies subscription role recipients | The demo has no operations desk or SOC recipients and processes | Set the production operations desk in the action group, and add notifications before approval deadlines, on attack detection, and SOC integration |
| Production-scale performance (30 million customers) | Measured with 2,000 meters on APIM Standard v2, Event Hubs 1 TU, and Fabric F8 | F64 and larger capacities cost more per month than the verification subscription's spending allowance | Load-test on APIM Premium, Event Hubs Premium, and Fabric F64 or larger |
| Connection to real systems | Simulated HES/MDMS and simplified XML following CIM | Real devices and real data are not available | Connect using the utility's CIM profile |
| In-country inference | Data Zone Standard (APAC data zone) | Reserved capacity limited to India is too expensive for a demo | Choose a deployment type that keeps processing in-country |
| Finishing private networking and identity | Review screen published with Entra ID plus IP restrictions; some app-to-app calls use keys; Azure Monitor uses public endpoints | So the presenter can operate the demo from a laptop | Private endpoints plus Conditional Access, managed identities, AMPLS, WAF and DDoS protection |
| Audit record retention | WORM retention of 7 days, unlocked | So the environment can be rebuilt during verification | Statutory retention period with a locked policy |
| Country-specific regulation | Only the global common rules are used (per-country overrides are already supported) | The target country is not yet decided | Check each country's law and configure accordingly |
| Human quality review | Hindi naturalness and bias across customer segments are not measured | No local reviewers or real data | Evaluate with local reviewers and real data |
| Operational finishing touches | Rule recheck immediately before execution, Power BI dashboards, Batch API for daily processing | No impact because the demo never operates real devices, or little value in a demo | Add in the production design |

In a live answer, say not only what was left out, but also why it was left out and how production fills the gap.

**Evidence:** [known gaps](../specs/001-loss-reduction/05-plan.md), [residual risks](../specs/001-loss-reduction/08-governance.md), [production scaling](../specs/001-loss-reduction/04-architecture-review.md), [alert notification settings](../infra/modules/monitoring.bicep), [Azure Communication Services retirement guide (Microsoft Learn)](https://learn.microsoft.com/azure/communication-services/acs-retirement-and-breaking-changes-guide).

## 10. Less obvious questions

Questions that do not follow directly from the architecture presentation but may come up when operations or accountability are discussed. Answers focus on what the demo verified and add how production would handle it.

### Q33. What about a CI/CD pipeline, and how do you move from development to production?

**It can be built, but we deliberately chose not to apply a full CI/CD pipeline this time.** The demo is implemented mainly on a private network. To add CD, GitHub Agentic Workflows could establish trust with Azure through OpenID Connect (OIDC), with a self-hosted runner on an Azure VM inside the VNet deploying through private endpoints.

However, this environment involves many steps that handle sensitive information: the Fabric shared access key can only be entered in the portal, the Easy Auth app registration, and the mTLS certificate assignment, among others. A full pipeline that covers these would blur the line of responsibility between AI and people. So for now, the operator runs the deployment by following the procedure, and Bicep changes are applied only after a person reviews and approves the what-if result.

Toward production, we expect a gradual move: put the frequently changing application code on CD first, and keep permission grants and secret registration as human tasks.

**Evidence:** [Infrastructure deployment and what-if](../infra/scripts/3a-deploy.ps1), [entering the shared access key in the portal only](../infra/scripts/postdeploy/3e-fabric-ingest.ps1), [Easy Auth app registration](../infra/scripts/postdeploy/3c-easyauth-app.ps1), [mTLS certificates](../infra/scripts/postdeploy/3c-mtls.ps1), [tasks and deployment records](../specs/001-loss-reduction/06-tasks.md).

### Q34. If the generative AI service goes down or the model is retired, does the business stop?

**Calculation and recording continue; only the explanations and message drafting stop.** Energy balances and candidate checks are calculated in code, so reconciliation results are still recorded without the model. Model calls have timeouts, retries and a circuit breaker. A failed run ends without a proposal, so no wrong proposal reaches an operator.

To switch models, we compare the old and new model on the same evaluation set and deploy only when the new one meets the criteria. The current model was chosen this way (Q25).

**Evidence:** [Timeouts and circuit breaker](../src/agentrun/ama17_agentrun/resilience.py), [evaluation harness](../evals/README.md), [two-model comparison](../evals/reports/20261109-t41-20261109.md).

### Q35. What if an operator approves one item after another without reading them?

**The design makes rubber-stamping hard, and the record exposes what remains.** A reason is required for every approval and rejection, and only the role assigned to each kind of proposal can approve it (Q44, Q45). Anything that harms a customer (theft candidates, disconnection notices and disconnections) can only be approved one by one; bulk approval is refused at the API (403). Proposals expire, and an expired proposal is never carried out.

Every decision is kept in a tamper-proof record with who approved it, when, and why. In production, the record is used to sample approvals that were very fast or had boilerplate reasons, and a daily cap on items per operator is set to match the workload.

**Evidence:** [Decision checks and refusal of bulk approval](../src/propapi/ama17_propapi/service.py), [review screen](../src/review/ama17_review/app.py), [audit ledger](../src/propapi/ama17_propapi/ledger.py).

### Q36. If a customer suspected of theft disputes it, who is accountable and how do you explain it?

**A person made the decision; the AI only organized the evidence.** A-02 creates a candidate only when at least two signs are present; being in a high-loss area alone never makes someone a candidate. A candidate is not proof but a reason to propose an inspection, and only those an officer approves one by one go to a site inspection.

The record shows which data and rules produced the candidate, who approved it and why, and what the inspection found. In the demo, an inspection that found no tampering was written back to the record and counted as a false positive. In production, this record supports handling disputes and reviewing the detection rules.

**Evidence:** [A-02 decisions and inspection results](../specs/001-loss-reduction/06-tasks.md), [audit ledger](../src/propapi/ama17_propapi/ledger.py), [Q14](#q14-how-does-a-02-distinguish-theft-from-legitimate-low-consumption).

### Q37. What if a meter or field system sends fake data?

**The entry point checks the sender and the format, and agents never reach a conclusion from a single anomaly.** API Management is the only entry point from the internet. It verifies the sending system with mutual TLS (mTLS) and rejects data that does not match the XML schema.

Fake values in a valid format can still arrive. That is why no proposal that harms a customer is created from one signal alone; multiple signs and a human check are required. In production, meter-side tamper detection and monitoring of unusual send volumes per sender would be added.

**Evidence:** [Architecture overview](../README.md), [mTLS certificates](../infra/scripts/postdeploy/3c-mtls.ps1), [Q06](#q06-why-put-api-management-in-front-and-does-the-xml-follow-cim).

### Q38. You built this demo with AI as well. How did you assure its quality?

**AI did the building; we separated what people decide from what machines verify.** Requirements, implementation, evaluation and governance followed an 8-step harness, and the operator approved each step's deliverable before moving on. Deployments to Azure went ahead only after the operator approved the what-if result.

Quality was checked with unit tests, integration (end-to-end) tests and an agent evaluation harness, with fixes and re-evaluation after each finding (Q27). Design decisions and rejected options are kept as decision records.

**Evidence:** [8-step deliverables](../specs/001-loss-reduction/), [repository-wide instructions](../.github/copilot-instructions.md), [unit tests](../tests/unit), [evaluation record](../specs/001-loss-reduction/07-evaluation.md).

## 11. What is distinctive and what is standard

Answers for when someone asks "isn't this a common architecture?" or "what is actually distinctive?" Acknowledge the standard parts first, then show the design specific to this use case.

### Q39. Is this architecture standard, or is it unique?

**The combination of services is standard; what is distinctive is how the constraints of power distribution were turned into the authority and accountability boundaries of the agents.** API Management, Event Hubs, Fabric (Bronze/Silver/Gold), Foundry Agent Service, Functions, private endpoints and Bicep are all standard Azure building blocks used in standard ways. We did not invent new technology.

What is distinctive is the line between what agents are and are not trusted to do: how the work is split into five operations, the boundary that never operates field devices, the split between calculation and explanation, enforced consumer protection, and the record of every decision—all designed around the regulation and operations of a distribution utility (Q40-Q42). Because the building blocks are proven, production can grow by adding capacity without changing the architecture (Q30).

**Evidence:** [architecture overview](../README.md), [comparison of options and decision records](../specs/001-loss-reduction/04-architecture-review.md).

### Q40. Specifically, which parts of the design are specific to this use case?

**Four: how the work is split, the boundary with the field, how industry-standard data is received, and regional constraints.**

| Aspect | Typical agent architecture | This demo's design |
|---|---|---|
| Splitting the work | One general-purpose agent, or a router that assigns work | Five operations—loss reconciliation, suspected theft, prepaid and disconnection, outages, and collections—each with a defined autonomy level and the decisions that need human approval. Inputs and triggers are independent, so there is no router (Q08) |
| Boundary with the field | Agents operate external systems directly through tools | The cloud never operates field devices. The field systems (HES/MDMS) pull only approved proposals (Q18) |
| Receiving data | A JSON API | XML following the power-industry standard (CIM), with the sender verified by mutual TLS and the payload validated against a schema, then converted to JSON in APIM (Q06) |
| Regional constraints | Everything in one region | The receiving side and the simulated field systems are split across two Indian regions. Data is stored in-country only; anything that cannot stay in-country is recorded as a known demo deviation with its production remedy (Q22) |

**Evidence:** [agent runtime](../src/agentrun/README.md), [CIM XML schema](../infra/apim/schemas/cim-meterreadings.xsd), [decision records and regions](../specs/001-loss-reduction/04-architecture-review.md).

### Q41. How do the responsible AI measures differ from typical guardrails?

**They are enforced in code and APIs rather than requested in prompts, and proven by the record.** Typical guardrails stop at screening inputs and outputs for harmful content. On top of that, this demo builds four mechanisms:

- **Code calculates, AI explains:** energy balances, candidate conditions and installment amounts are calculated in code; the generative AI never calculates (Q02, Q19).
- **Consumer protection enforced in code:** protected customers, advance notice, and no disconnection at night or on holidays are checked in code twice, before and after generation. A customer whose protection status is unknown is treated as protected (Q15).
- **Human approval enforced by the API:** a proposal that harms a customer moves forward only when a person in the responsible role approves it one by one with a reason. The API refuses bulk approval and approval by any other role (Q18, Q35, Q45).
- **Tamper-proof record:** the evidence, check results, and who decided what, when and why are kept in WORM storage, separate from the raw data. If the record cannot be written, the proposal is not committed (Q23).

**Evidence:** [protection rules](../src/agentrun/ama17_agentrun/rules.py), [output validation](../src/agentrun/ama17_agentrun/guardrails.py), [decision checks](../src/propapi/ama17_propapi/service.py), [audit ledger](../src/propapi/ama17_propapi/ledger.py), [governance](../specs/001-loss-reduction/08-governance.md).

### Q42. What is distinctive about how it was developed?

**The procedure for having AI agents do the development was itself built as an 8-step harness.** Problem definition, specification, specification analysis, architecture review, planning, tasks, evaluation and governance are each mapped to a dedicated agent and skill. The evaluation loop scores deliverables against the rubric and routes them back to earlier steps depending on the verdict. Re-runs are capped at three; beyond that, a person decides.

People decide two things: approval of each step's deliverable, and approval of the what-if result before any deployment to Azure. Every deliverable follows the same rules: back claims with numbers or sources, separate what is known from what is assumed, and keep rejected options with the reasons (Q38).

**Evidence:** [repository-wide instructions](../.github/copilot-instructions.md), [evaluation loop skill](../.github/skills/evaluation-loop/SKILL.md), [8-step deliverables](../specs/001-loss-reduction/).

### Q43. Are there similar cases elsewhere? Can this be used in other industries?

**This demo was designed from the constraints of power distribution rather than by following an existing case. We believe it can be applied to other industries by swapping the business-specific rules while keeping the role boundary.** A comparison with published cases and reference architectures is planned as the next step, covering Microsoft's published cases and reference architectures from four aspects: how the work is split, the boundary with the field, human approval, and the record. Until that comparison is done, we describe the design on its facts rather than calling it an industry first.

Candidate applications are other utilities such as gas and water, and work in regulated industries that requires human approval. The boundary—rules calculate, AI explains, people decide, the operator executes—and the validation method carry over as is; values such as thresholds and protection rules are reconfigured per engagement (Q31). This is a hypothesis to be confirmed in a real engagement.

**Evidence:** [reusable insights](#q31-what-is-reusable-and-distinctive-for-other-engagements), [production handling](../specs/001-loss-reduction/05-plan.md).

## 12. Operator roles and permissions (review screen)

Questions about the operator roles and permissions added to the review screen.

### Q44. Do different operators see different screens and approve different proposals?

**Yes. The review screen has seven roles, and each kind of proposal can be approved by exactly one role.** The roles are control room (outage dispatch), head-end operations (prepaid), field office (following the hand-off), energy audit (loss investigations), vigilance (theft suspicions), collections (payment reminders), and consumer protection (protection rules). They are Entra ID app roles, and one permission table decides which role sees which page and may approve which proposal.

The review screen and the proposal API use the same table, so the screen and the API never disagree. Once a role is chosen, the top bar lists only the pages that role may open.

**Evidence:** [permission table](../src/shared/roles.json), [review screen roles](../src/review/README.md), [design decision](../specs/001-loss-reduction/04-architecture-review.md) (D-86).

### Q45. What happens if someone outside the role tries to approve? Are the buttons just hidden?

**Not just hidden. The server checks every page view and every action against the permission table.** A page outside the role returns 403 even when its URL is opened directly. An attempt to approve a proposal outside the role is refused by the review screen and never reaches the proposal API. Even if it did, the proposal API checks again whether the role may approve that kind of proposal and refuses it: a two-layer check.

In the integration test, an approval outside the role returned 403 for all seven roles, and none of the refused requests reached the proposal API. Tampering with the role information to gain permissions is also refused.

**Evidence:** [permission checks](../src/review/ama17_review/access.py), [proposal API check](../src/propapi/ama17_propapi/service.py), [integration test record](../tests/integration/e2e/records/T-95-20261202-integration.md).

### Q46. Can you prove later who decided, and in which role?

**Yes. For every decision, the actual person, the role they acted as, the reason, and the time are kept in a record that cannot be altered.** The person comes from the Entra ID sign-in, not from values sent by the browser. The decision record on the review screen shows the role, such as "as Control room", and the same is kept in the Application Insights traces.

In the demo recording, the recorded role matched the approver role of the proposal type for all seven decisions. The record is protected by a Storage immutability policy and cannot be changed or deleted during the retention period (7 days and unlocked in the demo; the legal period and locked in production).

**Evidence:** [audit ledger](../src/propapi/ama17_propapi/ledger.py), [recording record](../tests/integration/e2e/records/T-96-20261202-video.md), [audit approach](../specs/001-loss-reduction/08-governance.md).

### Q47. In the demo one person switches between seven roles. Is that the same in production?

**No. In production each person holds one role.** The demo has only one operator account, so that account holds all seven roles and acts as one at a time with a demo-only switch. This is a recorded and accepted demo deviation, and the switch exists only in the demo environment's settings.

Even with the switch, only the roles in the token can be chosen, and the choice is checked on every request. With the switch disabled, as in production, a person holding two or more roles is refused and permissions are never combined. Separation of duties is enforced by the system, not left to operating discipline.

**Evidence:** [demo deviations and production handling](../.github/copilot-instructions.md) (separation of duties), [role switch](../src/review/README.md), [design decision](../specs/001-loss-reduction/04-architecture-review.md) (D-86).

### Q48. What do the roles that do not approve (field office, consumer protection) do?

**Each sees only what its work needs and supports the decision flow.** The field office follows, with timestamps, how an approved dispatch is handed over to the field system, received, and carried out. The screen never operates equipment.

Consumer protection reviews the rules that protect customers (days of notice before a disconnection, hours without disconnections, and so on) and can propose changes. The values do not change on the screen; the proposal is only kept in the unalterable record, and a value changes only after a reviewed and approved deployment. Energy audit can propose changes to the reconciliation rules in the same way.

**Evidence:** [review screen pages](../src/review/README.md), [rule change proposals](../src/propapi/README.md), [integration test record](../tests/integration/e2e/records/T-95-20261202-integration.md).

### Q49. Can the roles and permissions be adapted to a utility's organization? How are changes managed?

**Yes. Roles and permissions live in one table, so adapting them to an organization is a change in one place.** The table is versioned in the repository, and an approved deployment puts the same table into both the review screen and the proposal API. On load, the table is checked for inconsistencies (an unknown role, an approver that cannot see the page, and so on); if any is found, nothing is granted and the app stops.

Unit tests cover every combination of the seven roles with the pages and actions. Roles are assigned to people in Entra ID, with groups in production. A changed assignment takes effect only after the person signs in again, which operations must account for.

**Evidence:** [permission table](../src/shared/roles.json), [permission tests](../tests/unit/review/test_access.py), [role registration](../infra/scripts/postdeploy/3c-easyauth-app.ps1).

## 13. Data timeliness

### Q50. How quickly does data sent from the HES become a decision? Does it run in real time?

**Two speeds are used to fit the work: urgent events are handled in near real time, and daily decisions are made efficiently for a whole day at once.** Events such as outages and tampering are detected about two minutes after they arrive (115-123 seconds; target 5 minutes), and the agent's result reaches the operator as a proposal awaiting approval in about nine minutes (measured 535 seconds). The agent itself answers in seconds (median 2.4-5.6 seconds); most of the rest is the start-up time of the Fabric processing.

Loss reconciliation, theft suspicion and payment reminders are decided for all meters together once the day's data is complete. For 2,000 meters this takes 13.3-25.7 minutes, or about 0.4-0.8 seconds per meter. Most of the waiting is start-up time that does not depend on the number of meters, so the time per meter is expected to fall as the number of meters grows. Times at production scale are confirmed by load testing. Neither figure includes the time until the operator approves.

**Evidence:** [outage E2E record](../tests/integration/e2e/records/T-39-20261108-t39-S4.md), [measurements T-69, T-99](../specs/001-loss-reduction/06-tasks.md), [performance targets](../specs/001-loss-reduction/02-spec.md), [Q28](#q28-how-fast-is-it-and-what-happens-if-a-component-stops).

## 14. Private network and entry point protection

### Q51. How do the utility's (OT-side) operators reach the private network closed off with private endpoints, and how is name resolution handled?

**They connect through a standard hybrid setup in which the utility's on-premises DNS refers to Azure's private name resolution.** On the Azure side, private endpoint addresses are registered in 11 private DNS zones (such as `privatelink.azurewebsites.net`, `privatelink.vaultcore.azure.net` and `privatelink.blob.core.windows.net`) linked to the virtual network. In production, the utility's sites are connected to Azure with ExpressRoute or VPN, and the on-premises DNS uses conditional forwarders to send queries for those zones to the inbound endpoint of Azure DNS Private Resolver. Azure's resolver (168.63.129.16) can only be used from inside a virtual network, so the inbound endpoint is the bridge. The operator's device then resolves names such as the review screen to private addresses and uses them without going over the internet.

This does not change the boundary with the control (OT) network. Azure never connects to the utility side; the HES/MDMS only sends data to the APIM entry point and fetches approved proposals. Operators connect only from the business network to business screens such as the review screen. In the demo, the review screen is published with Entra ID plus IP restrictions so the presenter's device can use it (Q21).

**Evidence:** [private DNS zones](../infra/modules/private-dns.bicep), [network decisions](../specs/001-loss-reduction/04-architecture-review.md), [Private endpoint DNS integration (Microsoft Learn)](https://learn.microsoft.com/azure/private-link/private-endpoint-dns-integration), [Azure DNS Private Resolver (Microsoft Learn)](https://learn.microsoft.com/azure/dns/dns-private-resolver-overview).

### Q52. Why are WAF and DDoS Protection optional in the demo?

**The demo's entry point is an API used only by known senders (the utility's HES/MDMS), so defences suited to that are implemented in layers, and the budget goes to the business mechanism itself.** Unlike a website used by anyone, only the contracted sender's systems come to this entry point. APIM layers ① a source IP allow list, ② mutual TLS (client certificates), ③ subscription keys, ④ rate limiting (60 calls per minute), ⑤ a body size limit (1 MB), and ⑥ validation against the CIM XML schema, so requests that do not meet the conditions are stopped before they reach any backend service. All backend services are closed off with private endpoints, so the entry point is the only place reachable from the internet. Against volumetric attacks, the DDoS protection built into Azure's infrastructure works at no extra cost.

WAF mainly blocks generic attacks on web applications by pattern. This entry point is an API whose format is strictly defined by a schema and that accepts nothing else, so schema validation already provides much of the same effect. DDoS Network Protection costs USD 4.03 per hour at the South India list price (about USD 2,940 per month), about twice the monthly cost of the whole demo environment (about USD 1,460-1,510). In production, APIM Premium is placed in the virtual network and its public IP gets DDoS IP Protection (USD 0.27 per hour, about USD 200 per month) or DDoS Network Protection, with WAF in front where needed. The design lets these be added without changing the architecture, and they are included in the production cost estimate (Q32).

**Evidence:** [entry point policy](../infra/apim/policies/ingest-api.xml), [threat model (denial of service) and production extensions D-35](../specs/001-loss-reduction/04-architecture-review.md), [production cost and known gaps](../specs/001-loss-reduction/05-plan.md), [Azure DDoS Protection overview (Microsoft Learn)](https://learn.microsoft.com/azure/ddos-protection/ddos-protection-overview).

## 15. Questions for the presenter

Questions about the presenter's own experience and views. The presenter wrote the answers.

### Q53. Please briefly describe your role and background.

**I am in the Enterprise CSA role in CSU in Japan.** My role is to drive ACR and UCR for MACC accounts and Unified customers, centred on Azure. Before that, I was an Infra CSA.

### Q54. What motivated you to take on this theme (loss reduction and smart meter operations for power distribution)?

**I did not have the right to choose the theme myself.** It was assigned at random by the Azure Master Architect program team. If the selected theme had been in my area of expertise, another theme would have been drawn at random; that is how the theme came to me.

### Q55. What was the hardest design decision, and how did you make it?

**The hardest part was that the architecture had to be decided before we could move forward, while whether the expected business impact could be reached was unknowable without actually trying.** It is clear that building the system on Azure lets the work run rationally and efficiently. However, although targets such as the revenue recovery model for unpaid customers and shorter response times during outages are quantified, how far this system can meet those expectations only becomes visible after investing time and money in loading large volumes of data.

This time, we narrowed the scope and tested with 2,000 devices sending data every 15 minutes. Detection took about two minutes (target: five minutes) and daily decisions finished within 30 minutes, exceeding the performance targets and giving us confidence that the expected impact is within reach. The business impact figures themselves will be confirmed with real production data.

### Q56. If you could start over, what would you change?

**I would like to build a system that also anticipates use cases where the incoming data uses different formats or protocols (such as AMQP).** In addition, availability zones are not offered in South India, where the receiving side is placed, so a zone-redundant setup was not possible this time. I would also like to design a mechanism that takes this into account.

Furthermore, although the test environment has budget constraints, I would like to scale Fabric to F128 and deploy at a production-equivalent scale.

### Q57. Where did you draw the line between what you left to AI agents and what you decided yourself?

**Autonomous operation linked from IT to OT control systems, not only by AI agents, is drawn as a line that compliance does not allow. So the AI agents are not fully autonomous; they are treated as proposal-based agents whose output always goes through an operator's judgement and approval.** In addition, delegating detection decisions such as non-payment or theft to AI agents carries the risk of misjudgement. So decisions and rules are implemented as logic in code, and the AI agents are limited to explanations and guidance that work with the underlying data.

### Q58. How long did the development take, and where did you spend the most time?

**What took the most time was understanding, myself, the domain knowledge of prepaid smart meters, an area I had never worked in before.** There were many terms I was hearing for the first time, such as HES, MDMS and feeders, and building up my understanding of the OT environment that power utilities run, while using Cowork, took the most time.

The development itself took about two weeks. Including the work to build understanding, such as market research, organising the system requirements, selecting the architecture and defining the scope of the demo, it took about a month in total.

### Q59. How much of this design draws on insight from real customer engagements?

**I have not handled a customer engagement in this area myself, but I received advice from experienced experts, and that insight is built into how the specification was defined.** Mainly, compliance has parts that should be treated as global standards and parts that depend on each country's laws and regulations, and national laws are not consistent with one another. It also reflects the point that data flows in from OT in special formats.

### Q60. When you disagree with a customer, how do you build agreement?

**First, I listen carefully to what the customer wants and where they see problems or challenges.** Through those conversations I try to understand the issue from several angles: whether my explanation was insufficient and caused a misunderstanding, whether the customer saw something as a major flaw, or whether I was explaining to the wrong audience. Once the cause is clear, I either fill the gap in my explanation or offer an alternative that addresses the concern, and aim for agreement once we share the same premises.

### Q61. When explaining to both executives and engineers, what do you keep in mind?

**Basically, I build the conversation around what executives tend to care about.** Executives care about the market situation, the business benefits of taking this on, security considerations, the importance of governance, and the budget, headcount and skills needed to roll it out in their company, so I build the discussion around those.

Engineers, on the other hand, care about implementation difficulty, how to deploy into the existing environment, technical soundness, the rollout schedule, and maintainability such as observability and incident response. When explaining or answering questions on those topics, I switch to a technical talk for engineers.

### Q62. How do you handle a question you cannot answer?

**Basically, I say honestly, "I can't answer that right now, so I will take it back and get back to you."** I may also ask about the intent behind the question, to find out whether there are other points I should take back and answer as well.

### Q63. Of what you learned from this work, what would you most like to pass on to other architects?

**What I most want to pass on is this: even in a domain where you have no prior knowledge, if you are willing to build that knowledge with AI and you prepare three things, a detailed specification, an evaluation method and a model harness to follow, AI-driven development lets you produce the best possible deliverable in a short time.** In this work, the detailed specification was the demo environment's specification and design documents, the evaluation method was the rubric and the evaluation harness, and the model harness was the eight-step harness.

### Q64. How do you plan to share this work outside the company or with the community?

**In December 2026, I delivered a 90-minute session titled roughly "How to use AI-driven development in large-scale development" at a major Japanese IT services company.** More than 100 engineers attended, and I received appreciative feedback from the general manager. I also published it as a blog post on the Microsoft Tech Community.

### Q65. How would you like to develop this demo further?

**I plan to keep this demo environment ready to start at any time within a cost-free range, and use it as a test environment to which target solutions and services are added on when I have time or when a customer brings a request.** For example, I could integrate Azure SRE Agent, which is not used this time, so that AI detects system anomalies, analyses their causes, and proposes both temporary and root-cause fixes. SRE Agent is not treated as fully autonomous either; fixes are carried out only after a human decision. Its scope is operating the systems on the Azure (IT) side, and decisions that affect customers or OT keep going through human approval as before.

### Q66. As an architect, what kinds of customer challenges do you want to take on next?

**As an architect, I want to have more conversations with customers in domains where I have no prior knowledge, as in this work, and take on the challenge of broadening what I can do through those customers' challenges.**

## 16. Rollout on the utility side

### Q67. Does the power utility's OT environment need any changes?

**The IT-side system prepared here assumes that the HES sends CIM XML over mutual TLS, so the only work needed is to send data outbound only, from the existing egress of the HES or MDMS through the DMZ.** The existing OT is touched as little as possible and is kept behind a boundary with IT, which also makes the system easy to introduce. Approved proposals are also fetched outbound from the utility side, so no inbound connection from Azure to the utility needs to be opened.

**Evidence:** [ingest policy](../infra/apim/policies/ingest-api.xml), [mock-side fetch and results](../src/mock/ama17_mock/pull.py), [Q10](#q10-where-do-customer-and-payment-records-come-from-does-azure-fetch-them-from-the-field-system), [Q51](#q51-how-do-the-utilitys-ot-side-operators-reach-the-private-network-closed-off-with-private-endpoints-and-how-is-name-resolution-handled).
