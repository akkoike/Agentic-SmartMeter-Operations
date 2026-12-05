---
description: Conventions for Bicep (infra/) file layout and module design (rubric criteria A1, A5)
applyTo: "infra/**"
---

# Bicep conventions

Use only Bicep for IaC. Follow `.github/instructions/implementation.instructions.md` for the security conventions, the values of the required tags, and the hook checks; follow this file for how to apply tags in Bicep.

The file layout, module, tag, and verification conventions in this file must always be followed. Design values such as SKUs, always-on operation, scopes, and stages, on the other hand, are defaults based on the initial proposal in the design. Where they conflict with the decisions (D-xx) in `04-architecture-review.md`, follow 04 and propose an update of this file to the user.

## File layout

```text
infra/
├── main.bicep            # The only entry point. Calls every module
├── main.bicepparam       # Per-environment parameters (no secrets)
├── modules/
│   └── <service name>.bicep  # One file per service
├── apim/
│   ├── policies/         # Per-operation policies (XML, including the CIM XML→JSON shaping). Loaded with loadTextContent
│   └── schemas/          # Inbound XSDs (simplified for the demo). The mock side (src/mock) tests use the same files
└── scripts/              # Operational scripts such as start.ps1 / stop.ps1
    ├── predeploy/        # Work before Bicep (3a ① creating resource groups, Azure CLI)
    └── postdeploy/       # Data-plane work after Bicep (3b–3h; "deployment stages" in the implementation skill)
```

- Always deploy from `main.bicep`. Do not deploy a module on its own (dependencies and tag consistency would break).
- `main.bicep` contains only module calls, assembly of resource names, tag definitions, and passing values between modules. Do not define resources in it.
- Build output (`infra/**/main.json`) is not tracked by Git.

## Modules (`infra/modules/<service name>.bicep`)

- Name the file after the service in lowercase, hyphen-separated. Examples: `network.bicep`, `nat-gateway.bicep`, `monitoring.bicep`, `managed-identity.bicep`, `key-vault.bicep`, `storage.bicep`, `event-hubs.bicep`, `api-management.bicep`, `function-app.bicep`, `app-service.bicep`, `foundry.bicep`, `ai-search.bicep`, `cosmos-db.bicep`, `content-safety.bicep`, `fabric-capacity.bicep`, `container-apps.bicep`, `container-registry.bicep`, `policy.bicep`.
- One module includes the service's child resources, Private Endpoints, diagnostic settings, and role assignments.
- When the same service is used in multiple regions (e.g. Key Vault, Log Analytics), call the same module twice with different parameters. Do not create copied modules.
- Every module takes `location` (string) and `tags` (object) as parameters and sets `tags: tags` on every resource that has a `location` (checked by the hook).
- Return values that later modules need (resource IDs, names, managed identity principalIds, subnet IDs) as `output`. Do not output secrets.

## Keeping main.bicep consistent

- Express dependencies by passing a module's outputs into the next module's inputs. Bicep determines the execution order from implicit dependencies, so use `dependsOn` only when an implicit dependency cannot express it.
- Do not contradict the stages in chapter 12.1 of the design for execution order (network, monitoring, Key Vault → data, AI, apps → API Management → Fabric capacity → mock side).
- Assemble resource names in `main.bicep` from the naming rule in chapter 2.1 of the design (`<abbreviation>-ama17[-<component>]-<environment>-<region>-<sequence>`) and pass the finished names to modules.
- Define tags in one place in `main.bicep` and pass the same tags to every module.

  ```bicep
  var requiredTags = { SecurityControl: 'Ignore', CostControl: 'Ignore' }
  var tags = union(commonTags, requiredTags) // commonTags reads infra/tags.json with loadJsonContent (shared with the resource group creation script)
  ```

- Resource group names below are the defaults; the scripts use `AMA17_RG` and `AMA17_MOCK_RG` when set (`environment.example.ps1`), and `main.bicepparam` reads `AMA17_MOCK_RG`. Never hard-code a resource group name in a new script; read these variables with the defaults as fallback.
- The default scope is the receiving side's resource group (`AMA-17-Dev-rg`); call the Central India mock-side modules with `scope: resourceGroup('AMA-17-Dev-Moc-rg')`. One deployment can create resources in both.
- Do not include the 2 resource groups in Bicep; create them with the Azure CLI before deploying (`infra/scripts/predeploy/3a-resource-groups.ps1`), because a resource-group-scoped deployment cannot create resource groups. Each resource group's region matches its contents (`AMA-17-Dev-rg` = `southindia`, `AMA-17-Dev-Moc-rg` = `centralindia`), and its tags are the same values as `tags` in `main.bicep` (common tags + required tags).
- API Management is always on; no conditional deployment or daily deletion (initial proposal of operation option 2 in design 11.1). The start/stop scripts in `infra/scripts/` handle only the Fabric capacity and the mock-side jobs.
- Fabric workspaces and items are not Azure resources, so do not include them in Bicep (put them in `src/fabric/` and create them through the REST API or Git integration). Include the Fabric capacity in Bicep.
- Use `F8` as the Fabric capacity SKU (initial proposal in chapter 11 of the design).

## Verification and deployment

| Stage | Command |
|---|---|
| Create resource groups (first time only, after the user approves) | `az group create -n AMA-17-Dev-rg -l southindia --tags SecurityControl=Ignore CostControl=Ignore <common tags>` (mock side: `-n AMA-17-Dev-Moc-rg -l centralindia`). Put this in a script |
| Build and lint | `az bicep build --file infra/main.bicep` (zero warnings) |
| Check changes | `az deployment group what-if -g AMA-17-Dev-rg -f infra/main.bicep -p infra/main.bicepparam` |
| Deploy | `az deployment group create -g AMA-17-Dev-rg -f infra/main.bicep -p infra/main.bicepparam` |

- Do not use remote templates or registry modules (`br:`, `ts:`), because the hook cannot verify their tags.
