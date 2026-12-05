# Setup and Deployment Guide

This guide explains how to prepare a workstation and deploy the AMA-17 demo environment to **your own Azure subscription and Microsoft Fabric tenant** by giving instructions to **GitHub Copilot Chat in VS Code**.

How the work is shared:

- **You** install the tools, sign in, decide which values to use (IP addresses, users), read every plan, and approve each change.
- **GitHub Copilot Chat** (agent mode, with the `implementer` agent of this repository) runs the deployment scripts in [infra/scripts/](infra/scripts/) step by step, shows you the `-Plan` and `what-if` results, waits for your approval, applies the change, and checks it with `-Verify`.
- **The repository harness** ([.github/](.github/)) keeps Copilot on rails: instruction files and skills define the conventions, and hooks block unsafe commands (for example deployments without the required tags, secrets written into files, or `git push --force`).

Ground rules:

- All data is synthetic. Do not put real customer data into any part of this environment.
- Every script supports `-Plan` (show what would change; no changes) and, where relevant, `-Verify` (read-only checks; exit code 1 on failure). Copilot runs `-Plan` first and changes nothing until you approve. The scripts are idempotent, so a failed step can be run again.
- Every script checks that the Azure CLI is signed in to the expected subscription, tenant and user account, and stops without changes if it is not.
- Values that must not be committed (subscription and tenant IDs, IP addresses, user principal names, object IDs) are kept in your Git-ignored copy of [environment.example.ps1](environment.example.ps1) and loaded into the terminal as variables. Generated values are written to `.azure/<env>/` (Git-ignored). **Never paste keys, connection strings or passwords into the chat.**

## Contents

