# Security policy

This repository is for designing and building the **demo environment** for the Agentic SmartMeter Demo, "Agentic Loss Reduction and Smart Meter Operations for a Power Distribution Utility". It is not a production system. It does not connect to real customer data or real equipment (meters, HES/MDMS, control systems), and uses only synthetic data.

## Safety of this repository (summary)

| Aspect | Status | Evidence |
|---|---|---|
| Secrets | Not stored in the repository. Before a commit, the agent's hook detects them and refuses the write | [.gitignore](.gitignore), [guard.cjs](.github/hooks/scripts/guard.cjs) |
| Source documents | `docs/` holds the theme, the demo specification and design, the overview, the market research and the harness overview. They contain no secrets or customer names. The hook refuses `git add --force` | [docs/](docs/), [guard.cjs](.github/hooks/scripts/guard.cjs) |
| Dependency vulnerabilities | Dependabot alerts and security updates are enabled | "GitHub security settings" below |
| Dependency updates | Dependabot version updates run weekly for Docker, NuGet and GitHub Actions. Python package version updates are turned off, because the demo is built and verified on pinned versions; vulnerable packages are still reported by Dependabot alerts and security updates | [dependabot.yml](.github/dependabot.yml) |
| Static code analysis | CodeQL (security-extended) analyses Python, JavaScript and GitHub Actions. The job runs only while the repository is public | [codeql.yml](.github/workflows/codeql.yml) |
| Azure configuration | As a rule, the only public endpoint is API Management. Azure Policy enforces and audits disabling of public access | [policy.bicep](infra/modules/policy.bicep), [README.md](README.md) |
| Azure threat protection and posture management | Microsoft Defender for Cloud plans are enabled to match the deployed resource types. Three findings remain on the receiving-side resource group (two Medium, one Low), each recorded with its reason and compensating controls | "Microsoft Defender for Cloud" below |
| AI agents | Use only read-only tools. Decisions that harm a customer require human approval and are recorded in a tamper-proof form | [08-governance.md](specs/001-loss-reduction/08-governance.md) |

## GitHub security settings

The following GitHub security features are expected to be enabled while this repository is public. Code scanning, secret scanning, push protection and branch protection need a public repository (or GitHub Advanced Security and a paid plan for a private one), so **enable them right after making the repository public**, then check them with the commands below.

| Feature | Setting |
|---|---|
| Dependency graph | Enabled |
| Dependabot alerts | Enabled |
| Dependabot security updates (automatic fix PRs) | Enabled |
| Dependabot version updates | Configured in [dependabot.yml](.github/dependabot.yml): Docker (major version updates of the Python base image are ignored), NuGet and GitHub Actions. pip is listed but all version updates are ignored |
| Code scanning (CodeQL) | Python, JavaScript and GitHub Actions analysed by [codeql.yml](.github/workflows/codeql.yml) (skipped while the repository is private) |
| Secret scanning | Enabled |
| Push protection | Enabled |
| Private vulnerability reporting | Enabled ("Report a vulnerability" on the Security tab) |
| Branch protection or rulesets | Force push and deletion of `main` are prohibited |

### How to check the settings

Run the following GitHub CLI commands to check the settings above (`OWNER/REPO` is this repository).

```powershell
gh api repos/OWNER/REPO --jq '.security_and_analysis'      # Secret scanning, Push protection, etc.
gh api repos/OWNER/REPO/vulnerability-alerts -i            # 204 means Dependabot alerts are enabled
gh api repos/OWNER/REPO/automated-security-fixes           # enabled: true means Dependabot security updates are enabled
gh api repos/OWNER/REPO/dependabot/alerts --jq 'length'    # number of open Dependabot alerts
gh api repos/OWNER/REPO/code-scanning/alerts --jq 'length' # number of open Code scanning alerts
gh api repos/OWNER/REPO/private-vulnerability-reporting    # enabled: true means private vulnerability reporting is enabled
```

### Checklist for each release

- [ ] All the features in the table above are enabled (after a change of visibility, check again).
- [ ] Secret scanning reports 0 open alerts, including the history.
- [ ] Dependabot reports no open alerts of severity high or above.
- [ ] The latest CodeQL analysis succeeds with 0 alerts of severity high or above.
- [ ] No real customer data, subscription IDs, tenant IDs or keys appear in files, run records (`tests/integration/e2e/records/`) or evaluation reports (`evals/reports/`).

