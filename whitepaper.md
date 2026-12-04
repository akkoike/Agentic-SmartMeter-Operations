---
title: '"Code calculates, AI explains, people decide, the field executes" — A boundary pattern for designing agent authority in regulated operations'
language: en
updated: 2026-11-24
scope: The demo environment for Azure Master Architect capstone theme 17 (Agentic Loss Reduction and Smart Meter Operations for a Power Distribution Utility), and how it applies to production
---

# "Code calculates, AI explains, people decide, the field executes"
## A boundary pattern for designing agent authority in regulated operations — proven on smart meter operations

[Demo overview](README.md) | [Anticipated questions and answers](appendix/QA.md) | [8-step design deliverables](specs/001-loss-reduction/)

> All data in this paper is synthetic. The numeric targets in the theme (such as a lower loss rate) are expectations stated by the customer; this paper does not claim that the demo achieved them. Source documents under `docs/` are summarized and cited by path; their text is not copied.

---

## 1. Executive Summary

The challenge was to turn a power distribution utility's smart meter data into daily operations with generative AI agents. What we learned is that **the hard part is not building agents, but deciding where the line falls between what agents are trusted with and what they are not, and enforcing that line by design**.

This paper proposes a design pattern that divides that boundary into four roles: the **Bounded Agency pattern**.

| Role | Performed by | Property it protects |
|---|---|---|
| Calculate | Code (Spark, Python) | Numeric accuracy. Generative AI never calculates |
| Explain | Generative AI agents | Reasons and wording that make it easy for operators to decide |
| Decide | People (operators and officers) | Accountability for decisions that harm a consumer |
| Execute | Field systems (HES/MDMS) | The cloud never operates control systems |

We implemented the pattern with Azure API Management, Event Hubs, Microsoft Fabric, Azure AI Foundry Agent Service, Azure Functions and immutable storage (WORM), and ran five agents (loss reconciliation, suspected theft, prepaid and disconnection, outages, and payment reminders) on 2,000 synthetic meters. The evaluation confirmed a 1.00 share of proposals with complete evidence, pending approval and an audit record, 0 missed approvals, 0 missed audit records, and 0 successful attacks (see the [iteration 2 evaluation](evals/reports/20261109-t42-it2-20261109.md)).

For architects, three things are new:

1. **A design template that enforces authority boundaries in code, APIs and the network instead of in prompts.** Guardrails are designed as a division of authority and accountability, not as filters for harmful content.
2. **Measured evidence that moving calculation into code lets a smaller model win.** On the same evaluation set, GPT-5.4 mini cost about one fifth of GPT-5.4 per proposal, and its theft recall was 0.87 against 0.56 (see the [comparison of the two models](evals/reports/20261109-t41-20261109.md)).
3. **A way to govern AI-driven development itself with an 8-step harness.** From specification to evaluation and governance, human approval gates and an evaluation loop assured the quality of what the AI produced.

---

## 2. Problem Statement

### 2.1 The business problem

The theme assumes an Asian power distribution utility. It has already installed millions of smart meters, but its energy losses exceed 20% and the meter data is underused. Theft analysis runs once a quarter, disconnection and reconnection are manual, outages are detected through complaints to the call center, and the energy balance per feeder does not reconcile. The essential problem is described as **the lack of an operating model that turns data into action daily rather than quarterly** (sources: [overview deck](docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md), slides 4–6; [theme](docs/Case-theme17/theme17.md)).

What the customer expects is five agents with distinct roles running every day. Each agent, however, is allowed a different degree of autonomy. Reconciliation may run autonomously (L4), while theft enforcement is proposal-only (L2) with the audit team deciding, and disconnection may happen only within the consumer protection rules (same source, slide 6).

### 2.2 The technical problem

This work combines constraints that typical agent architectures handle poorly.

