# Agentic Smart Meter Operations: Loss Reduction for a Power Distribution Utility (Demo)

This repository is the public submission of theme 17 of the Azure Master Architect (AMA) capstone, "Agentic Loss Reduction and Smart Meter Operations for a Power Distribution Utility". Inside the repository the project is called **AMA-17**, and Azure resource names use the prefix `ama17`.

A demo environment on Azure in which five AI agents help a power distribution utility reduce energy losses and run smart meter operations. Meter data flows from a simulated field system through API Management and Event Hubs into Microsoft Fabric. Agents in Azure AI Foundry propose actions, and an operator approves or rejects each proposal on a review screen. Every decision is kept in a tamper-proof record.

You can build the whole environment in your own Azure subscription by giving instructions to GitHub Copilot Chat in VS Code. Copilot runs the deployment scripts, shows you each plan, and changes nothing until you approve.

> All data in this repository is synthetic. Nothing here is a real customer, meter, or utility.

## Quick start

1. Check the [prerequisites](SETUP-AND-DEPLOYMENT.md#2-prerequisites-accounts-and-permissions): a GitHub Copilot license, Owner (or equivalent) on an Azure subscription, permission to create Entra ID app registrations, a Fabric-enabled tenant with the tenant setting "Service principals can use Fabric APIs", and GPT-5.4 model availability in South India.
2. [Install the tools](SETUP-AND-DEPLOYMENT.md#3-install-the-tools) on Windows: VS Code, PowerShell 7, Azure CLI with Bicep, Python 3.13, Node.js LTS and Git.
3. [Set up VS Code](SETUP-AND-DEPLOYMENT.md#4-set-up-vs-code): the extensions, PowerShell 7 as the default terminal, and the MCP servers in [`.vscode/mcp.json`](.vscode/mcp.json).
4. [Prepare the repository](SETUP-AND-DEPLOYMENT.md#5-prepare-the-repository): clone it, create the Python 3.13 virtual environment `.venv`, run the unit tests, and sign in to Azure with a user account.
5. **Fill in your environment settings.** Copy [`environment.example.ps1`](environment.example.ps1) to `environment.local.ps1` (Git-ignored), enter your subscription name and ID, tenant ID, user principal name, resource group names and allowed IP addresses, and load it in every terminal with `. .\environment.local.ps1` ([6.3](SETUP-AND-DEPLOYMENT.md#63-passing-values-safely)).
6. Read [How to work with GitHub Copilot Chat](SETUP-AND-DEPLOYMENT.md#6-how-to-work-with-github-copilot-chat), and review the [configuration before the first deployment](SETUP-AND-DEPLOYMENT.md#7-configuration-before-the-first-deployment) (your tags and globally unique names).
7. Open Copilot Chat in **agent mode**, select the **`implementer`** agent, and follow [Deploy step by step with Copilot Chat](SETUP-AND-DEPLOYMENT.md#8-deploy-step-by-step-with-copilot-chat).
8. [Verify](SETUP-AND-DEPLOYMENT.md#9-verification) the environment, then sign in to the review screen. All meters start in the normal state; inject scenarios from the simulated field system's screen to make the agents produce proposals.
9. Optional: deploy the [guide avatar](appendix/avatar-qa/README.md), which answers spoken questions about this project.

The full guide is [SETUP-AND-DEPLOYMENT.md](SETUP-AND-DEPLOYMENT.md).

## How the deployment works

You deploy in stages, in the order of the guide. For each stage, the guide gives an example prompt and the scripts Copilot is expected to run (under [`infra/scripts/`](infra/scripts/)).

| Guide section | What it does | Main scripts |
|---|---|---|
| [8.0](SETUP-AND-DEPLOYMENT.md#80-pre-flight-checks-read-only) | Read-only pre-flight checks: sign-in, resource providers, quota and model availability | — |
| [8.1](SETUP-AND-DEPLOYMENT.md#81-resource-groups), [8.2](SETUP-AND-DEPLOYMENT.md#82-foundation-infrastructure-bicep) | Resource groups, then the foundation infrastructure with Bicep (network, private endpoints, API Management, Event Hubs, Functions, Foundry, storage, monitoring, Azure Policy) | `3a-resource-groups.ps1`, `3a-deploy.ps1` |
| [8.3](SETUP-AND-DEPLOYMENT.md#83-mutual-tls-for-the-simulated-field-system)–[8.5](SETUP-AND-DEPLOYMENT.md#85-review-screen-sign-in-easy-auth) | Mutual TLS certificates for the simulated field system, the inbound API, and Entra ID sign-in for the review screen | `3c-mtls.ps1`, `3c-easyauth-app.ps1`, `3a-deploy.ps1` |
| [8.6](SETUP-AND-DEPLOYMENT.md#86-fabric-workspace-and-ingest-path), [8.7](SETUP-AND-DEPLOYMENT.md#87-historical-data-30-days) | Fabric workspace, items, ingest path and permissions; 30 days of historical data. Includes the only manual key entry: you create the Event Hubs connection in the Fabric portal | `3e-fabric-*.ps1`, `3f-fabric-permissions.ps1` |
| [8.8](SETUP-AND-DEPLOYMENT.md#88-simulated-field-system-and-application-code) | Simulated field system (with Entra ID sign-in to its screen) and application code (agent runner, proposal API, review screen) | `3b-mock-image.ps1`, `3c-mock-easyauth-app.ps1`, `3b-app-code.ps1`, `3c-app-keys.ps1` |
| [8.9](SETUP-AND-DEPLOYMENT.md#89-agents-in-foundry) | The five agents in Foundry | `3d-foundry-agents.ps1` |
| [8.10](SETUP-AND-DEPLOYMENT.md#810-path-from-fabric-to-the-agents-alerts-daily-pipeline-and-demo-reset) | Path from Fabric to the agents, alerts, daily pipeline and demo reset | `3e-fabric-runner-path.ps1`, `3e-fabric-run-agent.ps1`, `3e-fabric-alerts.ps1`, `3e-fabric-reset.ps1` |
| [8.11](SETUP-AND-DEPLOYMENT.md#811-demo-data), [9](SETUP-AND-DEPLOYMENT.md#9-verification) | Demo data and smoke tests | `3g-demo-data.ps1`, `3h-smoke.ps1` |

Every stage follows the same loop:

1. **Plan.** Copilot runs the script with `-Plan` (for Bicep, `what-if`) and shows you what will change.
2. **Approve.** Nothing is created or changed until you approve the plan.
3. **Apply.** Copilot runs the script.
4. **Verify.** Copilot runs the script with `-Verify` and reports the result.

Values that must not be committed, such as your subscription and tenant IDs, allowed IP addresses, user names and object IDs, are kept in your Git-ignored `environment.local.ps1` and passed as environment variables at deployment time ([6.3 Passing values safely](SETUP-AND-DEPLOYMENT.md#63-passing-values-safely)). Never paste keys or passwords into the chat.

The harness in [`.github/`](.github/) adds agents, skills, the `/implement` and `/status` prompts, and safety hooks to Copilot. For example, the hooks refuse untagged Azure deployments, strings that look like secrets, and forced pushes ([4.4](SETUP-AND-DEPLOYMENT.md#44-what-the-repository-adds-to-copilot)).

### After deployment

| Task | Guide |
|---|---|
| Start and stop, reset the demo data, rotate certificates and keys | [10. Day-to-day operations](SETUP-AND-DEPLOYMENT.md#10-day-to-day-operations) |
| Apply code or infrastructure changes | [11. Updating an existing environment](SETUP-AND-DEPLOYMENT.md#11-updating-an-existing-environment) |
| Delete everything | [12. Removing the environment](SETUP-AND-DEPLOYMENT.md#12-removing-the-environment) |
| Something does not work | [13. Troubleshooting](SETUP-AND-DEPLOYMENT.md#13-troubleshooting) |

### Cost

The environment costs about **USD 1,440 per month** when API Management runs all the time and Fabric (F8) runs only on weekdays from 9:00 to 20:00. This is an estimate from list prices, not a quote; see [05-plan.md](specs/001-loss-reduction/05-plan.md). Pause the environment when you are not using it (`demo-power.ps1 -Action Stop` suspends the Fabric capacity), and [remove the environment](SETUP-AND-DEPLOYMENT.md#12-removing-the-environment) when you are done. Copilot does not delete resources; you run the deletions yourself. The cost workbook in Azure Monitor shows the model cost per reconciliation run and per proposal.

## What gets deployed

| Role | Main service | Region |
|---|---|---|
| The only public API entry point (mutual TLS, XML schema validation, conversion to JSON) | Azure API Management | South India |
| Inbound buffer (closed network) | Azure Event Hubs | South India |
| Storage, analytics and alerts (real-time database, Lakehouse Bronze/Silver/Gold, pipelines, Activator) | Microsoft Fabric | Central India |
| Five agents (read-only tools only) | Azure AI Foundry Agent Service | South India |
| Agent runner and proposal API (closed network) | Azure Functions | South India |
| Tamper-proof record | Azure Storage (immutability policy) | South India |
| Operator's review screen | Azure App Service | South India |
| Monitoring and tracing (cost workbook, health workbook) | Application Insights, Log Analytics, Azure Monitor workbooks | South India |
| Simulated field system (HES/MDMS) | Azure Container Apps | Central India |

### The five agents

| Agent | Job | Autonomy |
|---|---|---|
| A-01 Loss check | Daily energy reconciliation per feeder and transformer; proposes investigating areas that got worse | Reconciliation runs autonomously; proposals need approval |
| A-02 Theft pattern | Creates an evidenced case only when at least two warning signs agree | Each case is decided one by one by a person |
| A-03 Prepaid | Low-balance notices in the customer's language, with care for protected customers | Advance notice of disconnection and disconnection are approved one by one |
| A-04 Power cut | Groups outages from meter signals and proposes dispatch with scope and priority | Needs approval |
| A-05 Payment reminder | Reminders and installment plans within approved conditions | Needs approval |

Generative AI never calculates the numbers; code does, and the agents only explain and draft text. Outputs are checked by guardrails and Azure AI Content Safety before an operator sees them. Details are in [src/agentrun/README.md](src/agentrun/README.md).

### Access to the screens

Only API Management is reachable from the internet. All other services have public access disabled and are reached through private endpoints, which Azure Policy enforces ([infra/modules/policy.bicep](infra/modules/policy.bicep)).

| Screen | Use | Access control |
|---|---|---|
| Review screen (App Service) | Look at the evidence for a proposal, then approve or reject it | Entra ID sign-in (allowed users only) and allowed IP addresses only (`AMA17_REVIEW_IPS`) |
| Fabric portal | Look at the received data, the Lakehouse, pipelines and alerts | Entra ID sign-in and workspace roles |
| Foundry portal | Look at agent definitions and run traces | Entra ID sign-in and RBAC. Closed by default; opened for an allowed IP (`AMA17_FOUNDRY_TEST_IPS`) only while checking |

The allowed IP address must be the source address that Azure sees. On a corporate network it can differ from what an external lookup site shows.

## What this demo is, and is not

- It is a demo (mock environment) that shows what we assume and what we can show for a utility's request. It uses synthetic data only.
- The numeric targets in the theme (such as a lower loss rate or better collection) are the customer's expectations. The demo does not claim to achieve them. It shows that the mechanism works and that its effect can be measured; testing the effect at scale needs the utility's real data.
- Decisions that affect a customer (advance notice of disconnection, enforcement cases, and so on) are always approved by a person first. The cloud never operates field equipment; the field system pulls only what has been approved.
- Because of build effort and tenant constraints, the demo accepts some deviations that are not allowed in production: the generative AI deployment type (Data Zone Standard), key-based authentication for some app-to-app calls, the review screen exposed with sign-in and an IP allow list, and a short record retention period. Each one, and its production counterpart, is listed in [04-architecture-review.md](specs/001-loss-reduction/04-architecture-review.md) and [08-governance.md](specs/001-loss-reduction/08-governance.md).

## Learn more

| Document | Content |
|---|---|
| [SETUP-AND-DEPLOYMENT.md](SETUP-AND-DEPLOYMENT.md) | Setup and deployment guide |
| [whitepaper.md](whitepaper.md) | Whitepaper: the Bounded Agency pattern ("code calculates, AI explains, people decide, the field executes"), with the evidence, trade-offs and lessons learned |
| [appendix/QA.md](appendix/QA.md) | 67 anticipated questions and answers about the demo architecture, in 16 categories |
| [SECURITY.md](SECURITY.md) | Security policy and how to report a vulnerability |
| [specs/001-loss-reduction/](specs/001-loss-reduction/) | The 8-step design: problem, specification, specification analysis, architecture review, plan, tasks, evaluation, governance |
| [docs/](docs/) | Source documents: theme, demo specification and design, overview, market research, harness overview |

## Repository structure

| Path | Content |
|---|---|
| [`environment.example.ps1`](environment.example.ps1) | Template of your environment settings (subscription, tenant, account, resource groups, allowed IPs). Copy it to `environment.local.ps1` |
| [`src/`](src/) | Apps: agent runner (`agentrun`), proposal API (`propapi`), review screen (`review`), simulated field system (`mock`), Fabric item definitions (`fabric`), synthetic data generator (`data`) |
| [`infra/`](infra/) | Bicep, and the deployment and operations scripts |
| [`tests/`](tests/) | Unit, contract, integration and E2E tests, and their run records |
| [`evals/`](evals/) | Evaluation harness for the agents |
| [`.github/`](.github/) | The 8-step harness for GitHub Copilot (agents, skills, instruction files, hooks) |
| [`appendix/`](appendix/) | Optional: a guide avatar that answers spoken questions about this project (Voice Live, Container Apps, Azure AI Search) |