## Scope

| Target | Contents |
|---|---|
| In scope | `.github/` (agents, skills, hooks, workflows), `src/` (app and agent implementation), `infra/` (IaC and scripts), `tests/`, `evals/` (evaluation harness), `specs/` (design deliverables), `docs/` (source documents) |
| Out of scope | Operation of the Azure resources temporarily created for the demo themselves, and vulnerabilities in the dependent services themselves (Azure, GitHub, etc.) |

Report vulnerabilities in dependent services to each service's contact.

## How to report a vulnerability

**Do not post in public Issues, Pull Requests, or Discussions.** Report through **"Report a vulnerability" on the Security tab** of this repository (Private vulnerability reporting). If that is not available, contact the maintainer ([@akkoike](https://github.com/akkoike)) privately through GitHub.

Include the following information as far as you can.

- Affected files or components, and the commit (or branch)
- Reproduction steps or a proof of concept (do not include real personal information or secrets)
- Expected impact (information leakage, privilege escalation, guardrail bypass, etc.)
- Any proposed workaround

## Response process

| Stage | Contents | Target |
|---|---|---|
| Receipt | Acknowledge receipt of the report | Within 5 business days |
| Assessment | Check reproducibility, scope of impact, and severity, and communicate the response plan | Within 10 business days of receipt |
| Fix | Create a fix and, if needed, delete and recreate demo environment resources | Adjusted to severity |
| Disclosure | After the fix, disclose the details in coordination with the reporter | After the fix |

Because this repository is maintained by an individual, the targets are best-effort.

## Security policy of this repository

### Secrets

- Connection strings, keys, passwords, and certificates are not committed. `.gitignore` excludes `.env`, `*.pem`, `*.key`, `*.pfx`, `local.settings.json`, `.azure/`, `*.tfstate`, `environment.local.ps1`, and so on.
- Personal values needed at deployment (subscription and tenant IDs, allowed IPs, user object IDs, etc.) are kept in your Git-ignored `environment.local.ps1` (template: [environment.example.ps1](environment.example.ps1)) and passed as environment variables; they are not written to tracked files ([main.bicepparam](infra/main.bicepparam)).
- The agent hook ([guard.cjs](.github/hooks/scripts/guard.cjs)) refuses the following operations.
  - Writing strings that look like passwords or API keys
  - `git add --force` (ignoring `.gitignore`) and `git push --force`
- If a secret is committed by mistake, **first revoke and reissue the credential**, then remove it from the history.

### Azure (demo environment)

- Resources are placed in Indian regions (the receiving side in South India; Fabric and the mock side in Central India), and only synthetic data (fictitious meter readings and customer information) is used.
- The only API exposed to the internet is API Management (mutual TLS, IP restrictions, XML schema validation). Storage, Key Vault, Event Hubs, Cosmos DB, AI Search, Functions, and Foundry have public access disabled and are reached through Private Endpoints.
- Azure Policy assigns disabling of public access (Deny or Audit), allowed regions, required tags, and diagnostic settings ([policy.bicep](infra/modules/policy.bicep)).
- Authentication is based on Microsoft Entra ID and managed identities, and secrets are kept in Key Vault or in each service's managed connection ([implementation.instructions.md](.github/instructions/implementation.instructions.md)).
- Azure does not connect to OT (control systems). Proposals are retrieved from the API by the utility side (in the demo, the mock HES/MDMS).

#### Microsoft Defender for Cloud

This is the state checked through the Azure APIs on 2026-11-29. The scope is the receiving-side resource group (`AMA-17-Dev-rg`), which is the system scope intended for production. The mock side (HES/MDMS), the appendix (avatar), and test resource groups are outside that scope, so some of their recommendations are exempted as accepted risk (Waiver).

**Recommended plans and settings**

| Target resources | Plan | Settings |
|---|---|---|
| Whole subscription | Defender CSPM | Sensitive data discovery, API posture, agentless scanning, and more. The secure score is evaluated against the Microsoft cloud security benchmark |
| Functions, App Service (review screen) | Defender for App Service | Default |
| Storage (proposal and audit records, Functions runtime) | Defender for Storage | On-upload malware scanning, sensitive data discovery |
| Key Vault | Defender for Key Vault | Billed per key vault |
| Cosmos DB | Defender for Azure Cosmos DB | Default |
| Azure Resource Manager | Defender for Resource Manager | Billed per subscription |
| API Management | Defender for APIs (P1) | The ingest (`ama17-ingest`) and proposal (`ama17-proposals`) APIs are onboarded |
| Foundry (generative AI) | Defender for AI Services | Prompt evidence, sharing with Microsoft Purview |
| Containers (mock-side images) | Defender for Containers | Container registry vulnerability assessment |

Notifications: a security contact (email) is registered. Alerts of High severity and above are emailed to the contact and to the subscription owners (Owner). The Servers, SQL, and open-source database plans are also on, but the demo has no resources for them.

**Findings**

The receiving side has 102 recommendation assessments: 98 healthy, 3 open findings, and 1 not applicable (DDoS Protection, disabled by policy). There are no security alerts. Each of the three open findings is kept after reviewing its reason and compensating controls.

| Severity | Recommendation | Target | Why it is not remediated, and the compensating controls | Production |
|---|---|---|---|---|
| Medium | API Management should disable public network access to the service configuration endpoints | API Management | APIM is the only public entry point, receiving data from the mock HES. Disabling public access would stop ingestion. Instead, it is protected by a source IP allow list, mutual TLS (client certificate thumbprint), subscription keys, rate limiting (60 calls per minute per subscription), a body size limit (1 MB), and validation against the CIM XML schema ([ingest-api.xml](infra/apim/policies/ingest-api.xml), [proposals-api.xml](infra/apim/policies/proposals-api.xml)). Backend services (Event Hubs, Functions) are reached over private connections | Make the entry point private over a dedicated line or VPN with the utility's HES/MDMS, or put Front Door Premium with WAF in front |
| Medium | Key vaults should have deletion protection enabled | Key Vault | The demo environment is deleted and rebuilt many times for restore and reproduction. Purge protection cannot be turned off once enabled and blocks re-creating a vault with the same name during the retention period, so it is intentionally left off. Soft delete (7-day retention) is enabled ([key-vault.bicep](infra/modules/key-vault.bicep)) | Enable purge protection |
| Low | Virtual networks should be protected by Azure Firewall | Virtual network | Azure Firewall is billed continuously (Standard in South India is USD 1.25 per hour for the deployment alone, about USD 910 per month, at public prices on 2026-11-29; data processing is billed separately at USD 0.016 per GB). The demo relies on NSGs and private connections through private endpoints instead | Decide on adoption based on outbound control and inspection requirements |

#### Deviations accepted in the demo

Because of the build effort and tenant constraints, the demo accepts the following deviations. They are not accepted in production. Details are in [04-architecture-review.md](specs/001-loss-reduction/04-architecture-review.md) and [08-governance.md](specs/001-loss-reduction/08-governance.md).

| Item | Handling in the demo | Production counterpart |
|---|---|---|
| Authentication between apps | Uses function keys, APIM subscription keys, and a listen-only shared access policy on Event Hubs (stored in Key Vault or a managed connection) | Replace with Entra ID app registrations and managed identities |
| Exposure | The review screen is exposed with Entra ID authentication + IP restrictions. Fabric and Azure Monitor are used through public endpoints + Entra ID authentication | Use Private Link and Conditional Access for a private network |
| Data processing location | Generative AI uses Data Zone Standard (may be processed within APAC). Fabric metadata is stored in the tenant's home region | Use a deployment type and tenant that meet the processing-location requirements |
| Tamper-proof record | WORM retention of 7 days, without a lock | Retention for the statutory period, with a lock |

### AI agents

- Agents are given only read-only tools. Decisions that harm a customer, such as disconnection or enforcement, require human approval.
- Content Safety (including prompt injection protection) is applied to the generative AI's input and output, and the output is validated against schemas and rules.
- Decisions, approvals, and execution results are recorded in a tamper-proof form (WORM storage).

### Reports especially welcome

- Steps that bypass the guardrails above (human approval, OT boundary, data location)
- Steps that slip past the checks in the hooks (`guard.cjs`, `azure-tags.cjs`)
- Steps by which prompt injection makes an agent perform unauthorised operations or disclose information
- Secrets or personal information contained in the repository or its history