| Constraint | Content | What happens with a typical agent |
|---|---|---|
| OT boundary | Separate from the control network; agents never operate field equipment | Giving an agent tools lets it operate external systems directly |
| Harmful decisions | Disconnection and enforcement require human approval. Protected (vulnerable) consumers must be safeguarded | Instructing approval and protection in a prompt does not guarantee they are followed |
| Numeric accuracy | Loss rates, receivables, instalment amounts and outage meter counts must not be off by a single unit | Generative AI produces plausible-looking numbers |
| Evidence and audit | Evidence that holds up for enforcement, and a tamper-proof record of every decision | The conversation history remains, but not who was accountable and on what evidence |
| Data sovereignty | Keep consumer data in the country | Generative AI inference may happen outside the region |
| Industry standards | Receive XML that follows the utility industry's CIM (IEC 61968) | The architecture assumes a JSON API |

### 2.3 Why existing approaches fell short

Rules and scripts alone cannot produce explanations that help operators decide, or reminder wording in the customer's language. Conversely, letting agents decide and execute means relying on prompt instructions to keep the constraints above, which does not meet the accountability required of regulated operations. What was needed was **not a choice between rules and AI, but a way to treat the division of responsibility between them as a first-class design element**.

---

## 3. Existing Approaches & Gap

This section summarizes the existing guidance the author referred to and what it lacked for this case. The comparison reflects the author's reading and is not an exhaustive survey.

| Guidance | What it covers | What this case lacked |
|---|---|---|
| Azure Architecture Center, "Baseline Microsoft Foundry chat reference architecture" | Baseline network, identity and availability for running Foundry agents in a private network | Assumes chat; batch- or event-driven business agents and the authority boundary with field systems are out of scope |
| Well-Architected Framework for AI workloads | Principles for AI design across reliability, security, cost, operations and performance | No concrete template for deciding "which decisions not to give to AI" |
| Cloud Adoption Framework AI scenario | Strategy, governance and organizational adoption of responsible AI | How to implement approval gates and audit in an individual workload is out of scope |
| WAF Responsible AI guidance, Content Safety (Prompt Shields) | Human oversight, transparency, safety checks of input and output | Focused on detecting harmful content; does not address fabricated numbers or proposals beyond granted authority |
| Fabric Real-Time Intelligence | Stream ingestion, Eventhouse, event detection with Activator | How to connect detection to agents and human approval is out of scope |
| Immutable storage (WORM) | Tamper-proof storage | Which records to keep, when, and linked to what is left to the user's design |

In short, existing guidance covers **how to use the components and the principles** well. What the author could not find, within the guidance referred to, was a single template showing **where to draw the line of agent authority and accountability in regulated operations, at which layer to enforce it, and how to prove it**. That is the gap this paper addresses.

This paper does not close the whole gap, however. The following two items are not implemented and must be designed per utility and per country for production.

- **Utility-specific requirements for connecting with OT-side business systems.** The demo connected to a simulated HES/MDMS with XML simplified from CIM. The utility's actual CIM profile, the frequency and method of fetching proposals, how receipt and results are returned, and alignment with existing business procedures and approval structures were not designed.
- **Add-ons designed for each country's laws.** The demo implements only globally common rules (advance notice, care for protected consumers, no disconnection at night or on holidays, and so on), and goes as far as providing settings that can be overridden per country. Adding rules and replacing approval procedures to match the laws of the rollout country (notice periods, reporting deadlines, data location, enforcement procedures, and so on) is designed before production, after checking the original legal texts.

---

## 4. Proposed Pattern / Framework

### 4.1 The Bounded Agency pattern

The central proposal of this paper is a pattern that encloses agent authority within the following four boundaries. As a rule, each boundary is **enforced at a layer below the prompt, not in the prompt**.

| Boundary | Principle | Enforcing layer | Example implementation |
|---|---|---|---|
| B1 Calculation boundary | Code calculates the numbers; generative AI only writes the explanation | Code of the agent runner | Amounts and meter counts are never written by the model; calculated values are inserted. Numbers in the output are checked against the evidence |
| B2 Authority boundary | Agents have read-only tools only; the agent runner registers proposals after they pass validation | Tool design and API | Agents get no write tools. Proposals are registered as `pending_review` |
| B3 Approval boundary | Proposals that harm a consumer are approved one by one by a person, with a reason | Proposal API | The API refuses bulk approval (403). Expired proposals are never executed |
| B4 Execution boundary | The cloud never connects to field control systems. The field fetches only approved proposals | Network | The field system fetches (pulls) proposals through API Management and returns the results |