1. [What gets deployed](#1-what-gets-deployed)
2. [Prerequisites: accounts and permissions](#2-prerequisites-accounts-and-permissions)
3. [Install the tools](#3-install-the-tools)
4. [Set up VS Code](#4-set-up-vs-code)
5. [Prepare the repository](#5-prepare-the-repository)
6. [How to work with GitHub Copilot Chat](#6-how-to-work-with-github-copilot-chat)
7. [Configuration before the first deployment](#7-configuration-before-the-first-deployment)
8. [Deploy step by step with Copilot Chat](#8-deploy-step-by-step-with-copilot-chat)
9. [Verification](#9-verification)
10. [Day-to-day operations](#10-day-to-day-operations)
11. [Updating an existing environment](#11-updating-an-existing-environment)
12. [Removing the environment](#12-removing-the-environment)
13. [Troubleshooting](#13-troubleshooting)
14. [Reference: environment variables and generated files](#14-reference-environment-variables-and-generated-files)

## 1. What gets deployed

| Resource group | Region | Content |
|---|---|---|
| `AMA-17-Dev-rg` (default; set another name in `AMA17_RG`) | South India | API Management (the only public API), Event Hubs, Foundry (account, project, GPT-5.4 and GPT-5.4 mini as Data Zone Standard), Content Safety, AI Search, Cosmos DB, Storage (tamper-proof records, agent storage), 2 Function apps (agent runner, proposal API), App Service (review screen), Key Vault, Log Analytics, Application Insights (365-day retention), Azure Backup vault (daily off-site backup of the tamper-proof records, kept 90 days), 2 Azure Monitor workbooks, private endpoints and private DNS, Azure Policy assignments. Also the Fabric capacity resource (F8) |
| `AMA-17-Dev-Moc-rg` (default; `AMA17_MOCK_RG`) | Central India | Simulated field system (HES/MDMS): Container Apps environment and jobs, Container Registry, Storage, Key Vault, NAT Gateway with a static public IP, managed identity |
| Fabric workspace `ws-ama17-dev-inc` | Central India (capacity region) | Eventstream, Eventhouse and KQL database, Lakehouse (Bronze/Silver/Gold), notebooks, pipelines, Activator, managed private endpoints |

The infrastructure is defined in [infra/main.bicep](infra/main.bicep) and [infra/modules/](infra/modules/). The reasons for the region split, and the accepted demo deviations with their production counterparts, are in [specs/001-loss-reduction/04-architecture-review.md](specs/001-loss-reduction/04-architecture-review.md) and [specs/001-loss-reduction/08-governance.md](specs/001-loss-reduction/08-governance.md).

## 2. Prerequisites: accounts and permissions

### GitHub

| Requirement | Why |
|---|---|
| A GitHub account with a **GitHub Copilot** license (Copilot Pro, Business or Enterprise) | Copilot Chat in agent mode, custom agents, prompt files and MCP servers |
| If your organization manages Copilot: the policies that allow agent mode and MCP servers are enabled | Otherwise agent mode or the MCP tools are not available |

### Azure and Microsoft Entra ID

| Requirement | Why |
|---|---|
| An Azure subscription where you are **Owner** (or Contributor + User Access Administrator + Resource Policy Contributor) | The Bicep creates role assignments and Azure Policy assignments and exemptions |
| Resource providers registered: `Microsoft.ApiManagement`, `Microsoft.EventHub`, `Microsoft.CognitiveServices`, `Microsoft.Search`, `Microsoft.DocumentDB`, `Microsoft.Storage`, `Microsoft.Web`, `Microsoft.App`, `Microsoft.ContainerRegistry`, `Microsoft.KeyVault`, `Microsoft.Network`, `Microsoft.OperationalInsights`, `Microsoft.Insights`, `Microsoft.Fabric`, `Microsoft.ManagedIdentity`, `Microsoft.PolicyInsights`, `Microsoft.DataProtection` | Deployment fails on unregistered providers. Copilot can check and register them for you (see 8.0) |
| Quota and model availability in South India for GPT-5.4 and GPT-5.4 mini (Data Zone Standard), Foundry Agent Service and Content Safety | These are the reason the receiving side is in South India. Copilot can check them with the Azure MCP server (see 8.0) |
| Permission to create app registrations in the tenant | The review screen signs users in with Easy Auth through an app registration |
| The object IDs of the users who will sign in to the review screen, approve proposals, and act as review screen administrators | Passed as environment variables; see [section 14](#14-reference-environment-variables-and-generated-files) |

### Microsoft Fabric

| Requirement | Why |
|---|---|
| A Fabric-enabled tenant (sign up for Fabric if the tenant has not used it before; otherwise the capacity deployment returns `Unauthorized`) | The F8 capacity is created by Bicep |
| You are the capacity administrator (defaults to the signed-in user; see `AMA17_FABRIC_ADMIN`) | Workspace creation and assignment to the capacity |
| Fabric tenant setting **"Service principals can use Fabric APIs"** enabled for the managed identities of the two Function apps (set by a Fabric administrator) | The agent runner and the proposal API read the Lakehouse and the Eventhouse with their managed identities |

Workspace-level inbound protection needs another tenant setting that only a Fabric administrator can turn on. The demo does not use it (an accepted deviation).

## 3. Install the tools

The scripts run on **Windows** with PowerShell 7. Install the latest stable release of each tool unless a specific version is stated. The commands use `winget` (built into Windows 10 and 11); run them in a terminal, then **open a new terminal** so that `PATH` is refreshed.

| Tool | Version | Used for | Install |
|---|---|---|---|
| Visual Studio Code | Latest stable | Editor and GitHub Copilot Chat | `winget install -e --id Microsoft.VisualStudioCode` |
| PowerShell | Latest 7.x (7.4 or later) | All deployment and operations scripts (Windows PowerShell 5.1 is not enough) | `winget install -e --id Microsoft.PowerShell` |
| Azure CLI | Latest | Deployments and all Azure calls | `winget install -e --id Microsoft.AzureCLI` |
| Bicep CLI (through the Azure CLI) | Latest | Building and deploying [infra/main.bicep](infra/main.bicep) | `az bicep install`, later `az bicep upgrade` |
| Python | **3.13** (latest 3.13.x) | The shared virtual environment `.venv`. The Function apps run Python 3.13 and [3b-app-code.ps1](infra/scripts/postdeploy/3b-app-code.ps1) packages Linux wheels for 3.13, so use 3.13 rather than a newer minor version | `winget install -e --id Python.Python.3.13` |
| Node.js | Latest LTS | `npx` starts the MCP servers in [.vscode/mcp.json](.vscode/mcp.json), and the harness hooks in [.github/hooks/](.github/hooks/) run with `node` | `winget install -e --id OpenJS.NodeJS.LTS` |
| Git | Latest | Cloning; the commit hash is part of the mock image tag | `winget install -e --id Git.Git` |
| GitHub CLI | Latest (optional) | Repository operations from the terminal | `winget install -e --id GitHub.cli` |
| .NET SDK | 10 (optional) | Only for the API Management policy harness and the contract tests; skipped if missing | `winget install -e --id Microsoft.DotNet.SDK.10` |

Container images are built in Azure with ACR Tasks, so Docker is not needed on the workstation.

Check the installation in a new PowerShell 7 terminal:

```powershell
$PSVersionTable.PSVersion   # 7.4 or later
az version
az bicep version
py -3.13 --version          # Python 3.13.x
node --version; npx --version
git --version
```

## 4. Set up VS Code

### 4.1 Extensions

Install these extensions (Extensions view, or `code --install-extension <ID>`). When you open the folder, VS Code also offers them from [.vscode/extensions.json](.vscode/extensions.json) ("Install workspace recommended extensions"):

| Extension | ID | Why |
|---|---|---|
| GitHub Copilot Chat | `GitHub.copilot-chat` | Chat, agent mode, custom agents, prompt files, MCP |
| PowerShell | `ms-vscode.powershell` | Running and reading the deployment scripts; set PowerShell 7 as the default terminal |
| Python | `ms-python.python` | Selecting the `.venv` interpreter and running tests |
| Pylance | `ms-python.vscode-pylance` | Python language support (also exposes the Pylance MCP tools to Copilot) |
| Bicep | `ms-azuretools.vscode-bicep` | Bicep language support and the Bicep MCP tools (resource schemas, best practices, build) for Copilot |
| GitHub Copilot for Azure | `ms-azuretools.vscode-azure-github-copilot` | Azure skills and tools in Copilot Chat (quota, deployment and diagnostics guidance) |
| Azure Resources | `ms-azuretools.vscode-azureresourcegroups` | Azure sign-in in VS Code and a view of the deployed resource groups |
| Azure Functions | `ms-azuretools.vscode-azurefunctions` | Optional: browsing the two Function apps |

```powershell
'GitHub.copilot-chat','ms-vscode.powershell','ms-python.python','ms-python.vscode-pylance',
'ms-azuretools.vscode-bicep','ms-azuretools.vscode-azure-github-copilot','ms-azuretools.vscode-azureresourcegroups' |
  ForEach-Object { code --install-extension $_ }
```

Then sign in to GitHub (Accounts menu, bottom left) so that Copilot is active, and sign in to Azure with the Azure Resources extension.

### 4.2 Default terminal

Copilot runs commands in the VS Code integrated terminal, and the scripts need PowerShell 7. Open the Command Palette (`Ctrl+Shift+P`) > **Terminal: Select Default Profile** > **PowerShell** (the `pwsh.exe` entry, not "Windows PowerShell").

### 4.3 MCP servers

The workspace file [.vscode/mcp.json](.vscode/mcp.json) defines the MCP servers that Copilot uses in this repository. They start with `npx` (Node.js) or over HTTP; no API keys are stored in the file.

| Server | Type | What Copilot uses it for |
|---|---|---|
| `microsoft-learn` | HTTP (`https://learn.microsoft.com/api/mcp`) | Looking up current Azure, Fabric and SDK documentation before writing or changing code |
| `azure` | `npx @azure/mcp@latest` | Read-only lookups in your subscription: subscriptions and resource groups, quota and model availability, Bicep schemas, best practices, monitoring. Signs in with your Azure CLI or VS Code credentials. The `implementer` agent is given only `azure/bicepschema` and `azure/get_azure_bestpractices`; changes are always made with the Azure CLI, which the hooks can inspect |
| `playwright` | `npx @playwright/mcp` (pinned version) | Optional: browser automation for the Azure, Fabric and Foundry portals (screenshots, checking screens). Uses [.vscode/playwright-mcp.config.json](.vscode/playwright-mcp.config.json) (English locale). Output goes to `.playwright-mcp/<task name>/`, which is Git-ignored because portal pages show subscription IDs |
| `workiq` | `npx @microsoft/workiq@latest` | Optional: Microsoft 365 work context. Not needed for deployment; you can leave it stopped |

To start them:

1. Open the repository folder in VS Code and trust the workspace.
2. Open [.vscode/mcp.json](.vscode/mcp.json) and select **Start** above each server you want, or run **MCP: List Servers** from the Command Palette.
3. Approve the trust prompt for each server. The first start downloads the npm packages and can take a minute.
4. In the Chat view, open the tools picker (the tools icon in agent mode) and confirm that the tools of `microsoft-learn` and `azure` are listed and enabled.

The Bicep and Pylance extensions add their own MCP tools automatically; they do not need entries in `mcp.json`.

### 4.4 What the repository adds to Copilot

Nothing to install; VS Code picks these up when the folder is opened:

| Path | Content |
|---|---|
| [.github/copilot-instructions.md](.github/copilot-instructions.md) | Rules that apply to every request (regions, invariants, demo deviations) |
| [.github/instructions/](.github/instructions/) | Conventions loaded for matching files (Bicep, implementation, evals, specs) |
| [.github/agents/](.github/agents/) | Custom agents. **`implementer`** owns implementation and deployment |
| [.github/skills/](.github/skills/) | Procedures used by the agents (for deployment: `implementation`) |
| [.github/prompts/](.github/prompts/) | Prompt files: **`/implement`** (implement or deploy the next task) and **`/status`** (progress and next move; `verify` also runs read-only checks on Azure) |
| [.github/hooks/harness.json](.github/hooks/harness.json) | Hooks run with Node.js: a session-start progress summary, a guard that denies unsafe commands and edits, and an audit log in `.github/hooks/logs/` (Git-ignored) |

## 5. Prepare the repository

Do these steps yourself in the VS Code terminal (PowerShell 7), or ask Copilot to do them (see the example prompt below).

1. Clone the repository (or your fork) and open it in VS Code:

   ```powershell
   git clone https://github.com/<owner>/Agentic-SmartMeter-Operations.git
   cd Agentic-SmartMeter-Operations
   code .
   ```

2. If the repository path contains non-ASCII characters (for example a localized OneDrive folder), create a junction with an ASCII path and open that instead. Some native Python wheels fail on non-ASCII paths, and [3d-foundry-agents.ps1](infra/scripts/postdeploy/3d-foundry-agents.ps1) prefers this junction when it exists:

   ```powershell
   New-Item -ItemType Junction -Path "$env:USERPROFILE\ama17-repo" -Target (Get-Location).Path
   code "$env:USERPROFILE\ama17-repo"
   ```

3. Create the shared virtual environment at the repository root. The scripts look for `.venv\Scripts\python.exe`:

   ```powershell
   py -3.13 -m venv .venv
   .venv\Scripts\python -m pip install --upgrade pip
   .venv\Scripts\python -m pip install -r requirements-dev.txt
   ```

   Then select it in VS Code: Command Palette > **Python: Select Interpreter** > `.venv`.

4. Run the unit tests (no Azure access needed):

   ```powershell
   .venv\Scripts\python -m pytest tests\unit -q
   ```

5. Sign in to Azure **with a user account** (the scripts refuse service principals) and select the subscription:

   ```powershell
   az login --tenant <tenant ID>
   az account set --subscription <subscription ID>
   az account show --query "{name:name, subscription:id, tenant:tenantId, user:user.name}" -o table
   ```

6. Create your environment settings from the template and load them (details in [6.3](#63-passing-values-safely)):

   ```powershell
   Copy-Item .\environment.example.ps1 .\environment.local.ps1   # Git-ignored; never commit it
   code .\environment.local.ps1                                   # fill in the REQUIRED values
   . .\environment.local.ps1                                      # warns about missing values and a different az context
   ```

Example prompt (agent mode):

> Set up this repository on my workstation: check that PowerShell 7, Azure CLI with Bicep, Python 3.13 and Node.js are installed, create `.venv` with Python 3.13 from `requirements-dev.txt`, and run the unit tests under `tests/unit`. Report anything missing instead of installing it.

## 6. How to work with GitHub Copilot Chat

### 6.1 Open the right mode and agent

1. Open the Chat view (`Ctrl+Alt+I`).
2. Choose **Agent** mode, then select the custom agent **`implementer`** in the agent picker. The `/implement` prompt file selects it automatically.
3. Start a new chat for each larger stage, so that the context stays small. The session-start hook prints the current progress at the top of each new session.

Useful entry points:

| Prompt | What it does |
|---|---|
| `/status` | Progress of the 8 steps and the tasks in [specs/001-loss-reduction/06-tasks.md](specs/001-loss-reduction/06-tasks.md), and the next move |
| `/status verify` | The same, plus read-only `-Verify` runs of the deployment scripts against your subscription |
| `/implement` | Implement or deploy the next task, or a given task ID, following the `implementation` skill |
| Free text to `implementer` | "Run stage X of SETUP-AND-DEPLOYMENT.md" (the examples in section 8) |

### 6.2 The approval loop

For every change to Azure or Fabric, expect this sequence:

1. Copilot runs the script with `-Plan` (and `3a-deploy.ps1 -Plan` runs `what-if`) and summarizes what would be created, changed or deleted.
2. **You review and reply "approve"** (or ask questions, or ask for changes). Copilot also asks for confirmation before running commands in the terminal; read each command before allowing it.
3. Copilot runs the script without a switch, then with `-Verify`, and reports the result.

Copilot never deletes resources or resource groups and never runs `git push`; those are left to you.

### 6.3 Passing values safely

- Give Copilot the **names** of what to use, and set the **values** yourself in the shared terminal, or let Copilot set them with `$env:...` in the terminal it uses. Environment variables live only in that terminal session; they are not written to files.
- Keep your values in `environment.local.ps1`, your copy of [environment.example.ps1](environment.example.ps1). It is Git-ignored. It holds identifiers only (no keys or passwords):

  | Section of the file | Values |
  |---|---|
  | 1. Azure subscription and sign-in (required) | Subscription name, subscription ID, tenant ID, your user principal name |
  | 2. Resource groups | `AMA17_RG`, `AMA17_MOCK_RG`, `AMA17_APPENDIX_RG` (defaults `AMA-17-Dev-rg`, `AMA-17-Dev-Moc-rg`, `AMA-17-Dev-appendix-rg`) |
  | 3. Access and administrators | `AMA17_REVIEW_IPS` (required), `AMA17_FABRIC_ADMIN`, `AMA17_REVIEW_ADMINS`, `AMA17_REVIEW_APPROVERS`, `AMA17_FABRIC_RUNNERS` |
  | 4. Values set during the stages | `AMA17_FOUNDRY_TEST_IPS`, `AMA17_MOCK_IMAGE`, `AMA17_MOCK_SWITCH_TIME`, `AMA17_APP_KEYS` (leave empty at first; section 8 says when to set them) |
  | 5. Optional appendix | `AMA17_AVATAR_USERS`, `AMA17_AVATAR_IPS`, `AMA17_AVATAR_APP_CIDRS` |

- Load it once per terminal session, from the repository root. It defines the common script arguments `$ctx`, the script folder `$scripts` and the `AMA17_*` environment variables, and compares them with the current Azure CLI context (read-only):

  ```powershell
  . .\environment.local.ps1
  ```

  Then tell Copilot: "Load `environment.local.ps1` in the terminal and use `$ctx` and `$scripts`." Environment variables live only in that terminal session.
- If the terminal is closed, the variables are lost. Ask Copilot to load the file again before continuing. Values that section 8 sets in the terminal (for example `AMA17_MOCK_IMAGE`) are not cleared when you load the file again, unless you also write them in the file.
- **Never paste a key, SAS key, connection string, password or certificate into the chat.** The one manual key entry in the whole deployment (the Event Hubs connection in Fabric, 8.6) is done by you in the Fabric portal.

## 7. Configuration before the first deployment

Review these settings before deploying to a new subscription. No file contains secrets. You can ask Copilot to make the edits and show you the diff.

| File | What to check |
|---|---|
| `environment.local.ps1` (your copy of [environment.example.ps1](environment.example.ps1)) | Subscription name and ID, tenant ID, your user principal name, the resource group names (`AMA17_RG`, `AMA17_MOCK_RG`, `AMA17_APPENDIX_RG`; the regions are fixed), the allowed IP addresses and the administrators. See [6.3](#63-passing-values-safely) |
| [infra/tags.json](infra/tags.json) | Common tags on every resource group and resource (`owner`, `expires`, `schedule`). Replace `owner` (`your-alias` in the repository) and `expires` with your values. The required tags `SecurityControl=Ignore` and `CostControl=Ignore` are added by the scripts and enforced by the hooks; do not remove them |
| [infra/main.bicepparam](infra/main.bicepparam) | The file is prepared for the first deployment of a new environment: `mockNatPublicIpExists = false` (set it to `true` after the first deployment, see 8.2) and `deployIngestApi = false`, because the inbound API references a named value that [3c-mtls.ps1](infra/scripts/postdeploy/3c-mtls.ps1) creates after the first deployment (set it to `true` in 8.4). Replace `apimPublisherEmail` if needed (keep it non-personal) |
| [infra/main.bicep](infra/main.bicep) (the resource name map near the top) | Storage, API Management, AI Search, Cosmos DB, Key Vault, Foundry, Function apps, the review app and the container registry need globally unique names. The defaults are the names of the original environment, which may still exist. If a name is taken (or held by a soft-deleted resource), change its sequence suffix (for example `-002` to `-003`, or `002` to `003` in names without hyphens). Later scripts read the names from `.azure\dev\outputs.json` |

Find your public IP address as Azure sees it (on a corporate network or VPN it can differ from what an external lookup site shows). It is needed for the review screen and for the temporary Foundry window.

Example prompt:

> Prepare infra/ for a first deployment into a new subscription as described in section 7 of SETUP-AND-DEPLOYMENT.md: set owner to `<alias>` and expires to `<date>` in tags.json, confirm `mockNatPublicIpExists = false` and `deployIngestApi = false` in main.bicepparam, and check with the Azure MCP server whether any of the global names in main.bicep are already taken. Show me the diff before saving.

## 8. Deploy step by step with Copilot Chat

Each stage below gives an **example prompt** for the `implementer` agent and the **commands Copilot is expected to run**, so you can check them before approving. The stages follow the script prefixes: `3a` resource groups and Bicep, `3b` code and images, `3c` keys, certificates and sign-in, `3d` agents, `3e` Fabric, `3f` Fabric permissions, `3g` demo data, `3h` smoke tests.

The first full deployment takes most of a working day; Fabric data loading and waiting for Bronze are the longest parts. You can stop after any stage and continue in a new chat later: start with `/status` and say which stage of this guide comes next.

### 8.0 Pre-flight checks (read-only)

> Before deploying, check my subscription read-only: the Azure CLI context matches `$ctx`, the resource providers listed in section 2 of SETUP-AND-DEPLOYMENT.md are registered, and South India has quota for GPT-5.4 and GPT-5.4 mini as Data Zone Standard, plus Foundry Agent Service and Content Safety. Register missing providers only after I approve.

Copilot uses `az account show`, `az provider show`/`register`, and the Azure MCP quota and Foundry tools.

### 8.1 Resource groups

> Run stage 8.1 of SETUP-AND-DEPLOYMENT.md: create the two resource groups. Show the plan first.

```powershell
& "$scripts\predeploy\3a-resource-groups.ps1" @ctx -Plan
& "$scripts\predeploy\3a-resource-groups.ps1" @ctx
& "$scripts\predeploy\3a-resource-groups.ps1" @ctx -Verify
```

Bicep cannot create resource groups, so this script creates them with the common and required tags.

### 8.2 Foundation infrastructure (Bicep)

First make sure the values are set in the terminal (they come from `environment.local.ps1`; set them by hand only if you do not use the file):

```powershell
$env:AMA17_FABRIC_ADMIN = '<your UPN>'            # optional; defaults to the signed-in user
$env:AMA17_REVIEW_IPS   = '<your public IP>/32'   # comma-separated CIDRs; empty denies everyone
```

> Run stage 8.2: deploy infra/main.bicep with 3a-deploy.ps1. Show me the what-if summary (creates, changes, deletes per resource group) and wait for my approval. After the deployment, run -Verify.

```powershell
& "$scripts\3a-deploy.ps1" @ctx -Plan    # what-if
& "$scripts\3a-deploy.ps1" @ctx          # deploys both groups and writes .azure\dev\outputs.json
& "$scripts\3a-deploy.ps1" @ctx -Verify  # tags, regions, public access, private endpoints, roles, policies
```

Later scripts read resource names from `.azure\dev\outputs.json`. `3a-deploy.ps1` runs again several times below; each time it picks up the environment variables and the files written by other scripts. After this first deployment, set `mockNatPublicIpExists = true` in [infra/main.bicepparam](infra/main.bicepparam).

### 8.3 Mutual TLS for the simulated field system

> Run stage 8.3: create the demo PKI and the API Management client certificate pinning with 3c-mtls.ps1, then verify it.

```powershell
& "$scripts\postdeploy\3c-mtls.ps1" @ctx -Plan
& "$scripts\postdeploy\3c-mtls.ps1" @ctx
& "$scripts\postdeploy\3c-mtls.ps1" @ctx -Verify   # pinned certificate 200; no or forged certificate 401
```

Creates a demo CA and a client certificate in the mock-side Key Vault, pins the client certificate thumbprint in the named value `mock-hes-client-thumbprint`, and creates a temporary probe API. Private keys stay in Key Vault.

### 8.4 Inbound API

> Run stage 8.4: set `deployIngestApi = true` in main.bicepparam and redeploy. Show the what-if first.

```powershell
& "$scripts\3a-deploy.ps1" @ctx -Plan
& "$scripts\3a-deploy.ps1" @ctx
```

Creates the API `ama17-ingest` (I-01 to I-04: XML schema validation and conversion to JSON) and its product.

### 8.5 Review screen sign-in (Easy Auth)

Set the administrators in the terminal (object IDs; no default):

```powershell
$env:AMA17_REVIEW_ADMINS = '<object ID>'
```

> Run stage 8.5: create the Easy Auth app registration with 3c-easyauth-app.ps1 for the users `<object ID>, <object ID>`, redeploy so that the review app gets Easy Auth, then run 3c-easyauth-app.ps1 again to add the federated credential, and verify.

```powershell
$users = '<object ID>','<object ID>'   # users allowed to sign in; default: the signed-in user
& "$scripts\postdeploy\3c-easyauth-app.ps1" @ctx -AllowedPrincipalIds $users -Plan
& "$scripts\postdeploy\3c-easyauth-app.ps1" @ctx -AllowedPrincipalIds $users   # writes .azure\dev\easyauth.json
& "$scripts\3a-deploy.ps1" @ctx                                                 # configures Easy Auth
& "$scripts\postdeploy\3c-easyauth-app.ps1" @ctx                                # adds the federated credential
& "$scripts\postdeploy\3c-easyauth-app.ps1" @ctx -Verify
```

The app registration has no password or certificate; it trusts the managed identity of the review app, which exists only after the deployment, so the script runs twice. Approvers default to the users allowed to sign in; set `AMA17_REVIEW_APPROVERS` to restrict them.

### 8.6 Fabric workspace and ingest path

> Run stage 8.6 up to the point where the Event Hubs connection must be created in the Fabric portal, then stop and tell me what to enter.

```powershell
& "$scripts\postdeploy\3e-fabric-workspace.ps1" @ctx -Plan
& "$scripts\postdeploy\3e-fabric-workspace.ps1" @ctx           # workspace, identity, managed PE to Event Hubs
& "$scripts\postdeploy\3e-fabric-workspace.ps1" @ctx -Verify
& "$scripts\postdeploy\3e-fabric-items.ps1" @ctx -Plan
& "$scripts\postdeploy\3e-fabric-items.ps1" @ctx               # Eventhouse, KQL database, Lakehouse
& "$scripts\postdeploy\3e-fabric-ingest.ps1" @ctx              # creates the empty Eventstream, prints the manual step
```

**Manual step (you, in the Fabric portal).** The connection must be created in the portal because its API cannot skip a connection test over the public path, and Event Hubs has no public access. Create a cloud connection to namespace `evhns-ama17-dev-ins-001`, event hub `evh-ingest`, with Basic authentication using the Listen-only shared access policy `sas-fabric-listen`, and check "Skip test connection". Copy the key from the shared access policies **of the event hub** (not the namespace, and not the connection string), and paste it only into the portal, never into the chat or a file.

> The connection `conn-ama17-evh-ingest-sas` exists now. Continue stage 8.6.

```powershell
& "$scripts\postdeploy\3e-fabric-ingest.ps1" @ctx              # writes the Eventstream definition
& "$scripts\postdeploy\3e-fabric-endpoints.ps1" @ctx           # writes .azure\dev\fabric.json
& "$scripts\postdeploy\3f-fabric-permissions.ps1" @ctx -Plan
& "$scripts\postdeploy\3f-fabric-permissions.ps1" @ctx         # Viewer for both Function app identities
```

### 8.7 Historical data (30 days)

> Run stage 8.7: create the four notebooks, run nb_backfill, verify it, and tell me the switch time it printed.

```powershell
& "$scripts\postdeploy\3e-fabric-notebooks.ps1" @ctx -Notebook nb_silver,nb_gold,nb_backfill,nb_backfill_gap
& "$scripts\postdeploy\3e-fabric-notebooks.ps1" @ctx -Notebook nb_backfill -Run
& "$scripts\postdeploy\3e-fabric-notebooks.ps1" @ctx -Notebook nb_backfill -Verify
```

`nb_backfill` loads 30 days of synthetic data for 2,000 meters from the generator in [src/data/](src/data/) and prints the end of the backfill, which becomes the switch time from historical to live data.

### 8.8 Simulated field system and application code

> Run stage 8.8 steps 1 and 2: build the mock HES/MDMS image, create the sign-in app registration of its screen with 3c-mock-easyauth-app.ps1, then redeploy with `AMA17_MOCK_IMAGE` set to the printed tag and `AMA17_MOCK_SWITCH_TIME` set to the switch time from 8.7, and verify the sign-in.

```powershell
& "$scripts\postdeploy\3b-mock-image.ps1" @ctx -Plan
& "$scripts\postdeploy\3b-mock-image.ps1" @ctx      # ACR Tasks build; stores the APIM key in Key Vault (never printed)
& "$scripts\postdeploy\3c-mock-easyauth-app.ps1" @ctx -Plan
& "$scripts\postdeploy\3c-mock-easyauth-app.ps1" @ctx   # writes .azure\dev\mock-easyauth.json
$env:AMA17_MOCK_IMAGE       = '<tag printed by 3b-mock-image.ps1>'
$env:AMA17_MOCK_SWITCH_TIME = '<end time printed by nb_backfill>'
& "$scripts\3a-deploy.ps1" @ctx -Plan
& "$scripts\3a-deploy.ps1" @ctx
& "$scripts\postdeploy\3c-mock-easyauth-app.ps1" @ctx -Verify
```

The mock HES/MDMS screen can inject scenarios, so it requires Entra ID sign-in on top of the IP restriction. Its app registration has no password, certificate or exposed API (sign-in uses the ID-token flow), and only the users allowed on the review screen may sign in unless you pass `-AllowedPrincipalIds` or set `AMA17_MOCK_PRINCIPALS`. [3a-deploy.ps1](infra/scripts/3a-deploy.ps1) refuses to deploy the screen without the app registration. Scripts cannot call the screen: inject and clear scenarios on it in a browser.

> Run stage 8.8 steps 3 and 4: deploy the code of the agent runner, the proposal API and the review screen, then redeploy with `AMA17_APP_KEYS=true` and run all the checks.

```powershell
& "$scripts\postdeploy\3b-app-code.ps1" @ctx -Plan
& "$scripts\postdeploy\3b-app-code.ps1" @ctx        # opens the Function apps' deployment endpoint to your IP only during the upload
$env:AMA17_APP_KEYS = 'true'
& "$scripts\3a-deploy.ps1" @ctx                     # ARM writes the function keys into Key Vault, APIM and Foundry
& "$scripts\postdeploy\3b-app-code.ps1" @ctx -Verify
& "$scripts\postdeploy\3b-mock-image.ps1" @ctx -Verify
& "$scripts\postdeploy\3c-app-keys.ps1" @ctx
```

> Run stage 8.8 steps 5 and 6: remove the mTLS probe API, create the Bronze shortcuts, and verify the ingest flow.

```powershell
& "$scripts\postdeploy\3c-mtls.ps1" @ctx -RemoveProbe
& "$scripts\postdeploy\3e-fabric-items.ps1" @ctx           # shortcuts once live data is in OneLake
& "$scripts\postdeploy\3e-fabric-items.ps1" @ctx -Verify
& "$scripts\postdeploy\3e-fabric-ingest.ps1" @ctx -Verify
```

### 8.9 Agents in Foundry

The Foundry account has no public access. A temporary window is opened for your IP only (disconnect from a corporate VPN first), the five agents are registered, and the window is closed the same day.

> Run stage 8.9: open the Foundry window for my IP `<your public IP>`, register agents A-01 to A-05 (show the plan first), verify them, then close the window again and confirm that Foundry is closed with 3a-deploy.ps1 -Verify.

```powershell
$env:AMA17_FOUNDRY_TEST_IPS = '<your public IP>'
& "$scripts\3a-deploy.ps1" @ctx                          # opens Foundry to your IP
& "$scripts\postdeploy\3d-foundry-agents.ps1" @ctx -Plan # CREATE / UPDATE / NOCHANGE per agent
& "$scripts\postdeploy\3d-foundry-agents.ps1" @ctx
& "$scripts\postdeploy\3d-foundry-agents.ps1" @ctx -Verify
Remove-Item Env:AMA17_FOUNDRY_TEST_IPS
& "$scripts\3a-deploy.ps1" @ctx                          # closes Foundry again
& "$scripts\3a-deploy.ps1" @ctx -Verify
```

The agent instructions are in [src/agentrun/agents/](src/agentrun/agents/). Each agent has one OpenAPI tool limited to its read-only operations.

### 8.10 Path from Fabric to the agents, alerts, daily pipeline and demo reset

> Run stage 8.10: the managed private endpoints and probe from Fabric to the runner, the nb_run_agent notebook, the alerts and pipelines with the daily schedule, and the demo reset path. Show each plan before applying.

```powershell
& "$scripts\postdeploy\3e-fabric-runner-path.ps1" @ctx -Plan
& "$scripts\postdeploy\3e-fabric-runner-path.ps1" @ctx
& "$scripts\postdeploy\3e-fabric-runner-path.ps1" @ctx -Run      # 401 without key, 200 with key
& "$scripts\postdeploy\3e-fabric-runner-path.ps1" @ctx -Verify
& "$scripts\postdeploy\3e-fabric-run-agent.ps1" @ctx
& "$scripts\postdeploy\3e-fabric-alerts.ps1" @ctx -Plan
& "$scripts\postdeploy\3e-fabric-alerts.ps1" @ctx -EnableSchedule # pl_daily at 01:30 Tokyo time
& "$scripts\postdeploy\3e-fabric-alerts.ps1" @ctx -Verify
& "$scripts\postdeploy\3e-fabric-reset.ps1" @ctx -Plan
& "$scripts\postdeploy\3e-fabric-reset.ps1" @ctx
& "$scripts\postdeploy\3e-fabric-reset.ps1" @ctx -Verify
```

Pipelines read the runner key as their last modified user, so the operator who runs `3e-fabric-alerts.ps1` must be in `AMA17_FABRIC_RUNNERS` (default: the users allowed to sign in to the review screen).

### 8.11 Demo data

> Run stage 8.11: initialize the demo data with 3g-demo-data.ps1 and verify it. Tell me how long each part took.

```powershell
& "$scripts\postdeploy\3g-demo-data.ps1" @ctx -Plan
& "$scripts\postdeploy\3g-demo-data.ps1" @ctx
& "$scripts\postdeploy\3g-demo-data.ps1" @ctx -Verify   # 30 days, 2,000 customers, loss rate and collection efficiency match the generator
```

Fills gaps in live data, loads all parts of the customer snapshot (I-04), and builds Silver and Gold. All scenario meters stay in the normal state; scenarios are injected from the mock screen during the demo.

## 9. Verification

> Run the smoke test of the three paths (3h-smoke.ps1 -Run, then -Verify) and `/status verify`, and summarize anything that is not OK.

| Check | Command |
|---|---|
| Infrastructure, tags, closed network, roles, policies | `& "$scripts\3a-deploy.ps1" @ctx -Verify` |
| The three data paths end to end (ingest, agent, proposal), with cross-region latency | `& "$scripts\postdeploy\3h-smoke.ps1" @ctx -Run` then `-Verify` |
| Every deployed stage at once | `/status verify` in Copilot Chat |
| Certificates valid through the presentation date | `& "$scripts\ops\demo-certs.ps1" @ctx -Verify` |
| API Management schema validation and conversion | [tests/integration/apim/Invoke-IngestTests.ps1](tests/integration/apim/Invoke-IngestTests.ps1) |
| Scenario end-to-end tests (S1 to S7) | [tests/integration/e2e/README.md](tests/integration/e2e/README.md) |
| S7 high-loss area investigation | `& "$scripts\postdeploy\3h-s7.ps1" @ctx -Verify -AssetId TR-04` |
| Agent quality (evaluation harness) | [evals/README.md](evals/README.md) |
| Monitoring workbooks | [infra/workbooks/health/guide.md](infra/workbooks/health/guide.md), [infra/workbooks/agent-cost/guide.md](infra/workbooks/agent-cost/guide.md) |

Then open the screens listed in [README.md](README.md#access-to-the-screens): the review screen (Entra ID sign-in from an allowed IP), the Fabric portal, and, while its window is open, the Foundry portal. With the `playwright` MCP server running, you can also ask Copilot to open a screen and take screenshots into `.playwright-mcp/<task name>/`.

## 10. Day-to-day operations

The scripts in [infra/scripts/ops/](infra/scripts/ops/) cover repeated tasks; details are in [infra/scripts/ops/README.md](infra/scripts/ops/README.md). Ask Copilot in plain words, for example "Stop the demo environment for the weekend" or "Reset the demo data; show the plan and run a dry run first".

| Task | Command | Notes |
|---|---|---|
| Stop the environment to save cost | `demo-power.ps1 @ctx -Action Stop` | Stops the mock jobs, then suspends the Fabric capacity |
| Start it again | `demo-power.ps1 @ctx -Action Start` | Resumes the capacity and the Eventstream, then the mock jobs; the mock side catches up automatically |
| Reset the demo data | `demo-reset.ps1 @ctx` | About 70 to 130 minutes. Includes irreversible deletions; run `-Plan` and `-DryRun` first, and avoid the `pl_daily` time (01:30 Tokyo time) |
| Run the daily processing now | `demo-daily.ps1 @ctx` | Starts real agent runs (inference cost) |
| Check certificates | `demo-certs.ps1 @ctx -Verify` | Renew with `3c-mtls.ps1 -RenewBefore <date>` |
| Rotate the Event Hubs key | `evh-sas-rotate.ps1 @ctx -ConnectionName <name> -RenewKey <unused key>` | Required after the demo; includes a manual portal step for you. Use `-Emergency` if a leak is suspected |
| Extend the Key Vault secret expiry | `3a-deploy.ps1 @ctx` (with the values of the last deployment) and `3b-mock-image.ps1 @ctx` | Every secret expires 365 days after it was written (Defender for Cloud "Key Vault secrets should have an expiration date"). Redeploy before then; each write moves the date 365 days ahead |

Stopping the capacity also stops the daily pipeline and the alerts. While stopped, nothing is sent, so no data is lost.

## 11. Updating an existing environment

Ask `implementer` to make the change and redeploy only what is affected. Before any redeployment, make sure the same environment variables as in the original deployment are set in the terminal (for example `AMA17_REVIEW_IPS`, `AMA17_MOCK_IMAGE`, `AMA17_APP_KEYS`); otherwise the related settings are removed. The what-if shows this before anything changes.

| Change | What Copilot should run |
|---|---|
| Bicep or parameters | `3a-deploy.ps1 -Plan`, your approval, `3a-deploy.ps1`, `-Verify` |
| Azure Policy only | `3a-deploy.ps1 -PolicyOnly -Plan`, then `-PolicyOnly` |
| Runner, proposal API or review screen code | Unit tests, then `3b-app-code.ps1 -App agentrun` (or `propapi`, `review`) and `-Verify` |
| Mock HES/MDMS code or the generator | `3b-mock-image.ps1`, then `3a-deploy.ps1` with the new `AMA17_MOCK_IMAGE` |
| Agent instructions or tools | Open the Foundry window (8.9), `3d-foundry-agents.ps1` (a new version only when the definition changed), close the window |
| Fabric notebooks, KQL schema, alerts or pipelines | The matching `3e-*.ps1` script; each leaves unchanged items alone |

## 12. Removing the environment

Copilot does not delete resources; run the deletions yourself after reviewing them.

1. Stop the environment: `demo-power.ps1 @ctx -Action Stop`.
2. In Fabric, delete the workspace `ws-ama17-dev-inc` (with its items and managed private endpoints) and the Event Hubs connection under "Manage connections and gateways".
3. Stop the protection of the proposal store in the Backup vault `bvault-ama17-dev-ins-001` and delete its backup data (the vault keeps soft-deleted backups for 14 days and cannot be removed while it holds backup items). Remove the lock `AzureBackupLock-DoNotDelete` from the storage account if Azure Backup added one.
4. Delete both resource groups. This also removes the Fabric capacity resource and the Azure Policy assignments and exemptions at resource-group scope:

   ```powershell
   az group delete --name $env:AMA17_RG --yes        # default AMA-17-Dev-rg
   az group delete --name $env:AMA17_MOCK_RG --yes   # default AMA-17-Dev-Moc-rg
   ```

5. Delete the Easy Auth app registration (its client ID is in `.azure\dev\easyauth.json`): `az ad app delete --id <client ID>`.
6. Key Vaults and Foundry/Cognitive Services accounts are soft-deleted and keep their names. Purge them if you plan to redeploy with the same names and purge protection allows it, or use new sequence suffixes (section 7).
7. Delete the local `.azure\dev\` folder.

The tamper-proof record storage uses a 7-day WORM retention without a lock in the demo. If deletion is refused, wait for the retention to expire.

## 13. Troubleshooting

| Symptom | Likely cause and fix |
|---|---|
| The `implementer` agent or `/implement` is not listed | The folder is not trusted, agent mode is off, or your organization's Copilot policy disables custom agents. Trust the workspace and select **Agent** mode |
| MCP tools are missing in the tools picker | The server is not started or failed. Run **MCP: List Servers**, check the output log, and confirm that `node` and `npx` work in a new terminal |
| A command is denied with "Required Azure tag rule violation" or a secret warning | A harness hook blocked it on purpose. Ask Copilot to follow the message (add the tags, or use Key Vault) instead of working around it |
| Hooks fail or the session-start summary is missing | Node.js is not on `PATH` for VS Code. Restart VS Code after installing Node.js |
| A script says "Python virtual environment not found" | `.venv` is missing at the repository root (or the junction). Repeat section 5 step 3 |
| A script stops with "Azure CLI context does not match" | `az account show` points to another subscription, tenant or account, or `$ctx` is not set in this terminal. Fix with `az login` / `az account set` and load `environment.local.ps1` again (`. .\environment.local.ps1`) |
| Deployment fails with a name conflict | A global name is taken, possibly by a soft-deleted resource. Purge it or change the sequence suffix in [infra/main.bicep](infra/main.bicep) |
| Fabric capacity deployment returns `Unauthorized` | The tenant has not signed up for Fabric, or you are not allowed to create capacities |
| Redeploying fails on the mock NAT public IP | Set `mockNatPublicIpExists = true` after the first deployment |
| Redeploying fails only in `rx-fabric-capacity` with "Service is not ready to be updated" | The Fabric capacity is paused (`demo-power.ps1 -Action Stop`). The other modules are applied, but `.azure\<env>\outputs.json` is not updated. Run `demo-power.ps1 -Action Start` first for a complete deployment |
| The inbound API deployment fails on a missing named value | Run [3c-mtls.ps1](infra/scripts/postdeploy/3c-mtls.ps1) before setting `deployIngestApi = true` |
| Review screen returns 403 | Your IP is not in `AMA17_REVIEW_IPS`, or it is not the address Azure sees. Redeploy with the right CIDR |
| Foundry portal or `3d-foundry-agents.ps1` cannot connect | The Foundry window is closed, or a VPN changes your source IP. See 8.9 |
| Nothing arrives in the Eventhouse after starting the capacity | The Eventstream source stayed paused. `demo-power.ps1 -Action Start` resumes it; check with `3e-fabric-ingest.ps1 -Verify` |
| Event Hubs diagnostic logs show `invalidsignature` | The Fabric connection holds an old or wrong key. Follow the rotation procedure in [infra/scripts/ops/README.md](infra/scripts/ops/README.md) |
| Function apps or the review app return errors | Use the health workbook ([guide](infra/workbooks/health/guide.md)) to find the stage that stopped, or ask Copilot to diagnose with the Azure MCP server |

## 14. Reference: environment variables and generated files

None of these values are committed. Keep them in `environment.local.ps1` (template: [environment.example.ps1](environment.example.ps1)) or set them in the terminal before running the scripts. Their use in the Bicep parameters is documented in [infra/main.bicepparam](infra/main.bicepparam).

| Variable | Content | Default |
|---|---|---|
| `AMA17_RG` | Resource group of the receiving side (South India) | `AMA-17-Dev-rg` |
| `AMA17_MOCK_RG` | Resource group of the simulated field system (Central India) | `AMA-17-Dev-Moc-rg` |
| `AMA17_APPENDIX_RG` | Resource group of the optional appendix (Central India) | `AMA-17-Dev-appendix-rg` |
| `AMA17_FABRIC_ADMIN` | UPN of the Fabric capacity administrator | The signed-in user |
| `AMA17_REVIEW_IPS` | Comma-separated CIDRs allowed to reach the review screen | Empty (deny everyone) |
| `AMA17_REVIEW_AUTH_CLIENT_ID` | Client ID of the Easy Auth app registration | From `.azure\<env>\easyauth.json` |
| `AMA17_REVIEW_PRINCIPALS` | Object IDs allowed to sign in to the review screen | From `.azure\<env>\easyauth.json` |
| `AMA17_REVIEW_APPROVERS` | Object IDs allowed to approve proposals | The allowed principals |
| `AMA17_REVIEW_ADMINS` | Object IDs of review screen administrators (may start S7) | None |
| `AMA17_FABRIC_RUNNERS` | Object IDs allowed to read the runner key from Fabric notebooks | The allowed principals |
| `AMA17_FOUNDRY_TEST_IPS` | IPs allowed to reach Foundry during a temporary window | Empty (closed) |
| `AMA17_MOCK_IMAGE` | Mock HES/MDMS image tag | Empty (mock jobs and screen app not deployed) |
| `AMA17_MOCK_AUTH_CLIENT_ID` | Client ID of the mock HES/MDMS screen's sign-in app registration (required with `AMA17_MOCK_IMAGE`) | From `.azure\<env>\mock-easyauth.json` |
| `AMA17_MOCK_PRINCIPALS` | Object IDs allowed to sign in to the mock HES/MDMS screen | From `.azure\<env>\mock-easyauth.json`, else `AMA17_REVIEW_PRINCIPALS` |
| `AMA17_MOCK_SWITCH_TIME` | End of the backfill (switch from historical to live data) | The generator end |
| `AMA17_LAKEHOUSE_SQL_ENDPOINT`, `AMA17_EVENTHOUSE_URI`, `AMA17_EVENTHOUSE_DATABASE` | Fabric endpoints for the app settings | From `.azure\<env>\fabric.json` |
| `AMA17_APP_KEYS` | `true` writes the function keys into Key Vault and the Foundry connection (after the code is deployed) | `false` |

Files written under `.azure\<env>\` (Git-ignored): `outputs.json` (deployment outputs, no secrets), `easyauth.json` (client ID and allowed object IDs), `mock-easyauth.json` (the same for the mock HES/MDMS screen), `fabric.json` (Fabric IDs and endpoints).
