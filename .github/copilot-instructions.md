# AMA-17 repository-wide instructions

This repository designs and builds theme 17 of the Azure Master Architect (AMA) capstone, "Agentic loss reduction and smart meter operations for power distribution utilities", with an 8-step harness.

## Primary sources

| Type | Path | How to use |
|---|---|---|
| Theme | `docs/Case-theme17/theme17.md` | Basis for the problem, goals, agent composition, and outcome metrics |
| Harness | `docs/harness-sample/harness-sample.md` | Structure of the 6 layers, 8 steps, and the loop |
| Demo environment detailed specification | `docs/cowork-docs/Theme17_Demo-Environment_Detailed-Specification.md` | Purpose, scope, assumptions (P-xx), functions, data, APIs, and acceptance criteria of the demo. Main input for steps 1–3 |
| Demo environment detailed design | `docs/cowork-docs/Theme17_Demo-Environment_Detailed-Design.md` | Initial design of resources, network, identity, cost, deployment, and tests. Main input for steps 4–5 (verify it; do not adopt it as is) |
| Overview deck | `docs/cowork-docs/Theme17_SmartMeter-Operations-Agent_Overview.md` | Transcript of the pptx. Problem figures (slides 4–6), market research and compliance (8–13), production requirements, performance, constraints, and 7 principles (15–19), comparison of patterns A–D and reasons for rejection (21–25), demo configuration (27–28) |
| Market research | `docs/market-research/apac-smart-meter-agent-standards-compliance.md` | Research on international standards, country regulations, and reporting deadlines (source of overview deck slides 13 and 18). The finding: "laws and regulations differ by country, and the rules to set as a global standard are simple." The demo uses only the common rules of the global standard (specification 5.5.1). Country-specific information is not turned into demo requirements, gaps, or risks; treat it as a reference to check per country at production rollout. It is not a legal opinion, so state that the original texts must be checked before production |

- `specs/001-loss-reduction` targets the demo environment above (minimal configuration of pattern D). For production requirements and scale, refer to the overview deck as "assumptions the demo must satisfy in the future".
- When sources conflict, the newer specification and design (latest versions) take precedence. Example: in overview deck slide 28, Activator starts the agent directly and the agent reads the Lakehouse directly; the specification and design replace this with read-only tools via Functions. Likewise, the JSON send in ① is replaced by sending CIM XML and converting it to JSON in APIM. Record the differences in decision records.
- Demo regions: the receiving side's Azure (APIM, Event Hubs, Functions, Foundry, etc.) is in South India (Chennai), and the mock side (mock smart meters, HES/MDMS) is in Central India (Pune). They were swapped on 2026-11-02 because GPT-5.4 models, Foundry Agent Service, and Content Safety are not available in Central India. Fabric (capacity `fcama17devinc001`, the workspace, and all items) is in Central India (because in South India Eventstream cannot use managed PEs; 2026-11-04, D-56 in 04; the capacity resource is in `AMA-17-Dev-rg`). The region abbreviations in resource names are `ins` (South India) / `inc` (Central India) (design 2.1).
- Create the resource groups (`AMA-17-Dev-rg` = South India, `AMA-17-Dev-Moc-rg` = Central India) with the Azure CLI before Bicep (procedure in `.github/instructions/bicep.instructions.md`). These are the default names; the scripts read other names from `AMA17_RG` and `AMA17_MOCK_RG` (and `AMA17_APPENDIX_RG` for the appendix), set in `environment.local.ps1` (see `environment.example.ps1`). Wherever this repository names a resource group, read it as the configured name.
- The pptx in the same folder is encrypted and cannot be read, and has the same content as the overview deck, so do not use it as input.
- `docs/` is tracked by Git and may be published (decided by the user on 2026-11-21). The user owns the decisions in the specification and design; when instructed to change them, you may edit them directly (add the change to the version field). Do not edit them without the user's instruction. Keep each fact in one place: cite the `docs/...` path and section instead of copying text into deliverables.
- This repository is public. Do not write customer names or secrets anywhere, including `docs/`.