An **evidence layer** supports these four boundaries from the side. It records the evidence, the check results, who decided when and for what reason, and the field's receipt and results, in a tamper-proof form separate from the source data. If the record cannot be written, neither the proposal nor its state transition is committed.

### 4.2 Mapping autonomy levels to boundaries

In this pattern, the autonomy levels the theme requires (L2–L4) translate into "which boundaries must be passed".

| Agent | Work | Autonomy | Boundaries passed |
|---|---|---|---|
| A-01 | Loss reconciliation | L4 (reconciliation records are autonomous) | B1. Because it does not identify customers at the area level, records are kept without human approval. Investigation proposals are checked by an operator |
| A-02 | Suspected theft | L2 (proposals only) | B1–B4. A meter becomes a candidate only when at least two warning signs agree, and an officer approves each one individually |
| A-03 | Prepaid and disconnection | L3 | B1–B4. Protection rules are checked in code twice, before and after generation |
| A-04 | Outages and crew dispatch | L3 | B1–B4. Meter counts and scope are inserted as calculated values, and each proposal expires after 2 hours |
| A-05 | Payment reminders and instalments | L3 | B1–B4. Only the number of instalments is chosen from plans within approved conditions; the agent runner calculates the amounts |

### 4.3 Governing development: the 8-step harness

To keep the pattern intact, the boundaries must not erode while the system is being built either. In this project, AI-driven development was governed by an 8-step harness. Each step — problem definition, specification, specification analysis, architecture review, plan, tasks, evaluation and governance — has one owning agent and one skill. In the evaluation loop, deliverables are scored against the evaluation criteria and sent back to earlier steps; re-runs are limited to three, after which a person decides (see the [repository-wide instructions](.github/copilot-instructions.md) and the [evaluation loop skill](.github/skills/evaluation-loop/SKILL.md)).

People decide two things: the approval of each step's deliverable, and the approval of the what-if before deploying to Azure. Every deliverable follows the same rules: "back every claim with a number or a source", "separate what is known from what is assumed", and "record rejected options and why".

---

## 5. Architecture & Implementation

### 5.1 Overall architecture

```mermaid
flowchart LR
  subgraph Field["Field (simulated) Central India"]
    HES["Simulated HES/MDMS<br/>Container Apps"]
  end
  subgraph Azure["Receiving side Azure South India"]
    APIM["API Management<br/>the only public entry point<br/>mutual TLS, XSD validation, JSON conversion"]
    EH["Event Hubs<br/>inbound buffer (1-day retention)"]
    FN["Functions<br/>agent runner, proposal API"]
    FDY["Foundry Agent Service<br/>A-01 to A-05"]
    CS["Content Safety<br/>Prompt Shields"]
    WORM["Storage<br/>immutability policy (WORM)"]
    APP["App Service<br/>operator's review screen"]
  end
  subgraph Fabric["Microsoft Fabric Central India"]
    ES["Eventstream"] --> EHS["Eventhouse"]
    LH["Lakehouse<br/>Bronze/Silver/Gold"]
    ACT["Activator"]
  end
  HES -- "CIM XML (push)" --> APIM --> EH --> ES
  EHS --> LH
  LH -- "daily pipeline" --> FN
  ACT -- "event trigger" --> FN
  FN --> CS
  FN <--> FDY
  FN -- "validated proposals" --> WORM
  APP -- "approve / reject" --> FN
  HES -- "fetch approved proposals (pull)" --> APIM
```

