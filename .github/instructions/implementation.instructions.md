---
description: Security and operations conventions for agent implementation and IaC (rubric criteria A3, A5, A7)
applyTo: "src/**,infra/**,tests/**"
---

# Implementation and IaC conventions

## Language and layout

- Use Python 3.13 throughout the apps (Functions Flex Consumption, App Service, Container Apps, Fabric Spark Runtime 2.0). Use `azure-functions` 2.x as the Functions SDK.
- Layout: apps in `src/<app>/`, Fabric item definitions in `src/fabric/`, sample data generation in `src/data/`, IaC in `infra/`, evaluation in `evals/`.
- Put tests in the root `tests/`, split into `tests/unit/` (unit) and `tests/integration/` (integration). Name subfolders after the app (e.g. `tests/unit/agentrun/`). Test data is synthetic data only.

## Icons on screens (Azure, Microsoft)

When using Azure or Microsoft icons on web app screens (the review screen `src/review/`, the mock HES/MDMS status screen `src/mock/`, etc.), follow these rules (user instruction, 2026-11-02).

- Get them from [MS Icons](https://msicons.com/) (a site for searching and downloading Microsoft's official architecture icons). Do not use icons from other sites, or look-alike icons you made or generated.
- Follow Microsoft's terms of use for icons ([Icon terms for Azure icons](https://learn.microsoft.com/azure/architecture/icons/)). Use them only to illustrate and explain architecture (e.g. diagrams showing data flow, trace paths, or the state of components). Do not use them to represent your own screen or features, such as app logos, buttons, or menus.
- Do not crop, flip, rotate, distort, or recolor them. Write the product name near the icon.
- Put only the icons you use in `src/<app>/static/icons/ms/`, and in a README in the same folder write the source (MS Icons), the original name, the download date, and a link to the terms of use. Because they go into a public repository, do not include unused icons or archives of the whole set.

## Security (A3)

- Authenticate with Microsoft Entra ID and managed identities. Do not write connection strings, keys, or passwords in code or configuration files. Put secrets in Key Vault. For app-to-app calls, the demo allows function keys and the like as an exception ("Deviations allowed in the demo environment" in `.github/copilot-instructions.md`).
- Pin the region to in-country (sovereign) and state it explicitly in IaC parameters. Disable by default any setting that replicates data out of the country (geo-replication, etc.).
- Disable public endpoints in principle, and use Private Endpoints and VNet integration. Separate the segment from the OT network.
- For input to generative AI, make the grounding source explicit, defend against prompt injection (separate and validate inputs), and mask personal information.

## Azure tags (required, enforced by a hook)

Control-plane deployments **must** have the following 2 tags. The value is always `Ignore`.

| Tag name | Value |
|---|---|
| `SecurityControl` | `Ignore` |
| `CostControl` | `Ignore` |

- **Bicep:** follow `.github/instructions/bicep.instructions.md` for where to define tags, how to pass them to modules, and the tags when creating resource groups.
- **CLI:** `az <resource> create --tags SecurityControl=Ignore CostControl=Ignore`; in PowerShell, `-Tag @{SecurityControl='Ignore'; CostControl='Ignore'}`. `az group update --tags` replaces the existing tags, so include the required tags too.
- `.github/hooks/scripts/guard.cjs` (`azure-tags.cjs`) checks when IaC files and scripts (`.ps1` / `.sh`) are written, and before `az ... create` / `az group update` / `az deployment ... create` / `New-Az*` / scripts run, and denies violations. Remote templates (`--template-uri`, etc.) cannot be verified, so do not use them.

## Agent autonomy (A7)

- Hold each agent's autonomy level (L2 recommend only / L3 execute within rules / L4 autonomous) as a configuration value in code and enforce it at run time.
- Meaning of the autonomy levels in the demo: L4 is the daily automatic reconciliation of the A-01 loss check assistant (running the reconciliation and recording the result), which runs autonomously without human approval. L2 and L3 outputs are proposals that go through operator approval (L3 allows bulk approval). At no autonomy level does Azure act directly on equipment or customers.
- Make actions that harm customers (disconnection, confirming an enforcement case) structurally impossible to execute without passing through a state that waits for human approval.
- Handoffs between agents use typed messages with a defined contract (schema).

## Operations (A5)

- Emit structured logs, metrics, and traces with OpenTelemetry and send them to Application Insights. Do not put personal information in logs.
- Define the key target values (latency, throughput, failure rate) and make them measurable.
- Put timeouts, retries, and circuit breakers on external calls.
- Record token counts and call counts so that cost can be estimated "per business unit" (e.g. per reconciliation, per case).