## 8-step flow

Put deliverables in `specs/NNN-<name>/` and create them in numeric order. Do not move to the next step while the previous one is empty.

| # | File | Purpose | Skill | Owner agent |
|---|---|---|---|---|
| 1 | `01-problem.md` | Understand the use case | `problem-and-spec` | `analyst` |
| 2 | `02-spec.md` | Refine the problem into a specification | `problem-and-spec` | `analyst` |
| 3 | `03-spec-analysis.md` | Analyze decisions, risks, gaps, and trade-offs | `problem-and-spec` | `analyst` |
| 4 | `04-architecture-review.md` | Stress-test the design | `architecture-review` | `architect` |
| 5 | `05-plan.md` | Executable plan | `planning-decomposition` | `planner` |
| 6 | `06-tasks.md` | Task breakdown with owners | `planning-decomposition` | `planner` |
| 7 | `07-evaluation.md` | Criteria + evidence + verdict | `evaluation-loop` | `evaluator` |
| 8 | `08-governance.md` | Approval + escalation + audit | `governance-checks` | `governor` |

Between steps 6 and 7, `implementer` implements the tasks in `06-tasks.md` following the `implementation` skill (`src/`, `infra/`, `tests/`). It creates no numbered deliverable; progress is managed in the status column of `06-tasks.md`. Deploy to Azure only after the user approves the `what-if` result. `06-tasks.md` is the single source of truth for progress; do not create a separate history file. Check overall progress and the next move with `/status`.

Agents and skills map 1:1 (analyst↔`problem-and-spec`, architect↔`architecture-review`, planner↔`planning-decomposition`, implementer↔`implementation`, evaluator↔`evaluation-loop`, governor↔`governance-checks`). Put procedures, templates, and completion criteria in the skills; put roles, tool permissions, and handoffs in the agents.

Division of instruction files: this file (always loaded) contains only the principles and invariants that apply to every task. How to write each type of file goes in `.github/instructions/*.instructions.md` (loaded only when handling files that match `applyTo`). Write each rule in one place only and reference it from elsewhere.

Evaluation loop: `EVALUATE → ROUTE FEEDBACK → REFINE + RE-RUN → PASS / ESCALATE / LIMIT` (`evaluation-loop` skill). At most 3 re-runs per spec folder. Beyond that, ask a human to decide.

## Rules common to all deliverables

- Write in **English**. Keep Azure service names and rubric criterion IDs (A1, etc.) as they are.
- Put metadata at the top (fields and format in `.github/instructions/specs.instructions.md`).
- **Back every claim with a number or a source** (B7). When there is no number, state "assumption" explicitly and describe how to verify it.
- **Separate what is known from what is assumed** (B4, C3).
- **Keep rejected alternatives and the reasons** (A2).
- Write risks before being asked (C3). For unknowns, write "Unknown. Investigate this way."

## Positioning of the demo, and what to do when information is missing