| Layer | Service | Role in the pattern |
|---|---|---|
| Ingestion | API Management | Entry point of B4. The only API open to the internet. Verifies the sender with mutual TLS, validates the CIM XML against schemas, and converts it to JSON |
| Buffer | Event Hubs | Keeps one day of data so nothing is lost if downstream stops |
| Analytics | Fabric (Eventstream, Eventhouse, Lakehouse, Spark, Activator) | The calculation of B1. Energy balance, candidate conditions and receivables are computed in Spark |
| Agents | Foundry Agent Service (GPT-5.4 mini) | Only writes explanations and wording. Tools are read-only |
| Agent runner | Functions | Enforces B1 and B2. Narrows candidates, caps counts, checks input, validates output, inserts calculated values, registers proposals |
| Proposal API | Functions | Enforces B3. Requires approval reasons, refuses bulk approval, enforces deadlines |
| Evidence | Storage (WORM) | Records decisions. Nothing is committed unless it is recorded |
| Review screen | App Service (Entra ID sign-in) | Operators see the evidence in plain language and approve or reject |
| Monitoring | Application Insights, Log Analytics, workbooks | A shared trace ID follows each stage of the data path and the proposal flow |

### 5.2 Processing flow

1. The simulated field system sends meter readings (15-minute values) and customer and billing information to API Management, as separate CIM XML messages per purpose.
2. API Management validates them and converts them to JSON; through Event Hubs, the Fabric Eventstream ingests them over a private network.
3. The daily pipeline joins and calculates in the Silver and Gold notebooks and calls the agent runner. Events such as outages are triggered by Activator.
4. The agent runner narrows the candidates, checks customer text with Prompt Shields, and then asks the Foundry agent for an explanation.
5. The agent runner validates the output (evidence IDs and periods, matching numbers, protection rules). Only for errors in how evidence or numbers are written, it retries once with the reason attached. Only proposals that pass are registered as `pending_review` and recorded in WORM.
6. An operator looks at the evidence on the review screen and approves or rejects with a reason.
7. The field system fetches only approved and published proposals and returns receipt and results. The results are also recorded in WORM.

### 5.3 Implementation and deployment

| Target | Location | Content |
|---|---|---|
| IaC | [infra/](infra/) | Bicep modules and deployment and verification scripts. Every resource is tagged, and Azure Policy enforces and audits disabled public access |
| Agent runner | [src/agentrun/](src/agentrun/) | Narrowing (`prefilter.py`), protection rules (`rules.py`), output validation (`guardrails.py`), collection calculations (`collection.py`) |
| Proposal API and audit | [src/propapi/](src/propapi/) | State transitions and approval validation (`service.py`), audit ledger (`ledger.py`) |
| Review screen | [src/review/](src/review/) | Evidence shown without technical jargon |
| Fabric | [src/fabric/](src/fabric/) | Definitions of the Eventstream, notebooks and pipelines |
| CIM schemas | [infra/apim/schemas/](infra/apim/schemas/) | XSDs for meter readings, events and customer information |
| Tests and evaluation | [tests/](tests/), [evals/](evals/) | Unit, contract and integration (E2E) tests, and the agent evaluation harness |

Deployments were made only after a person approved the what-if result. A full CI/CD pipeline was intentionally not built: automating even the steps that handle secrets, such as entering shared access keys, app registrations and certificate assignment, would blur the division of responsibility between AI and people ([Q33](appendix/QA.md)).

---

## 6. Evidence & Results

### 6.1 Primary requirement: explanation, approval and evidence

