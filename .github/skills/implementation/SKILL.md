---
name: implementation
description: Implementation between steps 6 and 7 (owned by implementer). Implements the tasks in 06-tasks.md in dependency order, builds and verifies the app (src/), IaC (infra/), and tests (tests/), and updates the task status. Use when asked to "implement", "move the tasks forward", "write the Bicep", "write tests", or "deploy".
---

# Implementation (between steps 6 and 7)

Rubric criteria addressed: **A3** (security and responsible AI), **A4** (implementation completeness), **A5** (operations), **A7** (autonomy and guardrails), **B3** (demo)

Implementation creates no numbered deliverable file. Progress is managed in the "Status" column of `06-tasks.md`.

## Input

- `06-tasks.md` (tasks owned by `implementer`), `05-plan.md` (milestones, known gaps)
- `04-architecture-review.md` (components and contracts, decision records D-xx). Where it conflicts with the design, 04 takes precedence
- `02-spec.md` (acceptance conditions of FRs/NFRs)
- `docs/cowork-docs/Theme17_Demo-Environment_Detailed-Design.md` (chapters 3–13: resources, network, identity, component details, deployment, tests), `docs/cowork-docs/Theme17_Demo-Environment_Detailed-Specification.md` (chapters 5–7: functions, data, interfaces)
- Conventions: `.github/instructions/implementation.instructions.md`, `.github/instructions/bicep.instructions.md`

## Order of work

By default, build the apps and configuration first, and do the deployment to Azure with Bicep and the E2E tests later. However, if `05-plan.md` takes a "deploy early" approach, follow "When deploying early" below.

| Phase | Content | Verification |
|---|---|---|
| 1 Local development | Apps (`src/agentrun/`, `src/propapi/`, `src/review/`, `src/mock/`), Fabric item definitions (`src/fabric/`), sample data generation (`src/data/`), configuration files (`host.json`, `requirements.txt`, app settings templates; connection values are passed from the Bicep outputs) | Unit tests. Replace dependencies on Azure with stubs or local emulators (Azurite, Functions Core Tools), and run the screens and APIs locally to check |
| 2 IaC | `infra/main.bicep` and modules (Azure resources of stages 1–5 in design 12.1), the resource group creation script (3a ①) | `az bicep build` (zero warnings), `what-if` (needs the resource groups; see below) |
| 3 Deployment | After the user approves, proceed in the order of "Deployment stages" 3a–3h below | Confirmation script per stage |
| 4 E2E tests | Integration, private network checks, scenarios S1–S6, recovery (chapter 13 of the design) | `tests/integration` and records of scenario runs |

- Exception: uncertain points that could overturn the phase 1 implementation approach (D-Q03 in design 15.2, the subnet requirements of the Foundry Agent Service standard setup, D-Q02 Fabric private connectivity features, D-Q08 shaping of CIM XML, etc.) are checked at the start of phase 1 through documentation or a small `what-if`, because the results change how the apps are built.
- `what-if` cannot run without the target resource group. Empty resource groups are not billed, so 3a ① (creating the resource groups) alone may be run before the phase 2 `what-if`, once the user approves the `-Plan` result.

### When deploying early

To find problems early by actually running things, deploy the foundation first and build up the apps thinly, feature by feature.

1. In phase 2, write the foundation Bicep first (network, DNS, Key Vault, monitoring, APIM, Event Hubs, Storage, Foundry and models, Fabric capacity, the mock-side Container Apps environment) and proceed through 3a (creating the resource groups and deploying the Bicep). The app resources (Functions, App Service, jobs) may be created empty.
2. In the deployed environment, check the uncertain points (mutual TLS, making Fabric private, the Agent Service subnet, shaping CIM XML, etc.).
3. After that, repeat per feature: phase 1 (build locally and unit-test) → the relevant stages of 3b–3h → check that feature's scenario.
4. At every stage, show the `what-if` or `-Plan` before changing Azure and get the user's approval ("Deployment" below).

## Deployment stages (phase 3)

Bicep deploys at resource group scope, so it cannot create resource groups. Create the resource groups with the Azure CLI at the start of 3a. Bicep creates only the control-plane resources inside them. App deployment, keys and certificates, Foundry and Fabric definitions, and data loading are done through data-plane APIs.

