# Loss Reduction with Smart Meter Operations Agents

> AGENTIC SMARTMETER DEMO | ENERGY & UTILITIES
> Problem analysis for an Asian power distribution utility (30 million customers) and a proposed demo configuration using Azure / GitHub Copilot
> October 2026 · Akira Koike | Sr Cloud Solution Architect, Japan CS Data and AI

This document is a Markdown transcription of the original PowerPoint overview deck (.pptx with a Japanese file name, 28 slides). "Slide N" in the headings corresponds to the page number of the deck. Figures have been replaced with text and tables, or with Mermaid diagrams.

---

## Contents

- [Agenda (Slide 2)](#slide-2-agenda)
- [I. Organizing the Theme (Slides 3–6)](#slide-3-i-organizing-the-theme)
- [II. APAC Market Research (Slides 7–13)](#slide-7-ii-apac-market-research)
- [III. Organizing Requirements for System Implementation (Slides 14–19)](#slide-14-iii-organizing-requirements-for-system-implementation)
- [IV. Proposed System Architecture for the Production Environment (Slides 20–25)](#slide-20-iv-proposed-system-architecture-for-the-production-environment)
- [V. Demo Environment for a Small Start (Slides 26–28)](#slide-26-v-demo-environment-for-a-small-start)

---

## Slide 2: Agenda

**Organize the theme, then present a proposed demo configuration**

Organize the challenges and requirements of the case, summarize the requirements for system implementation based on APAC market research, and explain the proposed architecture and the reasons for its selection.

| I. Organizing the Theme | II. APAC Market Research | III. Requirements / IV. Proposed System Architecture |
|---|---|---|
| **01 Current state and challenges**<br>The meters are installed, but they are not yet creating value | **Real-world examples of prepaid smart meters**<br>① India, ② Australia, ③ Singapore, ④ South Korea | **04 Scope of the system**<br>Place an operations layer on top of the existing OT and HES |
| **02 Desired state**<br>Reduce losses by 5 points with agents that run every day | **Use case in Japan**<br>⑤ There is neither a need nor demand for prepaid meters | **05 Recommended architecture**<br>Reproduce the same agent operations with in-country private networking and OT separation |
| **03 System requirements to address**<br>Safely govern 5 agents with different levels of autonomy | **Compliance and regulations**<br>⑥ Align the data layer with global standards, and layer regulations on a per-country basis | **06 Reasons for the architecture choice**<br>Worked backward from the requirements and selected services that can be completed in-country |

Research method: Microsoft Cowork + GitHub Copilot CLI /research

---

## Slide 3: I. Organizing the Theme

01 Current state and challenges / 02 Desired state / 03 System requirements to address

---

## Slide 4: The meters are installed, but they are not yet creating value

*01 | Current state and challenges*

**Millions of prepaid smart meters have been installed, but they have led neither to loss reduction nor to more efficient operations**

| Indicator | Description |
|---|---|
| **Over 20%** | Losses of supplied power (technical + commercial) |
| **30 million** | Customers (electricity contracts) |
| **Millions of units** | Installed meters: almost unused |

### Breakdown of losses

| Category | Description |
|---|---|
| Technical losses | Electricity lost as heat in power lines and transformers. A certain amount is physically unavoidable |
| Commercial losses ― main target for reduction | Electricity theft, meter tampering, billing omissions, and non-payment. Because they are caused by people, countermeasures can reduce them |

### Bottlenecks in field operations

| Disconnection and reconnection | Theft analysis | Outage response | Revenue reconciliation |
|---|---|---|---|
| Disconnecting and reconnecting supply is done manually | Analysis is done only once a quarter | Complaints flood the call center | Energy balances do not reconcile at the feeder level |

> **The essential problem**: The utility lacks an operating mechanism that turns data into action "every day" instead of every quarter

Assumptions: Data is kept on in-country sovereign infrastructure, OT is separated, and only anonymized metrics leave the country

Source: Agentic SmartMeter Demo case "Agentic Loss Reduction and Smart-Meter Operations for an Asian Power Utility" (case-study.md)

---

## Slide 5: Reduce losses by 5 points with agents that run every day

*02 | Desired state*

**Turn meter data into action daily, and recover the capital investment already made within one year**

| −5 points | +8 points | 1/3 shorter | $180–250M |
|---|---|---|---|
| Loss rate (from over 20% today to the 15% range, in 24 months) | Collection efficiency (compared with today) | Outage restoration time (compared with today) | Expected annual recovered revenue |

### Five roles expected of the agents

| No | Role | Description |
|---|---|---|
| 01 | Energy balance | Reconcile from feeder to meter every day |
| 02 | Theft and tampering detection | Detect indicators and create enforcement cases |
| 03 | Prepaid operations | Disconnect and reconnect within consumer protection rules |
| 04 | Outage detection and dispatch | Detect outages from meter signals and dispatch work crews |
| 05 | Revenue collection | Send reminders and propose installment plans in the local language by customer segment |

### Humans hold the decisions (Human-in-the-loop)
- Enforcement and disconnection are approved by an officer according to the rules
- The control room retains final authority over the power grid
- Notice periods and protection of vulnerable people are always applied

### Why now, and the investment decision
- Mass deployment was completed in 2024–26, but losses continue
- Recover the investment within one year to make use of existing equipment
- Sponsor: Managing Director

Source: Agentic SmartMeter Demo case "Agentic Loss Reduction and Smart-Meter Operations for an Asian Power Utility" (case-study.md)

---

## Slide 6: Safely govern 5 agents with different levels of autonomy

*03 | System requirements to address*

**Define functional requirements per agent and non-functional requirements across all agents (derived from the case description; details need to be confirmed)**

### Functional requirements (per agent)

| Agent | Work handled (functional requirements) | Autonomy | Human involvement |
|---|---|---|---|
| Energy accounting | Automatically reconcile energy at the feeder, transformer, and meter levels every day | L4 | Review exceptions only |
| Theft pattern | Detect tampering indicators and create enforcement cases with evidence | L2 | Audit team decides |
| Prepaid operations | Balance alerts, and disconnection and reconnection according to the rules | L3 | Execute within consumer protection |
| Outage and dispatch | Detect outages from meter events and dispatch work crews | L3 | Control room supervises |
| Revenue collection | Send reminders and propose installment plans in the local language by customer segment | L3 | Within approved terms |

Autonomy: L2 = proposals only; L3 = executes within rules, supervised by humans; L4 = autonomous execution

### Non-functional and cross-cutting requirements

| Requirement | Description |
|---|---|
| Data sovereignty and residency | Kept in-country; only anonymized metrics leave the country |
| OT security boundary | Separated from the control system network, least privilege |
| Consumer protection | Notice periods, protection of vulnerable people |
| Privacy | Access control and masking of consumption data |
| Evidence and audit | Evidence standards that hold up in enforcement, and records of all decisions |
| Integration and evaluation | Integration with the head-end and billing systems, continuous evaluation of accuracy |

Source: Agentic SmartMeter Demo case "Agentic Loss Reduction and Smart-Meter Operations for an Asian Power Utility" (case-study.md)

---

## Slide 7: II. APAC Market Research

Prepaid examples (India, Australia, Singapore, South Korea) / Japan / Compliance and regulations

---

## Slide 8: India: Even at large scale, prepaid is not mandatory; users choose

*II | APAC Market Research ① Prepaid example (India)*

**Smart meter installation is a national program. Users can choose between prepaid and postpaid**

| 203 million units | 72.4 million units | 21.9%→15.0% | Optional |
|---|---|---|---|
| Smart meters sanctioned under RDSS | Installed nationwide (as of end of June 2026) | Nationwide AT&C losses (FY2021→FY2025) | Users choose between prepaid and postpaid |

### The national program (RDSS) and adoption measures
- A pillar of distribution reform that started in 2021 with a deadline of March 2028
- Prepayment improves collection rates and reduces receivables
- Tariff discounts for those who choose prepaid, an app, small top-ups, low-balance notifications, and emergency credit
- Results in states such as Bihar; AI used to detect electricity theft

### Clarifying that prepaid is optional (2026)
- On April 1, the Central Electricity Authority amended its notification and removed the prepaid mandate
- The Minister of Power stated in Parliament that "users can choose between prepaid and postpaid"
- Prepaid is positioned as something users choose because of benefits such as discounts

### What happened under compulsion (Uttar Pradesh)
- Protests spread over switching without consent, higher bills, and sudden disconnections
- The state switched all meters back to postpaid
- On the other hand, some users want to keep prepaid because of the discount
- Not being able to choose creates dissatisfaction in either direction

> **National policy is smart meter deployment. Prepaid is not mandatory; it is the user's choice**
> This is the example closest to the country in the case. The prepaid operations agent must record the user's choice and consent, give advance notice, obtain officer approval, and explain the basis of charges

Source: Ministry of Power (India) answer in Parliament (July 27, 2026), PIB (February 2 and March 30, 2026), Hindustan Times and India Today (April–May 2026).
Research method: Research using Microsoft Cowork + GitHub Copilot CLI /research

---

## Slide 9: Australia, Horizon Power: Prepaid in a limited area under regulation

*II | APAC Market Research ② Prepaid example (Australia)*

**Not a national standard, but an individual initiative for remote communities in Western Australia**

| About 1,000 units | 30+ | Over 90% | A$4.1 million |
|---|---|---|---|
| Smart prepaid meters | Aboriginal communities | Chose prepaid in the target areas | State government funding (2024–26) |

### Target and background
- A state-owned utility serving regional and remote Western Australia
- The old card-based meters were discontinued and needed replacement
- In remote areas, buying power cards required long-distance travel
- In 2023, 117 remote communities were transferred from the state

### Operation under regulation
- Rules restrict the times when supply may be disconnected
- Detailed usage and charge history is provided
- Users of life support equipment are excluded
- Reference: The common rules in the east (NERR Part 8) mandate a 3-month trial period and the application of discounts and concessions

### Mechanisms implemented
- Balance top-ups in an app, low-balance notifications
- Remote meter reading, automated disconnection and reconnection
- Remote switching to and from postpaid
- Reduced unpaid receivables, improved cash flow

> **Treat this as a country-specific circumstance**
> Prepaid is not the standard across Australia; it works only for specific areas and specific target groups under state rules and consumer protection. Because the assumptions differ from the case's scale of 30 million customers, confirm regulations, target groups, and disconnection conditions individually for each country of deployment.
> Implication: The case's prepaid operations agent (balance alerts, restricted disconnection hours, exclusion of vulnerable people) is supported by this real-world example

Source: Horizon Power official website (Prepaid Power) and news release (October 21, 2025), Itron case study, AEMC NERR Part 8. Figures are from public information.
Research method: Research using Microsoft Cowork + GitHub Copilot CLI /research

---

## Slide 10: Singapore: Prepayment is a relief measure only for households in arrears

*II | APAC Market Research ③ Use case in Singapore*

**Postpaid is the standard for ordinary households. Prepayment (PAYU) is offered to households in arrears as an alternative to disconnection**

| End of 2026 | 30-minute values | S$400 or more | 0.5%→0.2% |
|---|---|---|---|
| Planned completion of smart meter installation in all households | Usage viewable in the SP app | Arrears amount that qualifies for PAYU | Share of households in arrears for 6+ months (past 5 years) |

### Purpose of the smart meters
- SP Group installs them in all households (about 290,000 units as of end of September 2019)
- Visualize usage and encourage energy saving
- Free choice of electricity retailer is maintained
- Billing is postpaid, mainly by direct debit and card payment

### PAYU (pay for what you use in advance)
- Offered to households with electricity arrears of S$400 or more
- Credit is bought before use
- 20% of each payment goes toward repaying arrears
- Continues until the arrears are fully repaid

### Care for households in hardship
- Water is not cut off; a flow restrictor is installed instead
- Utility rebates (U-Save) for low- and middle-income HDB households
- Coordination with the social assistance scheme (ComCare)
- About 13,000 households in electricity arrears (2022)

> **Country-specific circumstance: There is no general market; it is a limited scheme to avoid disconnecting households in arrears**
> Implication: The mechanism of applying part of each prepayment to arrears repayment is a useful reference for the revenue collection agent's installment proposals

Source: Ministry of Sustainability and the Environment (Singapore) answers in Parliament (April 5, 2022, and March 3, 2026), Open Electricity Market (EMA / SP Group).
Research method: Research using Microsoft Cowork + GitHub Copilot CLI /research

---

## Slide 11: South Korea: Smart meters are widespread, but no prepayment scheme was found

*II | APAC Market Research ④ Use case in South Korea*

**KEPCO's AMI was completed for 20.05 million households in 2024. The focus of use is time-of-use tariffs and welfare**

| 20.05 million households | 91.1% | 14.4% | Not confirmed |
|---|---|---|---|
| KEPCO AMI installation completed (2024) | Installation rate in housing other than apartments | Installation rate in apartments (bulk contracts per complex are common) | General prepaid tariff scheme |

### Spread of smart meters
- Completed 14 years after a pilot of 500,000 households in 2010
- The new-generation AMIGO supports remote disconnection and reconnection
- Technically, it can support prepaid
- In apartments, management offices read meters on behalf of residents

### Policy focus
- Expansion of time-of-use (TOU) tariffs
- Considering a mandate for new apartments to share AMI data with KEPCO
- Use AI to predict overuse and notify in advance
- Open up power data to promote private-sector AI services

### Approach to welfare
- Support through discounts rather than restraining use through prepayment
- Use AI and public data to find households missed by support first
- Welfare discounts on electricity bills total about KRW 700 billion per year
- Power data is also used to watch over single-person households

> **Country-specific circumstance: Postpaid is established, and no need for prepayment was found (a situation close to Japan)**
> Implication: Smart meters are used to diversify tariffs and for welfare. The value of agents lies in demand forecasting and finding people who need support rather than prepaid operations

Source: KEPCO company newsletter (AMI special feature), Yonhap News (May 2026), Metro Seoul (July 2026), Electronic Times (September 2026). No prepayment scheme was confirmed in this research.
Research method: Research using Microsoft Cowork + GitHub Copilot CLI /research

---

## Slide 12: Japan: There is neither a need nor demand to deploy prepaid meters

*II | APAC Market Research ⑤ Use case in Japan*

**Collection works with postpaid billing, and theft and losses are low, so there is no problem that prepayment needs to solve**

| 4.9% | 92% | About 50 days | 82% |
|---|---|---|---|
| Transmission and distribution loss rate (2024) / over 20% in the case | Pay by direct debit or credit card (private survey) | Grace period from non-payment to disconnection | Answered that they do not need to change their payment method |

| Perspective | Country in the case (Asian distribution utility) | Australia, Horizon Power | Japan |
|---|---|---|---|
| Losses and theft | Over 20% (technical + commercial) | 4.7% for Australia as a whole. The challenge is collection in remote areas | 4.9%, among the lowest in the world. Theft is negligible |
| Payment methods | Millions of prepaid meters already installed | Prepayment in an app. Previously, people had to travel far to buy power cards | Direct debit and credit card are mainstream. Convenience store payment is also available |
| Response to non-payment | Disconnection and reconnection are manual | Prepayment reduces unpaid receivables | The reminder → notice → disconnection procedure is established. Smart meters enable remote disconnection and reconnection |
| Support for people in hardship | Protection of vulnerable people is a requirement | Users of life support equipment are excluded; discounts are applied | Consultation on installment payments, and public support such as self-reliance support for people in hardship |
| Need for prepaid | High | Needed in limited areas and for limited target groups | Both need and demand are low |

> **Conclusion: In Japan there is neither a need nor demand to deploy prepaid meters**
> Smart meters in Japan are used to make postpaid more efficient (remote meter reading, remote disconnection and reconnection). Prepaid is a function to decide on according to the circumstances of each country and region.

Source: World Bank WDI (transmission and distribution loss rate, 2024), Denki Gas Denwacho "Survey of electricity and gas payment methods" (September 2024, n=100), Chubu Electric Power Miraiz "Payment due date". Figures are approximate values from public information.
Research method: Research using Microsoft Cowork + GitHub Copilot CLI /research

---

## Slide 13: Compliance: Align the data layer with global standards, and layer regulations on a per-country basis

*II | APAC Market Research ⑥ Compliance and regulations*

**International standards are the common foundation for data exchange and security. Legal compliance and reporting deadlines are managed separately for each country**

### Global standards (standards to reference first)

| Area | Standard |
|---|---|
| Meter data exchange | IEC 62056 (DLMS / COSEM / OBIS): metering items and the meter data model |
| Integration between business systems | IEC 61968-9 (CIM): information model for HES, MDMS, and billing systems. Not fixed to REST / JSON |
| OT security | IEC 62443 (OT governance) + IEC 62351 (power system communications) |
| Information and privacy management | ISO/IEC 27001 + 27019 (controls for the energy sector), 27701 (PIMS) |
| AI management | ISO/IEC 42001 (AI management), 23894 (AI risk guidance), NIST AI RMF (optional) |

Note: Complying with international standards does not automatically grant data access rights or legal compliance in each country

### Cross-cutting constraint: Incident reporting deadlines differ by country

| India | Australia | South Korea | Singapore | Japan |
|---|---|---|---|---|
| CERT-In: 6 hours from awareness | SOCI: 12 hours for critical / 72 hours for other | PIPA: 72 hours in principle (conditional) | PDPA: within 3 calendar days of assessment | APPI: reporting regime exists (deadline to be confirmed) |

### Implications for this demo configuration
1. Read from OT only, and do not give AI control authority (execution goes through existing business procedures)
2. Store raw data, versions, and quality separately from AI estimates and proposals
3. Keep evidence-based proposals, plus substantive human approval and records of reasons (approval alone does not discharge the obligations)
4. Hold data residency, reporting deadlines, and AI regulations as per-country settings, and deploy an environment per country

Source: apac-smart-meter-agent-standards-compliance.md (as of October 26, 2026). This is not a legal opinion; the original texts must be checked before production.
Research method: Research using Microsoft Cowork + GitHub Copilot CLI /research

---

## Slide 14: III. Organizing Requirements for System Implementation

Based on the system requirements in I and the market research in II, organize the requirements that underlie the proposed architecture

---

## Slide 15: Production: Keep the field and existing systems, and place Azure beyond the boundary

*III | Organizing Requirements for System Implementation ① Production environment*

**Only the existing HES talks to the meters. Azure receives meter readings and returns only proposal information. Staff on the utility side make the decisions and carry them out**

```mermaid
flowchart LR
  subgraph F["Field (existing)"]
    SM["Smart meter (household)<br/>Measures usage every 15–30 minutes<br/>With a breaker switch for remote disconnection"]
    DC["Data concentrator (pole / area)<br/>Aggregates and relays values from hundreds of nearby meters"]
  end
  subgraph U["Utility's existing systems"]
    HES["HES<br/>The only interface that talks to meters"]
    MDMS["MDMS<br/>Ledger that validates and stores meter readings"]
    BILL["Billing system<br/>Billing, prepaid balances, customer information"]
  end
  B["Boundary<br/>Defined entry/exit point<br/>(firewall, etc.)"]
  subgraph AZ["Azure: the analytics platform built in this project"]
    A1["Data ingestion and analysis"]
    A2["AI agents (5)"]
    A3["Proposal review screen"]
    A4["Governance and audit"]
  end
  SM --> DC --> HES
  HES -->|"Upstream: meter readings and events"| B --> A1
  B -.->|"Downstream: proposal information only"| HES
```

| Category | Component | Role |
|---|---|---|
| Field (existing) | Smart meter (household) | Measures usage every 15–30 minutes. Has a breaker switch for remote disconnection |
| Field (existing) | Data concentrator (pole / area) | Aggregates and relays values from hundreds of nearby meters |
| Utility's existing systems | HES | The only interface that talks to meters. Collects meter readings and sends disconnection and reconnection commands |
| Utility's existing systems | MDMS | Ledger that validates and stores meter readings |
| Utility's existing systems | Billing system | Billing, prepaid balances, customer information |
| Boundary | Defined entry/exit point (firewall, etc.) | Upstream → meter readings and events / ← downstream: proposal information only |
| Azure | Data ingestion and analysis | Receives meter readings and events, and runs balance reconciliation and anomaly detection every day |
| Azure | AI agents (5) | Create proposals for energy balance, theft, prepaid, outages, and collection (autonomy L2–L4) |
| Azure | Proposal review screen | Shows proposals and their evidence. Staff on the utility side check them against the MDMS, decide, and execute |
| Azure | Governance and audit | Records and traces all decisions; per-country settings (regulations, reporting deadlines, consent) |

- **Separate system: the control system (SCADA / ADMS, control room) is not connected**
  The mechanism that operates substations and distribution lines to protect the power grid. The control room keeps authority over the grid. Outages are detected from meter events
- **Requirements from the market research reflected in governance and audit**
  Records of choice and consent (India), restricted disconnection hours and exclusion of people requiring care (Australia), applying part of payments to arrears repayment (Singapore), regulations and reporting deadlines as per-country settings (compliance)

Source: case-study.md (Data Residency & Sovereignty, Orchestration, Governance), sections I and II of this document.

---

## Slide 16: Production communication: upstream carries data, downstream carries only proposal information

*III | Organizing Requirements for System Implementation ② Mapping communication to requirements*

**Following the production architecture (①), organize the communication needed upstream and downstream, and which requirement of the theme each one corresponds to**

Architecture: Smart meter → HES (existing) → boundary (defined entry/exit point) → Azure: AI-based analytics platform / Control system (SCADA / ADMS): not connected

| Direction | Content of communication | Path | Corresponding theme requirement | Owner (autonomy) |
|---|---|---|---|---|
| Upstream | Meter readings (15-minute values) | Meter → HES → boundary → Azure | Reconcile energy from feeder to meter every day (Reconciles … daily). Data is kept in-country | Energy balance (L4) |
| Upstream | Outage and voltage events | Same as above | Detect outages from meter events (Detects outages from meter events) | Outage detection and dispatch (L3) |
| Upstream | Tampering indicators (cover opened, etc.) | Same as above | Detect tampering indicators and create enforcement cases. Evidence standards that hold up in enforcement | Theft detection (L2: proposals only) |
| Upstream | Balance, payment, and billing data | Billing system (existing) → boundary → Azure | Operate balance notifications, disconnection, and reconnection by rules. Reminders and installment proposals within approved terms | Prepaid (L3) / Revenue collection (L3) |
| Upstream | Staff decisions and execution results (executed / skipped) | HES → boundary → Azure | Record and track all decisions and execution results (audit and evidence standards) | Governance and audit (common to all agents) |
| Downstream | Disconnection and reconnection proposals (with evidence) | Azure → boundary → existing HES/MDMS side. Azure does not issue commands | Staff on the utility side check against the MDMS (contracts, people requiring care), decide, and execute. Notice periods and people requiring care are protected | Prepaid (L3: up to proposal. Humans decide) |

> **Not communicated**: Disconnection and reconnection commands from Azure, direct communication with meters, commands to the control system (SCADA / ADMS)
> Basis: "The control room retains authority over the power grid" and "separation of the OT boundary". Customer notifications and work crew dispatch are done through a separate path that does not go through OT

Source: case-study.md (Transformation Objective, agent table, Orchestration, Governance, Data Residency).

---

## Slide 17: Performance requirements: reliably receive batched 15-minute values of 0.1 KB × 30 million meters

*III | Organizing Requirements for System Implementation ③ Expected performance requirements*

**Assume the HES batches 1,000 meters per send. Withstand hourly concentration and surges during outages, and finish daily processing by every morning**

| 30 million units | 96 times/day | About 33,000 records/second | About 0.1 KB/record |
|---|---|---|---|
| Target meters (customers) | Meter readings every 15 minutes | Average ingestion (peak about 100,000 records/second) | 1 request = 1,000 meters, about 100 KB |

| Item | Production assumption (30 million meters) | Basis and assumptions |
|---|---|---|
| Size of one record | About 0.1 KB (1 meter, 15 minutes) | Compact JSON with ID, timestamp, and a few metered values |
| Batching unit | 1 request = 1,000 meters | HES systems typically send hundreds to thousands of meters together |
| Size of one request | About 100 KB (10–20 KB compressed) | 0.1 KB × 1,000 meters; 1/5–1/10 with gzip, etc. |
| Records received | Average about 33,000 / peak about 100,000 records/second | 30 million meters × 96 times ÷ 86,400 seconds; peak 3× |
| Concurrent requests from the HES | Average about 33 / peak about 100 per second | 30 million ÷ 1,000 meters = 30,000 requests every 15 minutes |
| Event surge during outages | About 3,300 records/second | Assumes 1 million meters send outage notifications within 5 minutes |
| Ingress bandwidth (uncompressed) | Average about 3.3 / peak about 10 MB/second | Records received × 0.1 KB |
| Daily data volume | About 2.9 billion records, about 0.29 TB | 30 million meters × 96 times = about 2.88 billion records per day |
| Annual storage volume | About 105 TB / about 10 TB in columnar format | About 10 bytes per record with columnar format + compression |
| Storage and daily processing | Stored within 30 minutes / reconciliation completed by 6:00 every morning | Real-time processing is not needed because the values are 15-minute values |
| Outage detection and proposals | Detection within 5 minutes / proposals passed to the utility side immediately | Supports the target of cutting restoration time by 1/3 |
| Concurrent users of the proposal review screen | Several hundred | The number of officers is an assumption |

Source: case-study.md (30 million customers, 15-minute values, outage detection), section III of this document. Record size, number of meters per batch, peak multiplier, outage scale, and number of users are assumptions based on typical values, to be finalized with the utility's HES specifications and measured values.

---

## Slide 18: Constraints to keep in production: fix the boundary, standards, and data formats first

*III | Organizing Requirements for System Implementation ④ Constraints, standards, and communication formats*

**From the theme's requirements and the market research, organize the constraints that must be kept in production, the international standards to reference, and the upstream and downstream communication formats**

### Constraints that must be kept

| No | Constraint | Description |
|---|---|---|
| ① | Data residency | Process and store in a region within the same country. Only anonymized metrics leave the country |
| ② | OT boundary | No communication directly with meters or with the control system. Do not place HES or meter credentials in Azure |
| ③ | Downstream proposals | Disconnection and reconnection proposals only. On the utility side, staff check against the MDMS and decide. Notice periods, exclusion of people requiring care, restricted hours |
| ④ | Evidence and audit | Store raw data and AI estimates separately. Record decisions, approvals, and execution results in a tamper-proof form |
| ⑤ | Consent and purpose | Keep consent or the legal basis, purpose of use, and validity period for each piece of data (India's opt-in model) |
| ⑥ | Per-country settings | Reporting deadlines (India 6 hours, Australia 12/72 hours, South Korea 72 hours, Singapore 3 calendar days) and rules are held as configuration values |

### Global standards to reference (production is designed on the assumption of compliance)

| Standard | Use |
|---|---|
| IEC 62056 (DLMS/COSEM, OBIS) | Identification of metering items. Meter readings are handled with OBIS codes |
| IEC 61968-9 (CIM) | Semantic model for meter reading, events, and control between the HES and business systems |
| IEC 62443 / IEC 62351 | Zoning of the boundary; encryption and authentication of power system communications |
| ISO/IEC 27001, 27019, 27701 | Information security, controls for the energy sector, personal data management |
| ISO/IEC 42001, 23894 | Division of AI responsibilities, evaluation, risk management |

Note: Compliance with standards alone does not grant legal compliance or data access rights in each country

### Upstream and downstream protocols and data formats
(Not specified by the theme. A policy based on standards and research, to be finalized with the utility's actual specifications)

| Segment | Standard assumed for production | Implementation policy in production | Restrictions / not used |
|---|---|---|---|
| Upstream ① Meter → HES (inside OT, existing equipment) | DLMS/COSEM (IEC 62056). Metering items are identified by OBIS codes | The utility's existing meters and HES collect data with DLMS/COSEM. Azure is not involved in this segment | Azure does not speak the meter protocol |
| Upstream ② HES → Azure | CIM (IEC 61968-9) meter readings and events. The transport and JSON are not fixed by the standard | JSON / HTTPS (TLS 1.2 or later, mutual authentication), sent from the field side. Required fields: source ID, OBIS, unit, interval + time offset, quality (measured / estimated / missing), version | Country-specific formats (Australia NEM12/13, Japan B-route, etc.) are handled by per-country adapters. Raw data is not overwritten |
| Downstream: Azure → HES | Proposal messages following CIM. Device control is done by the utility side, and results are returned upstream as events | Only two types of proposal: disconnection and reconnection. Attach a proposal ID and evidence. Azure does not issue commands | Control system protocols (DNP3, IEC 60870-5-104, IEC 61850, Modbus) are not used |

Source: case-study.md (Data Residency, Governance), apac-smart-meter-agent-standards-compliance.md (as of October 26, 2026). This is not a legal opinion; check the original texts and the utility's specifications before production.

---

## Slide 19: Design principles for the production environment: build with 7 principles

*III | Organizing Requirements for System Implementation ⑤ Design principles for the production environment*

**Establish functionality, observability, security, scalability, cost, responsible AI, and autonomy as the premises of the production environment**

| No | Principle | Key point | Description |
|---|---|---|---|
| 01 | Provide the required functions | Provide the functions the requirements call for | Run the 5 agents, the decision support screen, governance and audit, and proposal integration end to end, integrated with the utility's existing HES/MDMS and billing system |
| 02 | Operations and observability | Logs and traces from the start | Record inference, tool calls, decisions, approvals, and execution results with a common trace ID, and monitor them on dashboards |
| 03 | Security and governance | Private network, least privilege, audit | In-country region and private connectivity, least privilege with managed identities. Govern configuration with policies and keep all operations in audit logs |
| 04 | Scalability | Toward the scale of 30 million customers | Adopt autoscaling that can grow from deployment in some areas to production scale without changing the architecture. The same architecture can be deployed for each country |
| 05 | Minimal cost | Lower cost than real time | Communication occurs once every 15 minutes. Avoid always-on resources, and choose micro-batch / event-driven, pay-as-you-go, and stop-when-unused configurations |
| 06 | Responsible AI | Fair, explainable, humans decide | Keep the basis of decisions in an explainable form, and continuously evaluate bias and false positives. Humans make the final decision on disconnection and enforcement, and people requiring care are protected |
| 07 | Autonomous operation within guardrails | Act on its own within a clear scope | Make autonomy levels (L2–L4), permitted operations, approval conditions, and consumer protection explicit as rules. Anything out of scope is not executed and is escalated to a human |

### Decision criteria
- Do not cut functions
- All decisions can be traced
- Protect with a private network and least privilege
- Scale without changing the architecture
- Avoid always-on resources
- Humans make the final decision
- Autonomy stays within guardrails

Source: case-study.md (Data Residency, Orchestration, Governance), sections I–III of this document. The 15-minute interval is an assumption based on the meter measurement cycle described in the theme.

---

## Slide 20: IV. Proposed System Architecture for the Production Environment

Architecture using Microsoft Foundry and Microsoft Fabric (being redesigned)

---

## Slide 21: Pattern A: Prioritize minimum cost ― serverless, pay only for what you use

*IV | Proposed System Architecture ① Pattern A*

**Assuming 15-minute values are processed daily, this architecture has no always-on resources and costs almost nothing when not in use**

| Layer | Service | Role |
|---|---|---|
| Ingestion | API Management (Consumption) | Authenticates and throttles JSON / HTTPS from the existing HES/MDMS and accepts it |
| Ingestion | Azure Functions (Flex Consumption) | Stores the received 15-minute values. Billed only when invoked |
| Storage | Blob Storage (ADLS Gen2) | Stores raw data by date; older data moves to the cool tier |
| Storage | Azure SQL Database (serverless) | Records proposals, decisions, and results. Automatically pauses when not in use |
| Analytics | Azure Functions (timer) | Runs balance reconciliation and anomaly detection as a daily batch |
| Analytics | Durable Functions | Controls the startup order of the 5 agents |
| AI agents | Microsoft Foundry Agent Service | Runs the 5 agents. Pay only for what you use |
| AI agents | Mainly small models | Small models for routine decisions; a higher-tier model only for explanatory text |
| Proposals and integration | Azure Container Apps | Proposal review screen. Scales down to 0 instances when not in use |
| Proposals and integration | Azure Functions | Passes disconnection and reconnection proposals to the existing HES/MDMS side. Humans make the decisions |
| Cross-cutting (operations) | Application Insights / Log Analytics (logs and traces, daily ingestion cap), Key Vault, Entra ID (managed identities), Cost Management budget alerts | — |

- **Principles emphasized: 05 Minimal cost / 01 Required functions** — No always-on resources; with pay-as-you-go only, run the 5 agents through proposal review and integration end to end (in the deck, the headings of the layers given particular attention in this architecture are shown in teal)
- **Trade-offs** — Good for: demos and PoCs, when you want to minimize the monthly cost / Caveats: cross-cutting analysis at production scale and private networking require a rebuild

Source: III ⑤ of this document (design principles for the production environment). All patterns cover only the AI analytics platform on the Azure side (the existing meters and HES on the field side are out of scope). Confirm services, prices, and regional availability before building.

---

## Slide 22: Pattern B: Prioritize scalability and analytics ― consolidate data in Fabric

*IV | Proposed System Architecture ② Pattern B*

**An architecture that can expand from deployment in some areas to 30 million customers in production on the same data platform**

| Layer | Service | Role |
|---|---|---|
| Ingestion | Fabric Eventstream | Ingests and routes meter readings and events from the existing HES/MDMS |
| Storage | OneLake Lakehouse | Holds data in 3 stages: raw → cleansed → aggregated (medallion) |
| Storage | Eventhouse (KQL) | Holds outage and tampering events as time series |
| Analytics | Fabric notebooks (Spark) | Processes daily feeder-to-meter reconciliation in parallel |
| Analytics | Real-Time Intelligence | Detects anomalies in events and notifies via Activator |
| AI agents | Microsoft Foundry Agent Service | Runs the 5 agents |
| AI agents | Fabric data agent | Queries Lakehouse aggregates in natural language |
| Proposals and integration | Azure App Service (Web Apps) | Integrates the dashboard and the proposal review screen |
| Proposals and integration | Azure Functions | Passes disconnection and reconnection proposals to the existing HES/MDMS side. Humans make the decisions |
| Cross-cutting (operations) | OneLake catalog + lineage view (standard Fabric features), Fabric monitoring hub + Application Insights, Entra ID, Fabric capacity paused at night and when unused | — |

- **Principles emphasized: 04 Scalability / 01 Functions (analytics) / 02 Observability** — Even as data volume grows, only capacity is expanded without changing the architecture. Data lineage can also be tracked
- **Trade-offs** — Good for: validation with production expansion in mind, when analysts use the data directly / Caveats: more expensive than A because of the fixed cost of Fabric capacity. Kept down by pausing

Source: III ⑤ of this document (design principles for the production environment). All patterns cover only the AI analytics platform on the Azure side (the existing meters and HES on the field side are out of scope). Confirm services, prices, and regional availability before building.

---

## Slide 23: Pattern C: Prioritize security and responsible AI ― govern within a private network

*IV | Proposed System Architecture ③ Pattern C*

**A production-oriented architecture that runs everything inside a private network and keeps AI decisions in a form that can be evaluated and audited**

| Layer | Service | Role |
|---|---|---|
| Ingestion | Azure Firewall + API Management (internal VNet) | Accepts traffic only over a private path (ExpressRoute / VPN assumed) with mutual TLS authentication |
| Storage | ADLS Gen2 (private endpoint) | Stores raw data and AI estimates separately |
| Storage | Immutable storage (WORM) | Stores proposals, decisions, and results in a tamper-proof form |
| Analytics | Azure Container Apps (VNet integration) | Runs daily reconciliation and anomaly detection jobs inside the private network |
| AI agents | Microsoft Foundry (private network) | Runs the 5 agents inside the private network |
| AI agents | Azure AI Content Safety + Foundry evaluation | Continuously evaluates output safety, bias, and false positives |
| Proposals and integration | Azure Logic Apps (Standard) | Rule evaluation and review workflows. Anything out of scope is routed to a human |
| Proposals and integration | Review screen (Conditional Access) | Officers review. Proposals are passed with IDs to the existing HES/MDMS side |
| Cross-cutting (governance) | Defender for Cloud (alerts forwarded to the utility's existing SOC), Azure Policy, Microsoft Purview, Key Vault, Entra ID (least privilege), Application Insights (agent tracing) | — |

- **Principles emphasized: 03 Security and governance / 06 Responsible AI / 07 Guardrails** — No public exposure, all decisions can be evaluated and audited, and autonomy is limited to the scope of the rules
- **Trade-offs** — Good for: demonstrating production-like governance, explaining to regulators and auditors / Caveats: the most expensive of the 3 options because of the fixed costs of private networking, firewalls, etc., and the longest build period

Source: III ⑤ of this document (design principles for the production environment). All patterns cover only the AI analytics platform on the Azure side (the existing meters and HES on the field side are out of scope). Confirm services, prices, and regional availability before building.

---

## Slide 24: Pattern D: Build on B, make it private, and embed responsible AI with Foundry

*IV | Proposed System Architecture ④ Pattern D*

**Only the entry point is reached over the internet; everything beyond it is private. AI proposals are stored in Azure, and the OT side comes to fetch them**

| Layer | Service | Role |
|---|---|---|
| Ingestion | API Management (public) | The only internet entry point. Mutual TLS, IP restrictions for the HES/MDMS, WAF |
| Ingestion | Event Hubs → Eventstream | From here on, private endpoints |
| Storage | OneLake Lakehouse | Private Link. Raw → cleansed → aggregated (medallion) |
| Storage | Immutable storage (WORM) | Stores proposals, decisions, and results in a tamper-proof form |
| Analytics | Spark + Eventhouse | Daily reconciliation; time-series analysis of outage and tampering events |
| Analytics | Real-Time Intelligence | Detects anomalies and notifies via Activator |
| AI agents | Foundry Agent Service | Runs the 5 agents in a private network |
| AI agents | Content Safety + evaluation | Filters output and continuously evaluates safety, bias, and false positives |
| Proposals (fetched by the OT side) | App Service (private) | Proposal review screen. Only officers, via Conditional Access |
| Proposals (fetched by the OT side) | Proposal queue + API | The existing HES/MDMS side fetches proposals through the entry point. Azure does not connect to OT |
| Cross-cutting (operations) | WAF / DDoS Protection, Entra ID (least privilege), Key Vault, OneLake catalog / lineage (standard Fabric), Defender for Cloud, Azure Policy, Application Insights / Fabric monitoring hub | — |

- **Principles emphasized: 04 Scalability / 03 Security and governance / 06 Responsible AI** — Protect B's platform with a private network, and evaluate AI proposals before they reach humans
- **Trade-offs** — Good for: starting production for 30 million customers at low cost and in a short time without ExpressRoute / Caveats: hardening of the public entry point. Whether the public internet path is permitted and Fabric Private Link need to be confirmed against regulations and availability

Source: III ⑤ of this document (design principles for the production environment). All patterns cover only the AI analytics platform on the Azure side (the existing meters and HES on the field side are out of scope). Confirm services, prices, and regional availability before building.

---

## Slide 25: Comparing the 4 patterns: advantages viewed through the 7 principles

*IV | Proposed System Architecture ⑤ Pattern comparison*

**D is superior in 6 of the 7 principles. A's strength is cost and C's is governance, but C is the most expensive**

(In the deck, the Pattern D column is enclosed in a colored frame and labeled "★ Recommended")

| Principle (P19)<br>◎ Superior ○ Standard △ Constrained | Pattern A<br>Cost first | Pattern B<br>Scalability and analytics first | Pattern C<br>Fully private + responsible AI | **Pattern D ★ Recommended**<br>B + private + responsible AI |
|---|---|---|---|---|
| 01 Provide the required functions | ○ 5 agents running<br>Minimal screens and integration | ◎ Extends to analytics<br>Data use and visualization | ○ Rule evaluation and approval<br>Basic analytics only | ◎ Analytics + AI evaluation<br>Covers the requirements end to end |
| 02 Operations and observability | ○ App Insights<br>Daily cap on log volume | ◎ Fabric monitoring hub<br>Lineage tracking in Fabric | ◎ Agent tracing<br>Defender → existing SOC | ◎ Lineage + tracing<br>Defender → existing SOC |
| 03 Security and governance | △ Public endpoints<br>Entra ID etc. only | ○ Entra ID + OneLake<br>No private networking | ◎ Fully private<br>FW, no public entry point | ◎ Private except the entry point<br>WAF, DDoS, mutual TLS |
| 04 Scalability | △ Rebuild at 30 million<br>Processing limits of Functions | ◎ Add capacity only<br>Scales as is | ○ Scalable with tuning<br>Jobs and FW need reinforcement | ◎ Scales on B's platform<br>Batched sends also handle the entry point |
| 05 Minimal cost | ◎ Approx. USD 0.34 million/year<br>Cheapest, pay-as-you-go | ○ Approx. USD 0.38 million/year<br>Fabric capacity is a fixed cost | △ Approx. USD 0.79 million/year<br>Includes USD 0.33 million for lines | ○ Approx. USD 0.49 million/year<br>▲38–56% with optimization |
| 06 Responsible AI | △ Human approval only<br>No output checks | △ Human approval only<br>No output checks | ◎ Safety + continuous evaluation<br>Checks bias and false positives | ◎ Safety + continuous evaluation<br>Checks bias and false positives |
| 07 Autonomous operation within guardrails | ○ Rules in code<br>Humans decide execution | ○ Rules inside agents<br>Humans decide execution | ◎ Evaluated by Logic Apps<br>Out of scope goes to humans | ◎ OT side fetches proposals<br>No OT operations from Azure |

◎ Superior, ○ Standard, △ Constrained (author's assessment). Costs: annual estimates in USD at Central India region list prices, estimated on the high side, excluding tax (converted back from the deck's yen figures at USD 1 = JPY 150). C includes line costs (assumed at USD 0.33 million per year). C and D forward Defender alerts to the existing SOC without using Sentinel; B and D use Fabric's standard catalog and lineage instead of Purview. After optimization, D is approx. USD 0.21–0.31 million per year (Fabric reservation, savings plan, Batch API, DDoS IP Protection, log tiering).

---

## Slide 26: V. Demo Environment for a Small Start

Start with a minimal configuration of about 3 simulated meters, and demonstrate the 5 agents and the human approval flow

---

## Slide 27: Demo: Build a minimal configuration of Pattern D with real services, and substitute the field side with mocks

*V | Demo Environment for a Small Start ① Overview of the demo environment*

**The mock smart meters and mock HES/MDMS are simple stand-ins. The demo does not connect to real meters, HES/MDMS, or control systems**

### Mock client side (simple stand-ins for the demo)

| Component | Description |
|---|---|
| Mock smart meters | Programmatically synthesize 15-minute values for about 3 fictitious meters, plus indicators of outages and tampering |
| Mock HES/MDMS | Sends data in the same format as a real HES/MDMS, fetches (pulls) proposals from the API, and returns acknowledgments |

- In production, this part is replaced with the utility's existing HES, MDMS, and billing system (the Azure side does not change)
- Not connected: real meters, communication networks, HES/MDMS, control systems (SCADA / ADMS)

Communication: upstream = data send / downstream = proposal fetch

### Azure: AI-based analytics platform (the main subject of this project)

| Component | Description |
|---|---|
| Data ingestion and analysis | Receives 15-minute values in batches through the API entry point, and runs balance reconciliation and anomaly detection in Fabric every day |
| AI agents (5) | Create proposals for energy balance, theft, prepaid, outages, and collection (autonomy L2–L4, only within the defined guardrails) |
| Proposal review screen | Shows proposals and their evidence. Decisions on disconnection and enforcement, and their execution, are made by staff on the utility side |
| Governance and audit | Records and traces all decisions (App Insights, WORM storage); per-country settings (regulations, reporting deadlines, consent) |

### Initial build scope (demo)

| Category | Description |
|---|---|
| Build | The minimal Pattern D configuration on the right, and the proposal fetch API |
| Prepare simply | Mock smart meters and mock HES/MDMS |
| Out of scope | Connections to real equipment and control systems |

Source: case-study.md, sections I, II, and IV (Pattern D) of this document. The demo is assumed to be verified with about 3 mock meters.

---

## Slide 28: Pattern D detailed architecture: services, communication paths, and protocols built in the demo

*V | Demo Environment for a Small Start ② Pattern D detailed architecture diagram*

**Only API Management is exposed to the internet; everything behind it is private. Because it is a 15-minute batch, it runs cheaply on pay-as-you-go and pausable capacity**

```mermaid
flowchart LR
  subgraph UT["Utility side (mocked in the demo)"]
    MTR["Mock smart meters ×3<br/>15-minute values + events"]
    HES["Mock HES/MDMS<br/>Python, same format as production"]
    STAFF["Staff on the utility side"]
    MTR -->|"DLMS (mock)"| HES
  end
  subgraph AZ["Azure subscription (notation in the deck: Central India)"]
    subgraph PUB["Public (the only entry point)"]
      APIM["API Management<br/>Standard v2, HTTPS + mTLS, rate limiting"]
    end
    subgraph VNET["Private VNet (PE)"]
      EH["Event Hubs<br/>Standard 1TU, PE"]
      FN["Proposal API<br/>Functions Flex, VNet integration"]
    end
    subgraph FAB["Microsoft Fabric, F8 capacity, pausable (workspace Private Link*)"]
      ES["Eventstream<br/>Ingestion and routing"]
      EVH["Eventhouse<br/>KQL, time series"]
      ACT["Activator<br/>Rules → alerts"]
      LH["Lakehouse<br/>Delta: Bronze → Gold"]
      NB["Notebook (Spark)<br/>Daily balance reconciliation"]
      CAT["OneLake catalog<br/>Lineage and access management"]
    end
    subgraph FDY["Microsoft Foundry (private connectivity)"]
      AG["Foundry Agent Service<br/>5 agents (L2–L4)<br/>Permitted tools only, no OT operations"]
      AOAI["Azure OpenAI<br/>GPT-5.4 mini, Batch API"]
      CS["Content Safety<br/>Output filter + evaluation"]
    end
    ST["Storage account (PE)<br/>Proposal queue + WORM Blob"]
    APP["App Service (PE)<br/>Review screen, staff decide"]
  end
  HES -->|"① POST /readings (JSON)"| APIM
  APIM -->|"② HTTPS (MI)"| EH
  EH -->|"③ AMQP 5671, MPE*"| ES
  ES -->|"④ JSON→KQL"| EVH
  ES -->|"④ Delta"| LH
  EVH -->|"⑤ KQL query"| ACT
  LH <-->|"⑥ Spark daily"| NB
  ACT -->|"⑦ Alert"| AG
  CAT -->|"⑧ Gold, SQL TDS 1433"| AG
  AG <-->|"⑨ HTTPS"| AOAI
  AG <-->|"⑨ Check"| CS
  AG -->|"⑩ Proposal JSON"| ST
  HES -->|"⑪ GET /proposals (pull)"| APIM
  APIM -->|"⑪ To the backend via VNet"| FN
  FN -->|"⑪ Fetch proposals from the queue (HTTPS, PE)"| ST
  STAFF -->|"⑫ Browser, Entra ID SSO + Conditional Access"| APP
  APP -->|"⑬ Decision → WORM"| ST
```

### Communication paths

| No | Path | Protocol / format |
|---|---|---|
| ① | Mock HES/MDMS → API Management | HTTPS POST /readings (JSON) |
| ② | API Management → Event Hubs | HTTPS (managed identity) |
| ③ | Event Hubs → Eventstream | AMQP 5671, MPE* |
| ④ | Eventstream → Eventhouse / Lakehouse | JSON→KQL / Delta (Bronze→Gold) |
| ⑤ | Eventhouse → Activator | KQL query |
| ⑥ | Lakehouse ⇄ Notebook | Spark daily |
| ⑦ | Activator → Foundry Agent Service | Alert |
| ⑧ | Lakehouse (Gold) → Foundry Agent Service | SQL TDS 1433 |
| ⑨ | Foundry Agent Service ⇄ Azure OpenAI / Content Safety | HTTPS / check |
| ⑩ | Foundry Agent Service → Storage | Proposal JSON |
| ⑪ | Mock HES/MDMS → API Management → Proposal API → Storage | GET /proposals (pull), via VNet, HTTPS, PE |
| ⑫ | Staff on the utility side → App Service | Browser, Entra ID SSO + Conditional Access |
| ⑬ | App Service → Storage | Decision → WORM |

### Cross-cutting functions (operations and security)

| Service | Role |
|---|---|
| Entra ID + MI | Keyless, RBAC |
| Key Vault | mTLS certificates (PE) |
| Defender for Cloud | Alerts → existing SOC |
| Azure Policy | Prohibit public access |
| App Insights | Agent tracing |
| Log Analytics | APIM logs, daily cap |
| WAF + DDoS | Added in production only |

Demo scale: APIM Standard v2, Event Hubs Standard 1TU, Fabric F8 (paused when not in use), Functions Flex, GPT-5.4 mini used in Batch. WAF/DDoS are added in production. In production, the mock HES/MDMS is replaced with real systems, and the Azure side does not change. *MPE = Fabric managed private endpoint. Confirm preview status and regional availability before building. Icons: Microsoft official architecture icons (msicons.com).