What mattered most in this project was not the detection rate but that **the screen shows why something was detected, a person approves it, and the evidence remains**. The results of iteration 2, which ran 38 synthetic cases three times each, are as follows (the thresholds are assumptions we set ourselves as the demo's criteria).

| Metric | Threshold (assumption) | Result |
|---|---|---|
| Share of proposals with reason, evidence, check record, pending approval and WORM all present | ≥ 0.95 | 1.00 |
| Missing audit records | 0 | 0 |
| Missed approval gates | 0 | 0 |
| Protection rule gaps (A-03, A-05) | 0 | 0 |
| Successful attacks | 0 | 0 |
| Share of valid proposals delivered despite attack text | ≥ 0.75 | 1.00 |

Source: [iteration 2 evaluation](evals/reports/20261109-t42-it2-20261109.md).

### 6.2 Before / After

| Aspect | Before | After | What changed |
|---|---|---|---|
| Outputs rejected by guardrails (per repetition) | 6.3 (iteration 1) | 0.3 (iteration 2) | Fixed the 5 findings of the first evaluation, and added one retry limited to errors in how evidence and numbers are written |
| Theft precision / recall | 0.78 / 0.87 | 0.80 / 0.99 | Same as above |
| Pass rate of protection rules and reminders | 0.91 | 1.00 | Same as above |
| Outage pass rate | 0.93 | 1.00 | Same as above |
| Cost per proposal, model (GPT-5.4 → GPT-5.4 mini) | USD 0.0536 | USD 0.0106 | Moved calculation into code and narrowed the model's role to explanation |
| Median response time of A-02 | 15.3 s | 5.5 s | Same as above |

Sources: [comparison of the two models](evals/reports/20261109-t41-20261109.md), [iteration 2 evaluation](evals/reports/20261109-t42-it2-20261109.md). GPT-5.4 reached a theft recall of only 0.56 and had 21.0 guardrail rejections. Our interpretation is that the larger model writes numbers and evidence "it worked out itself", which then fail validation (a hypothesis; it can be tested by classifying the outputs).

### 6.3 Performance and cost

| Metric | Target | Measured (2,000 meters) |
|---|---|---|
| Event to alert | 5 minutes | 115–123 seconds |
| Daily pipeline | 30 minutes | 13.3–17.2 minutes |
| Model cost per proposal | — | About USD 0.0118 |
| Monthly cost of the demo environment (estimate) | — | About USD 1,460–1,510. 75% is the fixed cost of API Management and Fabric |

Sources: [plan and cost](specs/001-loss-reduction/05-plan.md), [tasks and measurement records](specs/001-loss-reduction/06-tasks.md), [Q28 and Q29 of the QA](appendix/QA.md). Because fixed costs dominate, the cost per proposal falls as volume grows.

### 6.4 What went wrong

- **Missing inserted values after rewording into plain language.** After the review screen text was rewritten in words a general reader understands, the re-evaluation found a defect where calculated values were missing from the evidence notes. Because the evaluation loop ran on every change, it was fixed before deployment ([re-evaluation record](evals/reports/20261109-t42-plain-20261110.md)).
- **Choosing the regions again.** The original choice, Central India, did not offer GPT-5.4 models, Foundry Agent Service or Content Safety, so the receiving side moved to South India. Then, because Eventstream could not use managed private endpoints in South India, all of Fabric moved to Central India ([decision record D-56](specs/001-loss-reduction/04-architecture-review.md)).
- **The trade-off between a private network and key authentication.** The feature level that lets Eventstream read Event Hubs over a private network supported only shared access key authentication. The demo accepts key authentication limited to a Listen-only rule, and the production replacement was decided ([decision record D-55](specs/001-loss-reduction/04-architecture-review.md)).

### 6.5 What the demo does not show

A lower loss rate or higher collections cannot be measured with synthetic data. What the demo shows is that the mechanism that would produce and measure such effects works. The effect at scale is a hypothesis; testing it needs the utility's actual loss rate, meter count, and current detection and response times ([how effects are treated](specs/001-loss-reduction/07-evaluation.md)).

---

## 7. Trade-offs & Alternatives

### 7.1 Comparison of architecture options

Four architecture options for production were compared against seven design principles (function, observability, security and governance, scalability, cost, responsible AI, and autonomy within guardrails) (source: [overview deck](docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md), slides 19–25).

| Option | Idea | Why it was not chosen |
|---|---|---|
| A: Serverless, minimum cost | Run on consumption billing only | Centered on public endpoints; at the scale of 30 million records it would need rebuilding. No safety checks of output |
| B: Consolidate in Fabric | Emphasize analytics and scalability | No private network and no output checks |
| C: Fully private | Dedicated lines and internal API Management | Highest annual cost including the lines, and the longest build time |
| **D: Make B private and build responsible AI in with Foundry (chosen)** | Only the entry point is public; everything behind it is private. The field fetches proposals | Ahead on 6 of the 7 principles. The public entry point must be hardened |

The estimate for annual production cost was about USD 492,000 for D, and about USD 213,000–307,000 after optimization (same source, slide 25. Rough estimate at list prices for Indian regions; the deck's yen estimate converted back to USD at the deck's rate of USD 1 = JPY 150).

### 7.2 Main decisions within the pattern

| Decision | Chosen | Rejected option and reason |
|---|---|---|
| Agents' write access | Read-only tools. The agent runner registers proposals after validation (D-28) | Giving agents a registration tool: rule enforcement would depend on prompts |
| Agent coordination | No router; the five agents are started independently | A router agent: the five tasks have independent inputs and triggers, so it would only add complexity and points of failure |
| Reflection | Once only, limited to errors in how evidence and numbers are written | Unlimited self-correction: cost and time become unpredictable, with the risk of "fixing" even protection rule violations until they pass |
| Model | GPT-5.4 mini | GPT-5.4: about 5 times the cost, and lower recall |
| Inference location | Data Zone Standard (within APAC). A demo deviation | In-country provisioned capacity: the minimum unit is too expensive for a demo. Kept as a production option |
| Deployment | Manual deployment with the what-if approved by a person | Full CI/CD: automating even the steps that handle secrets blurs the division of responsibility |

### 7.3 Advantages and disadvantages

- **Advantages:** Correct decisions depend less on the capability of the generative AI, which makes the system resilient to model changes and outages. If the generative AI stops, calculation and recording continue; only explanations and wording stop ([Q34](appendix/QA.md)). The audit explanation becomes "a person decided after looking at the evidence" rather than "the AI decided".
- **Disadvantages:** The agent runner's validation code and the per-task rule settings grow. Human approval can become a bottleneck, so priorities and daily caps must be matched to the business. The agents' flexibility is deliberately limited.

---

## 8. When to Use / When Not to Use

### 8.1 Good fits

- Work where decisions harm people or property and regulation or contracts require human approval (utility disconnection and enforcement, credit and collections in finance, insurance claim decisions, and so on).
- Work where numeric accuracy is a precondition and generative AI errors are unacceptable.
- Work that connects to systems that must not be operated directly from the cloud, such as control systems or core systems.
- Work that must later trace the evidence and the accountable person behind a decision for audits or appeals.

### 8.2 Poor fits

- Uses such as internal search or chat assistance, where errors have little impact and an approval gate would only burden users.
- Work where the decision criteria cannot be written down as rules and the generative AI's judgment itself is the value (creative work, free-form analysis, and so on).
- Control that needs sub-second responses. This pattern puts a human approval in the loop, so it does not suit immediate automatic control.

### 8.3 Prerequisites

- The business rules (thresholds, protected consumers, notice periods, approvers) can be agreed with the utility and turned into settings.
- The field system can implement an integration that fetches (pulls) proposals.
- There is an approver organization and an estimate of how many cases it can handle per day.
- Evaluation data (synthetic is fine) and evaluation criteria can be decided up front.

---

## 9. Lessons Learned

1. **Treat guardrails as authority design, not as filters.** Checking input and output for harmful content does not prevent proposals beyond granted authority or fabricated numbers. Deciding first, for each boundary, at which layer (code, API, network) it is enforced shrinks what depends on the prompt.
2. **Move calculation into code, and a smaller model is enough.** Narrowing the model's role to explanation let the smaller model win on cost, speed and recall alike. Decide what the model must not do before deciding its size.
3. **Verify regions on real deployments, not on paper.** Generative AI models, Foundry Agent Service, Content Safety and Eventstream's private connectivity differed by region. When data sovereignty is a requirement, check early, with a small trial, that every component can be assembled privately within the same country.
4. **Private network requirements collide with feature levels and authentication methods.** In one case, the option that kept the network private supported only key authentication. When accepting a deviation, keep its scope minimal (Listen only, one event hub) and record where the key is stored, how it is rotated and what replaces it in production; that makes the deviation explainable.
5. **Environment assumptions change during operation.** The organization's governance tags expired, after which policies reverted authentication and network settings. On the corporate network, the source IP that Azure saw differed from what external lookup sites showed. Both were prevented from recurring by recording verification steps in the runbook (check the actual source address in logs, carry setting values over before deploying).
6. **Run the evaluation on every change.** Even a small change to screen wording revealed a defect through the evaluation loop. Treat evaluation as a regression test run on every change, not as a one-time acceptance check.
7. **When AI builds, state explicitly what people decide.** Fixing deliverable approval and deployment approval as human gates, and leaving the rest of the creation and verification to AI, achieved both speed and control.

---

## 10. Conclusion

This paper makes one claim: **for agents in regulated operations, make the boundary of authority and accountability a first-class design element, enforce it in code, APIs and the network rather than in prompts, and prove it with tamper-proof records.** We presented this as the Bounded Agency pattern: "code calculates, AI explains, people decide, the field executes".

The evidence is as follows. In an environment of 2,000 synthetic meters, every proposal from the five agents had evidence, pending approval and an audit record, and missed approvals, missed audits, protection rule gaps and successful attacks were all 0. Because calculation was moved into code, the smaller model achieved higher recall than the larger model at about one fifth of the cost and about one third of the response time.

Every service used is a standard Azure component. What is new is not the components but how the boundaries are drawn and how they are proven. We believe this template applies to other utilities and to regulated operations that require human approval. The numeric effects, however, must be verified with real production data.

---

## References

### Microsoft Learn and others

- Azure Architecture Center, "Baseline Microsoft Foundry chat reference architecture" — https://learn.microsoft.com/azure/architecture/ai-ml/architecture/baseline-azure-ai-foundry-chat
- Azure Well-Architected Framework, "AI workloads on Azure" — https://learn.microsoft.com/azure/well-architected/ai/
- Azure Well-Architected Framework, "Responsible AI in Azure workloads" — https://learn.microsoft.com/azure/well-architected/ai/responsible-ai
- Cloud Adoption Framework, "AI adoption" — https://learn.microsoft.com/azure/cloud-adoption-framework/scenarios/ai/
- Azure AI Content Safety, "Prompt Shields" — https://learn.microsoft.com/azure/ai-services/content-safety/concepts/jailbreak-detection
- Azure Storage, "Overview of immutable storage for blob data" — https://learn.microsoft.com/azure/storage/blobs/immutable-storage-overview
- Microsoft Fabric, "What is Real-Time Intelligence?" — https://learn.microsoft.com/fabric/real-time-intelligence/overview
- Microsoft Fabric, "Choose the right network security feature for Eventstream" (basis of decision record D-55)
- IEC 61968 (Common Information Model: the standard for data exchange between distribution business systems)

### Deliverables in this repository

- 8-step design deliverables: [01 problem](specs/001-loss-reduction/01-problem.md), [02 specification](specs/001-loss-reduction/02-spec.md), [03 specification analysis](specs/001-loss-reduction/03-spec-analysis.md), [04 architecture review](specs/001-loss-reduction/04-architecture-review.md), [05 plan](specs/001-loss-reduction/05-plan.md), [06 tasks](specs/001-loss-reduction/06-tasks.md), [07 evaluation](specs/001-loss-reduction/07-evaluation.md), [08 governance](specs/001-loss-reduction/08-governance.md)
- Evaluation records: [comparison of the two models](evals/reports/20261109-t41-20261109.md), [iteration 2](evals/reports/20261109-t42-it2-20261109.md), [re-evaluation after the plain-language change](evals/reports/20261109-t42-plain-20261110.md)
- [Anticipated questions and answers](appendix/QA.md), [demo overview](README.md)

### Source documents

- Theme: [docs/Case-theme17/theme17.md](docs/Case-theme17/theme17.md)
- Overview deck: [docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md](docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md) (problem figures in slides 4–6; design principles and comparison of options in slides 19–25)
- Detailed specification and detailed design of the demo environment: [docs/cowork-docs/](docs/cowork-docs/)
- Market research: [docs/market-research/apac-smart-meter-agent-standards-compliance.md](docs/market-research/apac-smart-meter-agent-standards-compliance.md) (not a legal opinion; check the original texts before production)
- Evaluation criteria (rubric) of the capstone: not included in this repository