- What this repository builds is a demo (mock environment) that shows, in response to the customer's request, "what to assume and what to show". The numeric targets in the theme and the overview deck (loss-rate reduction, expected recovery amount, etc.) are **expectations the customer stated**, and the basis of the current values cannot be verified in the demo either. Deliverables must not state that the demo achieves those numbers.
- Describe effects in 3 parts: ① what the demo shows (the mechanism works and the effect can be measured), ② the hypothesis at scale (if the range the agents cover grows, the effect may appear), ③ the data and method needed to verify the hypothesis (the customer's actual loss rate, number of meters, current detection and response times, etc.).
- When you find information that the work needs but the specification and design do not contain, do not fill it in by guessing; show it to the user. Show ① the missing element, ② why the demo needs it (which function or demo scene would stop), and ③ a default proposal (assumption). Record the user's answer in the deliverable's decision record (D-xx), and propose a source update to the user if one is needed.

## Where to put browser automation (Playwright MCP) output

- When operating the Azure Portal or similar in a browser, create `.playwright-mcp/<short task name>/` per task (lowercase, hyphen-separated; e.g. `portal-test-rg-speech-overview`) and put everything that task produces there (snapshots, screenshots, videos, console logs, the scripts and programs used).
- For anything whose save location can be specified, such as screenshots, specify that folder from the start. Move files that were automatically created directly under `.playwright-mcp/` into that folder at the end of the task.
- `.playwright-mcp/` is excluded by `.gitignore` (because subscription IDs and account names appear on screen). Do not add its files to Git.

## Domain invariants (guardrails)

- Keep consumption data and customer data in the in-country (sovereign) region. Only anonymized aggregates may leave.
- Separate the boundary with the OT (control system) network. Agents do not operate OT directly. Azure does not connect to OT; the utility side (HES/MDMS) pulls the proposals.
- Store raw data separately from AI estimates and proposals, and record decisions, approvals, and execution results in a tamper-proof form.
- Decisions that harm customers, such as disconnection and enforcement, **require human approval** where the rules require it.
- Consumer protection (notice periods, care for vulnerable people) takes precedence over automated processing.
- For control-plane deployments to Azure, tag every resource with `SecurityControl=Ignore` and `CostControl=Ignore` (enforced by a hook; details in `.github/instructions/implementation.instructions.md`).

### Deviations allowed in the demo environment (not allowed in production)

The demo uses only synthetic data and is constrained by the tenant and the build effort, so the following deviations are allowed. In deliverables, record them as "known demo deviations" in decision records (D-xx) and risks (R-xx), and write the production response. No other deviations are allowed.

| Invariant | Deviation in the demo | Response in production |
|---|---|---|
| In-country data residency | Deploy generative AI as Data Zone Standard (inference may be processed within the APAC data zone; there is no India-only data zone). Fabric tenant metadata (permissions, names of workspaces and items, etc.) is placed in the tenant's home region (the demo tenant is in Central US). All storage is in-country. Do not put customer information in Fabric names, descriptions, or query text | Choose a deployment type that meets the data processing location requirements. Use Fabric in a utility tenant whose home region is in-country, or move the home region in-country by remapping the tenant through support |
| Authentication with Entra ID and managed identities | Prioritizing ease of implementation (the user's choice; app registrations can be created in the tenant), use function keys and APIM subscription keys for app-to-app calls. From Eventstream to Event Hubs, managed PEs work only at feature level Basic (shared access keys only), so enable Event Hubs local authentication and use a Listen-only shared access rule on `evh-ingest` (D-55). Store them only in Key Vault or each service's managed connections (Fabric connections, Foundry project connections) | Replace them with Entra ID app registrations and managed identities (turn Event Hubs local authentication back off) |
| Private network (APIM is the only public endpoint) | Publish the review screen with Easy Auth (Entra ID) + IP restrictions (keep the PE too, because there is no path from the operator's device into the private network). Inbound access to the Fabric workspace is public + Entra ID authentication (outbound is private via managed private endpoints; inbound protection needs a tenant setting, so it is not used). Use Log Analytics and Application Insights through public endpoints without an Azure Monitor Private Link Scope (ingestion requires Entra ID authentication; storage is in-country) | Make the review screen private with Entra ID + Conditional Access and a PE, Fabric with workspace Private Link or IP firewall, and Azure Monitor with AMPLS |
| Tamper-proof record | WORM retention of 7 days, no lock | Retention for the statutory period, with a lock |
| Separation of duties (review screen roles) | There are seven roles (app roles), and each should be held by a different person, one role per account. The demo has only one operator account, so all seven roles are assigned to that one account, and a demo-only role switch (`AMA17_ROLE_SWITCH=true`) is used to act out one role at a time. Only roles present in the token can be selected, and the approval record keeps both the real person and the role acted (D-86 in 04) | Use separate accounts (or groups) per role and assign one role per person. Do not use the role switch (leave it unset) |