| Stage | Content | Prerequisite |
|---|---|---|
| 3a Control plane | ① Create both resource groups with the Azure CLI (`infra/scripts/predeploy/3a-resource-groups.ps1`; `AMA-17-Dev-rg` = southindia, `AMA-17-Dev-Moc-rg` = centralindia, the same tag set as `main.bicep`). ② Create the resources in both resource groups with Bicep. Save the outputs to `.azure/<environment>/outputs.json` | Phase 2 |
| 3b App deployment | Functions and App Service code. Push the mock-side image to Container Registry and update Container Apps | 3a |
| 3c Keys, certificates, connections | Put the function keys in Key Vault and reference them from APIM named values. Register the client certificate and CA certificate | 3b (function keys are fixed after the code is deployed) |
| 3d Foundry | Definitions of the 5 agents, connections of the OpenAPI tools | 3a, 3c |
| 3e Fabric | Workspace creation, capacity assignment, workspace ID, each item (REST API or Git integration) | 3a |
| 3f Late permissions | Role assignments to IDs decided later, such as the workspace ID | 3e |
| 3g Data loading | Sample data for the past 90 days, scenario initialization | 3c, 3d, 3f |
| 3h Connectivity check | Smoke tests per path (ingest → Event Hubs → Fabric, agent run → proposal, proposal API → mock side) | 3g |

Script conventions:

- Put work before Bicep (3a ① creating the resource groups) in `infra/scripts/predeploy/<stage>-<content>.ps1`, and work after Bicep (3b–3h) in `infra/scripts/postdeploy/<stage>-<content>.ps1` (e.g. `3e-fabric-items.ps1`). Write them so that repeated runs give the same result (if a resource group already exists, do not create it; only check its tags).
- Commands inside scripts that create Azure resources also need the required tags. The hook inspects the content when a script is written and when it runs.
- Give them `-Plan` (only show what would run) and `-Verify` (check the state read-only). Show the `-Plan` result to the user and get approval before running.
- Read resource names and IDs from `.azure/<environment>/outputs.json` (not tracked by Git). Do not write secrets in this file either; get them from Key Vault.
- Operations repeated in the demo (data initialization, pausing and resuming Fabric) also become scripts of the same form (`infra/scripts/`).

## Procedure

1. Confirm that `06-tasks.md` is not empty. If it is empty, do not work; tell the user to run steps 5 and 6 first.
2. From the tasks whose dependencies are all "done", pick one in the phase order and milestone order above.
3. Check the acceptance conditions of the task's FRs/NFRs and the contracts (input/output schemas) in 04 before implementing.
4. Write code and tests in the same task. Put unit tests in `tests/unit/<app>/` and integration tests in `tests/integration/<app>/`, using only synthetic data.
5. Run the verification in the table below and record the results (command and summary). If something fails, fix it before moving on.
6. Update the "Status" of the task in `06-tasks.md` (start it with one of `not started` / `in progress` / `done` / `blocked`). For done, write a summary of the verification results (date, deployment name, test results); for blocked, write the reason and the decision needed. Mark a phase 3 task done only when `-Verify` passes.
7. If the design or specification needs to change, do not rewrite 02 or 04 yourself; send it back to `architect` (design) or `analyst` (specification).

| Target | Verification |
|---|---|
| Bicep | `az bicep build --file infra/main.bicep` (zero warnings), `az deployment group what-if` (commands in `.github/instructions/bicep.instructions.md`) |
| Python | Unit tests (`pytest tests/unit`). Run `tests/integration` integration tests after deployment |
| Secrets | No keys or connection strings in code, configuration, or parameter files (also checked by the hook) |
| Tags | `SecurityControl=Ignore` and `CostControl=Ignore` on every resource that has a `location` (also checked by the hook) |

## Deployment

- For creating resource groups (3a ①), show the user the `-Plan` result (names, regions, tags) and get approval before running.
- Show the user the `what-if` result (resources created, changed, deleted) and get approval before running `az deployment group create`. Do not deploy without approval.
- App code deployment and data-plane work (3b–3g) are also run only after showing the `-Plan` result and getting approval.
- Always confirm with the user in advance any change that deletes resources or affects anything outside the resource groups.
- After deployment, run the integration tests and the relevant part of the demo scenario (`05-plan.md`) and record the results.

## Completion criteria

- All tasks of the target milestone are "done", with verification results recorded.
- There are tests that check the acceptance conditions of the target FRs.
- `az bicep build` passes with zero warnings and all unit tests pass.
- Operations that harm customers are structured so that they cannot run without passing through a state that waits for human approval (confirmed by tests).
- What was not implemented and what changed from the design are written in `06-tasks.md` with reasons.
