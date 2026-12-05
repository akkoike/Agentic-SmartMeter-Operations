# Agentic SmartMeter Demo: Smart Meter Operations Agent Demo Environment Detailed Design

| Item | Content |
|---|---|
| Document name | Demo Environment Detailed Design (Pattern D minimal configuration) |
| Version | 0.3 (draft. Reflects the results of the 2026-10-30 review. On 2026-10-31, the deployment locations in chapter 12.1 were corrected to match the repository structure, and Python was unified to 3.13. In addition, the required tags, model comparison candidates, and locations of evaluations and tests were added, APIM was changed to always-on, and the budget was changed to USD 1,200 per month. On the same day, the Fabric capacity was changed to F8 and the budget to USD 2,667 per month, after which the budget cap was removed. Further, the regions were changed from Japan East / Japan West to Central India (receiving side) / South India (mock side), and the region abbreviations in resource names were changed to `inc` / `ins`. The mock-side resource group was changed to `AMA-17-Dev-Moc-rg`. On 2026-11-02, the resource groups were changed from using existing ones to being created with the Azure CLI before Bicep (2.1, 2.2, 12.1, 15.1). On the same day, operating patterns A–C in chapter 11 were renamed "operating options 1–3" to distinguish them from configuration patterns A–D, and the reason for not adopting operating option 3 was revised to an operational risk (because it was confirmed that the builder is the subscription owner). On the same day, the common tags `owner` was set to `akkoike` and `expires` to `2027-03-31` (2.2). On the same day, the receiving path from the mock HES/MDMS to APIM was changed to CIM XML over HTTPS, with APIM performing XSD validation and shaping into JSON with policy expressions (C#) (4.3, 6.1, 7.1.1, 7.1.2, 7.4.2, 8.1, 12.1, chapter 13, 15.2 D-Q08). Liquid / xml-to-json and conversion with a Python Function were compared and not adopted). On the same day, immediate execution of the daily processing was added to 12.2 to match specification F-408. On the same day, the receiving side was swapped to South India and the mock side to Central India (the resource-name abbreviations ins / inc were also swapped), and the model deployment was changed to Data Zone Standard (chapters 2–4, 6–7, 9, 11, 14, 15. Because GPT-5.4 models, Foundry Agent Service, and Content Safety cannot be used in Central India). On the same day, to match the revised specification, 7.5.4 (added disconnection `DISCONNECT` to A-03) and 7.7 (disconnection notices and disconnections are approved one at a time) were corrected, and the location of Fabric metadata (a known demo deviation) was added to 7.4.1. On the same day, it was decided that the amounts in chapter 11 are assumptions / reference values and will not be re-estimated with Indian prices (11.1, 15.2 D-Q07). On 2026-11-03, it was added to 4.2 that Log Analytics and Application Insights do not use AMPLS, as a known demo deviation. On the same day, `snet-func` in 4.1 was widened to /26 (10.17.0.64/26) and `snet-app` was moved to 10.17.0.32/27 (so that it is shared by two Flex apps). On 2026-11-21, all amounts were changed from JPY to USD at the estimation rate USD 1 = JPY 150 (11.1, 11.2, 14, 15.2)) |
| Created | 2026-10-30 |
| Version addendum (2026-11-03) | Because the existing names of 4 Storage accounts could not be obtained during the pre-validation of the new environment, the sequence number was changed to 002 with the user's approval (2.1, 3.1, 3.2, chapter 5, 7.3). The name of the Storage account hosting Functions is also listed in 3.2. The configuration, regions, and functions do not change |
| Version addendum (2026-11-04) | During deployment to the new environment, sequence number 001 was already in use for 5 globally unique names (2 Functions, App Service, API Management, Container Registry), so the sequence number was changed to 002 with the user's approval (2.1, 3.1, 3.2, chapters 5, 6, 7). On the same day, AI Search was also changed to 002 because only the creation of 001 repeatedly failed with an internal error (3.2). The configuration, regions, and functions do not change |
| Version addendum (2026-11-04, 2) | Resolution of early check D-Q05: confirmed that app registrations can be created in the new tenant. By the user's decision, the review screen uses Easy Auth (Entra ID) + IP restrictions + PE, app-to-app calls keep using function keys (prioritizing ease of implementation), and the default proposal is to take the approving operator from the Easy Auth sign-in information (chapter 1 DP-01 / DP-02, 3.2, 4.3 N-10, 5.1, 5.4, 7.6, 7.7, 15.1, 15.2) |
| Version addendum (2026-11-04, 3) | Resolution of early check D-Q03: confirmed that the Agent Service standard setup (BYO VNet, AI Search Basic) works. By the user's decision, the agents are built as new agents (Prompt agents + Responses API), and tracing relies mainly on client-side tracing in the execution platform. The role name Azure AI User has changed to Foundry User (3.2, 5.2, 7.5, 7.7, chapter 8) |
| Version addendum (2026-11-04, 4) | Confirmed that the tenant's home region is Central US (Fabric About). Recorded that Fabric metadata being placed outside the country is a known deviation, and that in-country data sovereignty can be maintained by moving it to India through remapping by support (7.4.1, 15.1) |
| Version addendum (2026-11-04, 5) | Resolution of early check D-Q02: created and approved the managed private endpoint to Event Hubs. Workspace inbound protection is not used; inbound is public + Entra ID (a known demo deviation) (4.3 N-08, 7.4.6, 15.2) |
| Version addendum (2026-11-04, 6) | Reflection of the M0 early checks (T-12). D-Q01: APIM Standard v2 cannot validate against a custom CA, so client certificates are validated by thumbprint (in production, choose an APIM tier that can validate against the customer's CA). D-Q08: confirmed that shaping can be done with policy expressions (`GroupBy` cannot be used, so it was written differently; over 1 MB returns 413). Because the Eventstream managed private endpoint is used at feature level Basic (shared access keys only), Event Hubs local authentication is enabled and a Listen-only rule on `evh-ingest` is stored in the Fabric connection (a known demo deviation). Key Vault Secrets User for the review screen is stated explicitly (4.3 N-03, 5.2, 5.3, 5.5, 7.4.1, 15.2) |
| Version addendum (2026-11-04, 7) | All of Fabric was moved to Central India (D-56 in 04). With the South India capacity, Eventstream connected over the public path without using the managed private endpoint and was rejected by the private Event Hubs (measured in T-18). With the new capacity `fcama17devinc001` (resource group stays `AMA-17-Dev-rg`, location Central India) and workspace `ws-ama17-dev-inc`, it was confirmed that the Event Hubs source can connect via the managed private endpoint. The Azure receiving side stays in South India. APIM also puts `dataType` and `requestId` in the body (because the Basic source reads only the body). The old capacity and old workspace will be deleted after ingestion is confirmed (2.1, 2.2, 3.2, 4.3 N-03 / N-05 / N-08, 7.2, 7.4.1, 7.4.6) |
| Version addendum (2026-11-05) | Changed the sample data to 2,000 meters (4 feeders × 10 transformers × 50 meters; assumption) and the past 30 days (D-66 / D-67 in 04, user's decision), in order to make data that can measure the theme's expected outcomes (loss over 20%, collection efficiency). Past data is generated in the Fabric notebook `nb_backfill` with the same generator as the mock side. Sending is split into feeder × interval units, member information (I-04) is split into per-feeder parts, and 6 periods of postpaid billing and payments are added. Exceeding a 10% loss rate is only recorded, and A-01 proposals are triggered by the degree of deterioration from the area's baseline. Added S7 "Investigation of high-loss areas". Added the number of Activator triggers, caps on the number of runs and proposals, and caps on tool output (6.1, 6.2, 7.4.4–7.4.6, 7.5.2, 7.5.3, 12.1, 12.2, 15.1). On the same day, ingestion routing was moved from Eventstream to Eventhouse update policies, and Bronze was changed to Eventhouse OneLake integration and shortcuts (user's decision, T-62 in 06-tasks. 7.4.2–7.4.4, `nb_backfill` in 7.4.6, 8.1) |
| Version addendum (2026-12-03) | The review screen now shows different pages per role using seven app roles, and each kind of proposal can be approved by exactly one role (D-86 in 04-architecture-review, T-83 to T-95 in 06-tasks. User decision 2026-11-29; revised on the user's instruction). Removed the viewer / approver / administrator allow lists, and described the demo-only role switch (known demo deviation) and the production approach (5.4, 7.7) |
| Version addendum (2026-12-05) | On the user's instruction, the training-program name in the title was replaced with "Agentic SmartMeter Demo", and the former numbered prefix was removed from the file names of this document and the related documents. The content does not change |
| Author | Akira Koike (Sr Cloud Solution Architect, Japan CS Data and AI) |
| Parent document | Demo-Environment_Detailed-Specification.md (references function IDs F-xxx, data IDs D-xx, API IDs I-xx) |
| Status | Before review. The remaining open items in chapter 15 will be finalized during the build |

---

## 1. Design Principles

| No | Principle |
|---|---|
| DP-01 | APIM is the only public endpoint. Other PaaS services disable public access and connect via PE. As a demo exception, the review screen is published with Easy Auth (Entra ID) and access restrictions (only the demo device's source IP) (the PE is also kept; 5.4) |
| DP-02 | Authentication to Azure services uses managed identities (keyless). For app-to-app calls, the demo prioritizes ease of implementation and uses function keys managed in Key Vault (app registrations can be created in the new tenant, but this is the user's choice; production replaces them with Entra ID) |
| DP-03 | Agents are given only read-only tools; the execution platform registers proposals after validation |
| DP-04 | Azure does not connect to the OT side. The mock HES/MDMS pulls the proposals |
| DP-05 | Because a 15-minute batch is assumed, use consumption-based services (Functions Flex, Container Apps) and a capacity that can be paused (Fabric F8) |
| DP-06 | Attach a request ID and run ID to all processing so that it can be traced in Application Insights and WORM |
| DP-07 | Create all resources with Bicep (implemented with VS Code + GitHub Copilot) so that they can be deleted and re-created in bulk after the demo |
| DP-08 | No budget cap is set; costs are estimated and presented (chapter 11) |

---

## 2. Naming Conventions and Resource Group Structure

### 2.1 Naming conventions (compliant with Cloud Adoption Framework)
Azure resources follow the CAF "naming conventions" and "resource abbreviations" and use the following format.

`<resource type abbreviation>-<workload>[-<component name>]-<environment>-<region>-<sequence number>`

| Element | Value |
|---|---|
| Workload | `ama17` |
| Component name (only when there are multiple of the same type) | e.g. `agentrun`, `propapi`, `review`, `metersim`, `mockhes` |
| Environment | `dev` |
| Region | `inc` (Central India, Pune), `ins` (South India, Chennai) |
| Sequence number | From `001` |

- Resources that cannot use hyphens (storage accounts, Container Registry, Fabric capacity) use lowercase alphanumerics without separators (e.g. `stama17devins002`, `crama17devinc002`, `fcama17devinc001`)
- For resources with length limits (Key Vault up to 24 characters, storage up to 24 characters), shorten the component name
- The resource groups use the 2 predetermined names (they differ from the CAF format, but the decided names take precedence)

### 2.2 Resource groups

| Resource group (created with Azure CLI) | Region of the deployed resources | Contents |
|---|---|---|
| `AMA-17-Dev-Moc-rg` | Central India (Pune) | Mock smart meters, mock HES/MDMS, member information samples, mock-side network and logs |
| `AMA-17-Dev-rg` | South India (Chennai) | Everything on the receiving side (network, APIM, Event Hubs, Functions, Storage, App Service, Key Vault, Foundry, Content Safety, AI Search, Cosmos DB, Fabric capacity (the resource is in this group, location Central India; D-56), monitoring) |

- Both are created with the Azure CLI (`az group create`) before the Bicep deployment and built new from an empty state. Because Bicep deploys at the resource group scope, it cannot create resource groups. The region of each resource group is the same as its contents (`AMA-17-Dev-rg` = `southindia`, `AMA-17-Dev-Moc-rg` = `centralindia`), and the tags are the same as the common tags below
- The builder is the subscription owner (confirmed 2026-11-02)
- The Fabric workspace `ws-ama17-dev-inc` is not an Azure resource, so it is managed by assigning it to capacity `fcama17devinc001`

Common tags: `project=ama17`, `env=dev`, `owner=akkoike`, `expires=2027-03-31`, `schedule=weekday-0900-2000`, `SecurityControl=Ignore`, `CostControl=Ignore` (the last 2 are required; a repository hook checks them in IaC and deployment commands). `owner` and `expires` were decided by the user on 2026-11-02 (`expires` is the scheduled deletion date of the demo environment)

---

## 3. Resource List

### 3.1 Central India (mock side)

| Name (proposed) | Service | SKU / settings | Purpose (spec ID) |
|---|---|---|---|
| `cae-ama17-dev-inc-001` | Container Apps environment | Workload profiles (consumption), VNet integration | Execution environment |
| `caj-ama17-metersim-dev-inc-001` | Container Apps Job | Scheduled execution (normally `*/15 * * * *`, accelerated mode `* * * * *`) | Mock meters (F-101 to F-106) |
| `caj-ama17-hespush-dev-inc-001` | Container Apps Job | Scheduled execution (15 min / 1 min) | Sending meter readings and grid measurements (F-202, F-204) |
| `caj-ama17-hespull-dev-inc-001` | Container Apps Job | Scheduled execution (5 min) | Retrieving proposals and sending acknowledgments (F-206, F-207) |
| `caj-ama17-custpush-dev-inc-001` | Container Apps Job | Scheduled execution (once a day) | Sending member information (F-205) |
| `ca-ama17-mockhes-dev-inc-001` | Container App | Min 0, max 1 replica | Mock HES/MDMS API and status screen (F-201, F-203, F-209) |
| `stama17mockdevinc002` | Storage (StorageV2, LRS) | Table / Blob | Storing meter readings, events, member information, and received proposals |
| `kv-ama17mock-dev-inc-001` | Key Vault (Standard) | RBAC mode | Client certificate, APIM subscription key |
| `vnet-ama17-dev-inc-001` | VNet | `10.18.0.0/22` | Container Apps integration |
| `ng-ama17-dev-inc-001` + `pip-ama17-ng-dev-inc-001` | NAT Gateway + static public IP | 1 IP | Fix the source IP and register it in the APIM allow list |
| `log-ama17-dev-inc-001` | Log Analytics | Daily cap 0.1 GB | Mock-side logs |
| `crama17devinc002` | Container Registry | Basic | Storing the mock-side container image `ama17-mock` |
| `id-ama17-mock-dev-inc-001` | User-assigned managed identity | — | Mock-side jobs connect to Key Vault, Storage, and Container Registry |

### 3.2 South India (receiving side)

| Name (proposed) | Service | SKU / settings | Purpose |
|---|---|---|---|
| `apim-ama17-dev-ins-002` | API Management | Standard v2, outbound VNet integration. Always on (chapter 11) | The only public entry point (F-301 to F-305) |
| `evhns-ama17-dev-ins-001` | Event Hubs namespace | Standard, 1 TU, public access disabled, PE | Receiving buffer (C-04) |
| `func-ama17-agentrun-dev-ins-002` | Functions (Flex Consumption, Python) | VNet integration, 0 always-ready instances | Agent execution and read tools (C-07) |
| `func-ama17-propapi-dev-ins-002` | Functions (Flex Consumption, Python) | VNet integration, inbound via PE | Proposal API (F-601 to F-605) |
| `stama17devins002` | Storage (StorageV2, LRS) | Public access disabled, PE (blob, queue, table) | Proposal queue, ledger, WORM (C-08) |
| `stama17fndevins002` | Storage (StorageV2, LRS) | Public access disabled, PE, no shared key | Host and deployment container for the 2 Functions apps. Separated from the proposal store (T-04) |
| `app-ama17-review-dev-ins-002` + `asp-ama17-dev-ins-001` | App Service (Linux, B1) | Easy Auth (Entra ID, single tenant) + access restrictions (only the demo device's source IP), PE | Review screen (F-701 to F-706) |
| `kv-ama17-dev-ins-001` | Key Vault (Standard) | RBAC mode, PE | APIM server certificate, client CA certificate |
| `aif-ama17-dev-ins-001` + `proj-ama17-agents-dev` | Foundry resource + project | Network isolation, PE | Agents (C-06) |
| `gpt-54-mini` (deployment) | Azure OpenAI model | GPT-5.4 mini, Data Zone Standard (inference within the APAC data zone; acceptable for the demo because it uses sample data; in production choose based on data processing location requirements), Batch optional for daily processing | Agent inference |
| `cs-ama17-dev-ins-001` | Content Safety | S0, PE | Safety checks on output and input (G-05) |
| `fcama17devinc001` | Fabric capacity | F8 (newly purchased; paused outside weekdays 9:00–20:00). Location Central India (D-56; because in South India Eventstream cannot use managed private endpoints) | Analytics platform (C-05) |
| `log-ama17-dev-ins-001` | Log Analytics | Daily cap 0.5 GB, 30-day retention | Platform logs (F-803) |
| `appi-ama17-dev-ins-001` | Application Insights (workspace-based) | Sampling disabled (demo) | Tracing of agents and APIs (F-801) |
| `srch-ama17-dev-ins-002` | AI Search | Basic, PE | Dependent resource of the Foundry Agent Service standard setup (private) |
| `cosno-ama17-dev-ins-001` | Cosmos DB for NoSQL | Serverless, PE | Storing Agent Service conversations (dependent resource of the standard setup) |
| `stama17agtdevins002` | Storage (StorageV2, LRS) | PE | Agent Service file storage (dependent resource of the standard setup) |
| `vnet-ama17-dev-ins-001` | VNet | `10.17.0.0/22` | Private network |

---

## 4. Network Design

### 4.1 Address design (South India `vnet-ama17-dev-ins-001` 10.17.0.0/22)

| Subnet | Address | Delegation | Purpose |
|---|---|---|---|
| `snet-apim` | 10.17.0.0/27 | Microsoft.Web/serverFarms | Outbound VNet integration for APIM Standard v2 |
| `snet-app` | 10.17.0.32/27 | Microsoft.Web/serverFarms | Outbound VNet integration for App Service |
| `snet-func` | 10.17.0.64/26 | Microsoft.App/environments | VNet integration for Functions Flex (shared by 2 apps; /26 is recommended when shared by multiple Flex apps) |
| `snet-pe` | 10.17.1.0/26 | None | Private endpoints (named `pep-<target resource name>`) |
| `snet-agent` | 10.17.2.0/24 | Microsoft.App/environments | Private execution for the Foundry Agent Service standard setup (BYO VNet) |

Central India `vnet-ama17-dev-inc-001` 10.18.0.0/22: `snet-aca` 10.18.0.0/23 (delegated to Microsoft.App/environments, associated with the NAT Gateway)

The minimum subnet sizes follow each service's requirements and are checked before the build.

### 4.2 Private endpoints and DNS

| Target | Sub-resource | Private DNS zone |
|---|---|---|
| Event Hubs | namespace | `privatelink.servicebus.windows.net` |
| Storage (proposals) | blob / queue / table | `privatelink.blob.core.windows.net` and the queue / table zones |
| Key Vault | vault | `privatelink.vaultcore.azure.net` |
| Functions (proposal API) / App Service | sites | `privatelink.azurewebsites.net` |
| Foundry / Azure OpenAI | account | `privatelink.cognitiveservices.azure.com`, `privatelink.openai.azure.com`, `privatelink.services.ai.azure.com` |
| Content Safety | account | `privatelink.cognitiveservices.azure.com` |
| AI Search | searchService | `privatelink.search.windows.net` |
| Cosmos DB | Sql | `privatelink.documents.azure.com` |
| Fabric workspace (Private Link) | — | `privatelink.analysis.windows.net` and others (follow Fabric's requirements; to be confirmed) |

Log Analytics and Application Insights do not use an Azure Monitor Private Link Scope and are used through their public endpoints (a known demo deviation; decided by the user on 2026-11-03). Data is stored in an in-country workspace, and Application Insights ingestion uses Entra ID authentication (local authentication disabled). In production, make them private with AMPLS.

### 4.3 Communication paths and allow rules

| No | Source | Destination | Protocol / port | Path | Control |
|---|---|---|---|---|---|
| N-01 | Mock-side jobs (NAT static IP) | APIM gateway | HTTPS 443 (TLS 1.2+, mTLS). Receiving path uses CIM XML; proposal retrieval and acknowledgment use JSON | Internet | APIM IP allow list, client certificate, subscription key, XSD validation |
| N-02 | APIM | Event Hubs | HTTPS 443 (JSON) | VNet integration → PE | Managed identity (Azure Event Hubs Data Sender) |
| N-03 | Event Hubs | Fabric Eventstream | AMQP 5671 | Managed private endpoint (chapter 15 D-Q02; from Event Hubs in South India to Fabric in Central India, in-country inter-region communication; D-56) | The Event Hubs source is at feature level Basic. The key of the Listen-only shared access rule on `evh-ingest` is stored in the Fabric connection (a known demo deviation; production uses a configuration without shared keys). The connection is created in the Fabric portal with "Test connection" unchecked (the connection API cannot skip the test). Alternative in 7.4.6 |
| N-04 | APIM | Proposal API (Functions) | HTTPS 443 | VNet integration → PE | Function key (5.3) |
| N-05 | Activator | Agent execution (Functions) | HTTPS 443 | Fabric (Central India) → Functions (South India) (chapter 15 D-Q04; in-country inter-region communication, D-56) | Function key. Alternative is triggering via a Fabric Notebook |
| N-06 | Agent execution | Foundry / Azure OpenAI / Content Safety | HTTPS 443 | VNet integration → PE | Managed identity |
| N-07 | Foundry Agent Service | Read tool API (Functions) | HTTPS 443 | Private (BYO VNet) | Key authentication, only allowed tools |
| N-08 | Read tool API | Fabric SQL analytics endpoint | TDS 1433 | Demo: public endpoint (workspace inbound protection not used; result of D-Q02 on 2026-11-04; in-country inter-region communication from South India to Central India, D-56). Production: workspace Private Link | Managed identity, Viewer permission only |
| N-09 | Agent execution, proposal API, App Service | Storage | HTTPS 443 | PE | Managed identity |
| N-10 | Operator's device | App Service | HTTPS 443 | Demo: public with Easy Auth + IP restrictions (when opening from the demo device, disconnect the corporate VPN and reach it from the home connection). Production: PE + Entra Private Access | Sign in with Entra ID (Easy Auth). Conditional Access is assumed (5.4) |

No path is created from Azure to the mock side (Central India) (AC-03).

### 4.4 NSG
- `snet-pe`: allow only 443 from within the VNet. Deny everything else
- `snet-aca` (Central India): allow only outbound 443 (destination is APIM's public IP)

---

## 5. Identity and Access Design

### 5.1 Assumptions (tenant constraints)
- The demo is built and operated in an Azure subscription in a tenant where the user is a member (the subscription was re-created on 2026-11-03, changing from the corporate tenant). App registrations can be created in this tenant (confirmed 2026-11-04; 15.1). Security groups and Conditional Access policies are not created in the demo
- Conditional Access for the review screen is written into the design as "assumed to be already applied" and is not configured in the demo (in production it is applied in the utility's Entra ID)
- Service-to-service authentication uses **managed identities (Azure RBAC)** and **function keys stored in Key Vault** (function keys are the user's choice, prioritizing ease of implementation). The app registration is used only for sign-in to the review screen (Easy Auth)

### 5.2 Managed identities and permissions (Azure RBAC)

| Principal | Target | Role |
|---|---|---|
| APIM (system-assigned) | Event Hubs | Azure Event Hubs Data Sender |
| APIM | `kv-ama17-dev-ins-001` | Key Vault Secrets User (referencing function keys and CA certificates) |
| Fabric workspace identity | Event Hubs | None (Eventstream connects with a shared access rule; 4.3 N-03) |
| `func-ama17-agentrun-dev-ins-002` (system-assigned) | Foundry project | Foundry User (formerly Azure AI User) |
| Same as above | Content Safety | Cognitive Services User |
| Same as above | `stama17devins002` | Storage Queue Data Contributor, Storage Table Data Contributor, Storage Blob Data Contributor |
| Same as above | Fabric workspace | Viewer. Read-only on the SQL analytics endpoint |
| `func-ama17-propapi-dev-ins-002` (system-assigned) | `stama17devins002` | Storage Queue / Table / Blob Data Contributor |
| `app-ama17-review-dev-ins-002` (system-assigned) | `stama17devins002` | Storage Table Data Reader, Storage Blob Data Reader |
| Same as above | `kv-ama17-dev-ins-001` | Key Vault Secrets User (Key Vault references for function keys and the Easy Auth secret) |
| Foundry project (system-assigned) | AI Search, Cosmos DB, `stama17agtdevins002` | Roles required for the standard setup (Search Index Data Contributor, Cosmos DB Built-in Data Contributor, Storage Blob Data Contributor) |
| `id-ama17-mock-dev-inc-001` | Mock-side Key Vault, Storage, Container Registry | Key Vault Secrets User, Storage Table/Blob Data Contributor, AcrPull |
| Builder (demo presenter) | Both resource groups | Owner (uses the existing assignment) |

### 5.3 Service-to-service call authentication

| Call | Method |
|---|---|
| Mock HES/MDMS → APIM | Client certificate (mutual TLS; validated by thumbprint, 5.5) + subscription key + source IP restriction |
| Fabric Eventstream → Event Hubs | Listen-only shared access rule on `evh-ingest` (stored in the Fabric connection; a known demo deviation, 4.3 N-03) |
| APIM → Proposal API (Functions) | Function key (named value referencing Key Vault). The proposal API accepts only via PE; public access is disabled |
| Fabric pipeline / Activator → Agent execution | Function key (stored in the Fabric connection information). The reachable path is decided by the check results in 7.4.6 |
| Foundry Agent Service → Read tools | OpenAPI tool key authentication (function key stored in the Foundry project connection) |
| Review screen → Proposal API (approval) | Function key (App Service Key Vault reference) |
| Functions, APIM → Azure services | Managed identity |

### 5.4 Review screen sign-in and roles
- **Design assumption**: the review screen is signed in to with Entra ID, and Conditional Access (MFA, compliant devices) is applied
- **Demo implementation**: enable App Service authentication (Easy Auth) with the Microsoft identity platform (single-tenant app registration), and restrict the users who can sign in to the demo presenters. In addition, keep App Service access restrictions (allow only the demo device's source IP; deny by default) and keep the PE as well. Do not store the client secret in plain text (use a Key Vault reference, etc.). Display "Production uses Entra ID + Conditional Access + private network" on the screen
- **Recording the operator**: the server side of the review screen fills in the operator of approvals and rejections from the Easy Auth sign-in information (object ID, UPN) (default proposal; values entered on the screen are not used)
- **Roles**: seven app roles are defined on the review screen's app registration (A Control room `ControlRoom.Approver`, B Head-end operations `HeadEnd.Operator`, C Field office `Field.Dispatcher`, D Energy audit `EnergyAudit.Approver`, E Vigilance `Vigilance.Approver`, F Collections `Collections.Approver`, G Consumer protection `ConsumerProtection.Admin`). Roles are judged from `roles` in the sign-in information passed by Easy Auth; with none of the seven, the response is 403. Each kind of proposal can be approved by exactly one role (`LOSS_INVESTIGATION`→D, `THEFT_CASE_CANDIDATE`→E, `LOW_CREDIT_NOTICE`, `DISCONNECT_NOTICE`, `DISCONNECT`, `RECONNECT`→B, `OUTAGE_DISPATCH`→A, `COLLECTION_MESSAGE`→F). The table is kept in one settings file (`src/shared/roles.json`) and checked by both the review screen server and the proposal API (403 on mismatch; bulk approvals are checked one by one). The viewer / approver / administrator allow lists are removed (the entry-level restriction to the demo presenters remains)
- **Demo-only role switch (known demo deviation)**: the operator has one account, so all seven roles are assigned to it, and only when the app setting `AMA17_ROLE_SWITCH=true` is set can a role be selected on screen and played one at a time. Only roles in the token can be selected, and the server checks them on every request. The acting role is shown on every page, and decision records keep the real person and the acting role (`actingRole`, `page`, `roleSwitch`). When the switch is off, a person with two or more roles gets 403
- **Production**: one role per person is managed by assigning app roles to groups (Entra ID P1 or higher), and the role switch is not used. The proposal API validates `roles` in the user's token with On-Behalf-Of

### 5.5 Certificates
- Create a self-signed CA for the demo for APIM client authentication (demo only)
- The client certificate is stored in `kv-ama17mock-dev-inc-001` and loaded by the jobs at runtime. Valid for 90 days
- On the APIM side, register the client certificate's thumbprint as a named value and validate the thumbprint and expiry with a policy (changed 2026-11-04, because APIM Standard v2 cannot trust a custom CA, and matching only the issuer name would let a fake CA through). When the certificate is re-created, also update the named value
- In production, choose an APIM tier that can validate against the customer's CA (v2 cannot validate against a private CA)

---

## 6. Detailed Design of the Mock Side (Central India)

### 6.1 Container structure
A single container image `ama17-mock` (stored in `crama17devinc002`) (Python 3.13) switches the job type by its startup arguments.

| Job / app | Startup arguments | Processing |
|---|---|---|
| `caj-ama17-metersim-dev-inc-001` | `simulate --mode {normal,accelerated} --seed 42` | Generate 15-minute values and events from the previous time up to now (the data time when accelerated) and save them to Tables `readings` / `events` |
| `caj-ama17-hespush-dev-inc-001` | `push readings,events,feeder` | Group unsent data by `batchId`, assemble it into CIM XML (specification 7.2–7.3), and send it to APIM. On success, update `sentAt`. One batch is 1 interval of 1 feeder (up to 500 meters); if the assembled XML exceeds 900 KB, split it in half. `batchId` is determined from the feeder, interval, and part number (D-66) |
| `caj-ama17-hespull-dev-inc-001` | `pull proposals` | `GET /v1/proposals` → save to Table `proposals` → `ack(received)`. Depending on the scenario settings, also return `executed` / `failed` (I-05 and I-06 are JSON). Cap the number of items per retrieval (default 20) |
| `caj-ama17-custpush-dev-inc-001` | `push customers` | Extract only the items to send from the member information and send them as a snapshot in a simplified member information profile XML (specification 7.3). Split into per-feeder parts, giving the same `snapshotId` a part number and part count (split in half if over 900 KB). For postpaid customers, add the billed amount, paid amount, due date, and days overdue for the past 6 periods (D-66 / D-67) |
| `ca-ama17-mockhes-dev-inc-001` | `serve` | Status screen (send history, received proposals), scenario injection operations (F-103) |

### 6.2 Mock-side data storage

| Table / Blob | Partition key | Row key | Contents |
|---|---|---|---|
| `readings` | Interval (`yyyyMMddHHmm`) | meterId | D-01 + send status. The 2,000 rows per interval are written in transactions of 100 rows. Sent rows are deleted after 3 days (configurable). Past data (`nb_backfill`) is not stored here (D-66) |
| `events` | meterId | occurredAt + eventId | D-02 + send status |
| `feeder` | assetId | intervalStart | D-03 |
| `customers` | `CUS` | customerId | D-04 (includes fictitious names and addresses) |
| `proposals` | agent | proposalId | Received proposals and acknowledgment status |
| Blob `seed/` | — | — | Scenario definitions (YAML), member information samples (CSV) |

### 6.3 Scenario definition (example)

```yaml
scenario: S3_theft
seed: 42
meters:
  - id: MTR-0001
    inject:
      - at: "2026-11-02T03:00:00Z"
        event: MAGNETIC_TAMPER
      - from: "2026-11-02T03:00:00Z"
        to:   "2026-11-04T03:00:00Z"
        consumptionFactor: 0.35   # Reduce the measured value to 35%
        assets:
  - id: TR-01
    commercialLossAddKWh: 0.12    # Added loss per 15 minutes
```

---

## 7. Detailed Design of the Receiving Side (South India)

### 7.1 APIM

#### 7.1.1 API definitions

| API | Operations | Request format | Backend |
|---|---|---|---|
| `ama17-ingest` (path `/v1`) | I-01 to I-04 | CIM XML (converted to JSON in APIM) | Event Hubs REST (`https://evhns-ama17-dev-ins-001.servicebus.windows.net/evh-ingest/messages`) |
| `ama17-proposals` (path `/v1/proposals`) | I-05, I-06 | JSON | `func-ama17-propapi-dev-ins-002` (via PE) |

Both APIs are registered in the product `ama17-mock-hes` (subscription required, approval required).

The XML schemas (XSD, simplified versions for the demo) are registered as APIM schemas (Bicep `Microsoft.ApiManagement/service/schemas`, type XML).

| Schema ID | Target | Contents |
|---|---|---|
| `cim-meterreadings` | I-01, I-03 | IEC 61968-100 envelope + IEC 61968-9 MeterReadings (simplified) |
| `cim-enddeviceevents` | I-02 | IEC 61968-100 envelope + IEC 61968-9 EndDeviceEvents (simplified) |
| `ama17-customers` | I-04 | IEC 61968-100 envelope + a custom profile equivalent to CustomerAgreement |

The same XSD files are also used in the tests of the mock-side sender (`src/mock`) so that the XML sent and APIM's validation do not diverge.

#### 7.1.2 Policy (receiving path example: I-01)

Processing is done in the order validate → shape → relay. Shaping is needed because CIM MeterReadings hold a value per measurement item (ReadingType), so the values must be regrouped into 1 record per meter and interval. Liquid (`set-body` with `template="liquid"`) is not suited to grouping, so a policy expression (C#) builds a `JObject` from an `XDocument` (confirmed in Microsoft Learn "API Management policy expressions" that `Body.As<XDocument>()`, `XElement`, and `JObject` can be used). The `xml-to-json` policy is not used because it produces JSON that keeps the CIM nesting.

```xml
<inbound>
  <base />
  <ip-filter action="allow">
    <address>{{mock-nat-ip}}</address>
  </ip-filter>
  <validate-client-certificate validate-revocation="false" validate-trust="true"
      validate-not-before="true" validate-not-after="true" ignore-error="false">
    <identities>
      <identity issuer-certificate-id="ama17-demo-ca" />
    </identities>
  </validate-client-certificate>
  <rate-limit-by-key calls="60" renewal-period="60" counter-key="@(context.Subscription.Id)" />
  <validate-content unspecified-content-type-action="prevent" max-size="1048576"
      size-exceeded-action="prevent" errors-variable-name="schemaErrors">
    <content type="application/xml" validate-as="xml" schema-id="cim-meterreadings" action="prevent" />
  </validate-content>
  <set-header name="X-Request-Id" exists-action="skip">
    <value>@(context.RequestId.ToString())</value>
  </set-header>
  <!-- Shape the CIM XML (MeterReadings) into flat JSON per meter × interval (specification 6.2) -->
  <set-body>@{
    var doc = context.Request.Body.As<XDocument>(preserveContent: false);
    XNamespace m = "http://iec.ch/TC57/2011/schema/message";
    XNamespace r = "http://iec.ch/TC57/2011/MeterReadings#";
    var header = doc.Root.Element(m + "Header");
    var readings = new JArray();
    foreach (var mr in doc.Descendants(r + "MeterReading")) {
      var meterId = (string)mr.Element(r + "Meter").Element(r + "mRID");
      var groups = mr.Elements(r + "Readings")
        .GroupBy(x => (string)x.Element(r + "timePeriod").Element(r + "start"));
      foreach (var g in groups) {
        var first = g.First().Element(r + "timePeriod");
        var row = new JObject {
          ["meterId"] = meterId,
          ["intervalStart"] = g.Key,
          ["intervalMinutes"] = (int)(DateTime.Parse((string)first.Element(r + "end")) - DateTime.Parse(g.Key)).TotalMinutes
        };
        foreach (var x in g) {
          var type = (string)x.Element(r + "ReadingType").Attribute("ref");
          row[type] = (decimal)x.Element(r + "value");
          var q = x.Element(r + "ReadingQualities")?.Element(r + "ReadingQualityType")?.Attribute("ref");
          if (q != null) { row["quality"] = (string)q; }
        }
        readings.Add(row);
      }
    }
    return new JObject {
      ["batchId"] = (string)header.Element(m + "MessageID"),
      ["hesId"] = (string)header.Element(m + "Source"),
      ["sentAt"] = (string)header.Element(m + "Timestamp"),
      ["schemaVersion"] = (string)header.Element(m + "Revision"),
      ["readings"] = readings
    }.ToString();
  }</set-body>
  <set-header name="Content-Type" exists-action="override">
    <value>application/json</value>
  </set-header>
  <!-- Attach the data type as a custom header (becomes an application property in Event Hubs; used for routing in Eventstream) -->
  <set-header name="dataType" exists-action="override">
    <value>@(context.Operation.Id)</value><!-- Set the operation IDs to readings / events / feeder-readings / customers -->
  </set-header>
  <authentication-managed-identity resource="https://eventhubs.azure.net" />
  <set-backend-service base-url="https://evhns-ama17-dev-ins-001.servicebus.windows.net/evh-ingest" />
  <rewrite-uri template="/messages" />
</inbound>
<outbound>
  <base />
  <return-response>
    <set-status code="202" reason="Accepted" />
  </return-response>
</outbound>
```

- How client certificates are handled in Standard v2 (custom domain and certificate request settings) is checked during the build
- I-02 to I-04 take the same form, with the schema ID and the shaping expression changed per operation. Policies are split into per-operation files (`infra/apim/policies/`) and loaded together with the XSDs (`infra/apim/schemas/`) using Bicep's `loadTextContent`
- Because the shaping expressions run only inside APIM, pairs of representative XML and expected JSON are placed in `tests/integration` and compared through APIM after deployment. The same tests also confirm that XML that does not match the XSD returns 400
- Whether `GroupBy`, `DateTime.Parse`, and the like can be used in policy expressions, and the processing time for 1 MB of XML, are checked during the build (15.2 D-Q08)
- The original CIM XML is not stored inside Azure (the converted JSON is kept in Bronze as the raw data). If retention of the original is required in production, consider a method that keeps the pre-conversion XML in WORM
- Diagnostic settings: gateway logs to Log Analytics. Bodies are not logged (F-305)

### 7.2 Event Hubs

| Item | Setting |
|---|---|
| Event hub | `evh-ingest` (2 partitions, 1-day retention) |
| Consumer groups | `evhcg-eventstream` (for Fabric), `evhcg-debug` (for investigation) |
| Message attributes | Application properties `dataType` (readings / events / feeder-readings / customers) and `requestId`. The same values are also put in the JSON body (because the Eventstream Basic source reads only the body; 2026-11-04) |
| Network | Public access disabled, PE; allowing trusted Microsoft services only in the alternative case (7.4.6) |
| Extension for production | Add Standard TUs, or Premium / Dedicated. Redesign the number of partitions for production |

### 7.3 Proposal store (Storage `stama17devins002`)

| Type | Name | Contents |
|---|---|---|
| Queue | `q-proposals-new` | Validated new proposals (for notification to the review screen) |
| Table | `proposals` | Proposal ledger (PK = status, RK = proposalId; the row is moved when the status changes). Optimistic concurrency with ETag |
| Table | `runs` | Agent run records (run ID, trigger type, counts, token counts) |
| Blob (WORM) | `audit` | Appended per status to `proposals/{yyyy}/{mm}/{dd}/{proposalId}/{seq}-{status}.json`. Time-based retention policy of 7 days (no lock), versioning enabled |
| Blob | `evidence` | Snapshots of supporting data (time-series excerpts for charts) |

### 7.4 Fabric

#### 7.4.1 Workspace and capacity
- Assign workspace `ws-ama17-dev-inc` to capacity `fcama17devinc001` (F8, Central India) (re-created on 2026-11-04 from `ws-ama17-dev` / `fcama17devins001` in South India; a workspace cannot be moved to a capacity in a different region; D-56)
- The capacity runs only during demo hours. Pausing and resuming are done with an operations script (manually or on an Azure Automation schedule) (11.3, chapter 12)
- Enable the workspace identity and use it for authentication such as SQL connections (Event Hubs is connected with a shared access rule; 4.3 N-03)
- Data location: OneLake and compute are placed in the capacity's region (Central India), but tenant metadata (permissions, names of workspaces and items, report metadata, etc.) stays in the tenant's home region (Microsoft Learn "Configure Multi-Geo support for Fabric"). The demo tenant's home region is Central US (Central US (Iowa); confirmed on 2026-11-04 in Fabric's "About Fabric"), which is outside the country, so this is treated as a known demo deviation. Do not put customer information in names, descriptions, or query text, and do not use features processed in the home region (Power BI dashboards and data alerts, screenshots, detailed metadata scanning)
- How to move the home region in-country: if a global administrator of the tenant asks Microsoft support for a "tenant remapping", the home region can be changed to India, and Fabric metadata can also be kept in-country to maintain data sovereignty (Microsoft Learn "Move your Power BI tenant to a different region"). It cannot be changed by oneself. There is downtime and Fabric / Power BI content is lost, so a backup beforehand and a restore afterward are needed (the burden is smaller early in the build when there is little content). For the demo, by the user's decision, no remapping is done (2026-11-04). In production, use a tenant whose home region is in-country, or request remapping

#### 7.4.2 Eventstream `es_ingest`

| Element | Setting |
|---|---|
| Source | Azure Event Hubs (`evh-ingest` / `evhcg-eventstream`, format JSON) |
| Transformation | None (the JSON shaped by APIM is passed through as is) |
| Output | Ingestion table `RawIngest` in KQL database `kqldb_ama17` of Eventhouse `evhouse_ama17` (1 row per message, ProcessedIngestion. Specify the item ID of the KQL database as the destination database name) |
| Routing | Eventhouse update policies route by `dataType` in the body and expand the arrays (readings → `Readings`, events → `MeterEvents`, feeder-readings → `FeederReadings`, customers → `CustomerSnapshots` (1 row per part)). 7.4.3 |
| Bronze | `RawIngest` and `CustomerSnapshots` are turned into Delta with OneLake integration and referenced from Lakehouse `lh_ama17` via shortcuts `bronze_raw` and `bronze_customers`. 7.4.4 |

(Revised 2026-11-05. Originally, the configuration branched and expanded by `dataType` inside Eventstream and wrote separately to Eventhouse and Lakehouse. Because Eventstream output cannot keep the JSON as a string in a single column, and the columns differ per data type, making it hard to consolidate Bronze into 1 table, the routing was moved to Eventhouse update policies. The transformations can be managed in the repository as KQL scripts (`src/fabric/kqldb_ama17/`), and the Eventstream processing capacity is also small. Measured at about 6 seconds from Event Hubs until queryable. T-62 in 06-tasks)

#### 7.4.3 Eventhouse `evhouse_ama17` (KQL database `kqldb_ama17`)

The source of truth for the schema is `src/fabric/kqldb_ama17/DatabaseSchema.kql` (tables, routing functions, update policies, retention periods) and `OneLake.kql` (OneLake integration), applied by `infra/scripts/postdeploy/3e-fabric-items.ps1`. Main tables:

```kusto
// For ingestion (1 row per message; source of Bronze bronze_raw)
.create-merge table RawIngest (
  dataType: string, requestId: string, batchId: string, hesId: string, sentAt: datetime, schemaVersion: string,
  readings: dynamic, events: dynamic, feederReadings: dynamic,
  snapshotId: string, partNumber: int, partCount: int, snapshotAt: datetime, customers: dynamic,
  EventProcessedUtcTime: datetime, PartitionId: long, EventEnqueuedUtcTime: datetime)

.create-merge table Readings (
  meterId: string, intervalStart: datetime, intervalMinutes: int,
  importKWh: real, exportKWh: real, voltageV: real, currentA: real,
  powerFactor: real, quality: string, balance: real,
  batchId: string, requestId: string, ingestedAt: datetime)

.create-merge table MeterEvents (
  eventId: string, meterId: string, occurredAt: datetime,
  eventType: string, severity: string, attributes: dynamic,
  batchId: string, requestId: string, ingestedAt: datetime)

.create-merge table FeederReadings (
  assetId: string, assetType: string, intervalStart: datetime,
  suppliedKWh: real, batchId: string, requestId: string, ingestedAt: datetime)

// Member information (1 row per part; source of Bronze bronze_customers)
.create-merge table CustomerSnapshots (
  snapshotId: string, partNumber: int, partCount: int, snapshotAt: datetime,
  hesId: string, schemaVersion: string, customers: dynamic, requestId: string, ingestedAt: datetime)

// Routing: RouteReadings(), RouteEvents(), RouteFeederReadings(), RouteCustomerSnapshots() are set as
// the update policy (Source = RawIngest) of each table. Retention (demo) is 120 days for all
```

Anomaly detection KQL (referenced by Activator)

```kusto
// AQ-01 Concentrated outages: 2 or more under the same transformer within 15 minutes
MeterEvents
| where occurredAt > ago(15m) and eventType == "POWER_OUTAGE"
| lookup kind=leftouter (external_table("ext_customers") | project meterId, transformerId) on meterId
| summarize meters = dcount(meterId), first = min(occurredAt) by transformerId
| where meters >= 2

// AQ-02 Tamper events
MeterEvents
| where occurredAt > ago(15m) and eventType in ("COVER_OPEN","MAGNETIC_TAMPER")

// AQ-03 Low balance: latest value at or below the threshold (default 100)
Readings
| where intervalStart > ago(1h) and isnotnull(balance)
| summarize arg_max(intervalStart, balance) by meterId
| where balance <= 100

// AQ-04 Sudden change in consumption: last 24 hours below 40% of the same-hour average over the past 28 days
let base = Readings
  | where intervalStart between (ago(29d) .. ago(1d))
  | summarize baseKWh = avg(importKWh) by meterId, hour = hourofday(intervalStart);
Readings
| where intervalStart > ago(1d)
| summarize recentKWh = avg(importKWh) by meterId, hour = hourofday(intervalStart)
| join kind=inner base on meterId, hour
| summarize ratio = avg(recentKWh / baseKWh) by meterId
| where ratio < 0.4
```

(`ext_customers` is a shortcut to Lakehouse `silver_customers`. The name is finalized during the build)

#### 7.4.4 Lakehouse `lh_ama17` (Delta tables)

| Layer | Table | Main columns | Created by |
|---|---|---|---|
| Bronze | `bronze_raw` | Columns of `RawIngest` (dataType, requestId, batchId, hesId, sentAt, schemaVersion, readings / events / feederReadings / customers (dynamic), part number, part count, etc.) | Eventhouse OneLake integration + shortcut (revised 2026-11-05; the original plan was to write a payload(json) column from Eventstream) |
| Bronze | `bronze_customers` | Columns of `CustomerSnapshots` (snapshotId, partNumber, partCount, snapshotAt, customers (dynamic), requestId, ingestedAt) | Eventhouse OneLake integration + shortcut |
| Silver | `silver_readings` | Columns of D-01 + deduplication key (meterId, intervalStart) | Notebook `nb_silver` |
| Silver | `silver_events` | Columns of D-02 | Notebook `nb_silver` |
| Silver | `silver_feeder` | Columns of D-03 | Notebook `nb_silver` |
| Silver | `silver_customers` | D-04 sent items (latest snapshot, SCD1; only a snapshot with all parts present becomes the latest) | Notebook `nb_silver` |
| Silver | `silver_billing` | Postpaid billing and payments (`MERGE` on customerId + billing period). Built from the billing items of member information (I-04) (D-67) | Notebook `nb_silver` |
| Gold | `gold_daily_meter` | meterId, date, total kWh, missing rate, peak demand, ratio to baseline | Notebook `nb_gold` |
| Gold | `gold_energy_balance` | assetId, date, supplied kWh, total meter kWh, loss kWh, loss rate, threshold exceeded | Notebook `nb_gold` |
| Gold | `gold_prepaid_status` | customerId, meterId, balance, estimated days remaining, vulnerable flag, consent, latest notice | Notebook `nb_gold` |
| Gold | `gold_arrears` | customerId, receivables, days overdue, language, payment type, collection efficiency (paid amount ÷ billed amount; from `silver_billing`) | Notebook `nb_gold` |
| Gold | `gold_theft_features` | meterId, tamper count, consumption ratio, peerRatio (consumption ratio to other meters on the same transformer), area loss rate, score | Notebook `nb_gold` |

- Silver deduplication uses `MERGE INTO` (keys: meterId + intervalStart, eventId, assetId + intervalStart)
- Missing values are linearly interpolated from the surrounding values and marked `quality='ESTIMATED'`
- Exceeding a 10% loss rate (demo value, parameterized) is only recorded as "threshold exceeded" (L4). `gold_energy_balance` has columns for the area's baseline (average of the previous 28 days, excluding the current day), the degree of deterioration, and the deterioration judgment, and A-01 investigation proposals are created only when the degree of deterioration is at or above the setting (default 2 points; assumption) (2026-11-05, D-67; so that loss over 20% is the normal state). The loss formula stays as in specification 6.6 (with supply as the denominator, technical loss is 5.7–7.4%)

#### 7.4.5 Notebooks and pipelines

| Name | Trigger | Processing |
|---|---|---|
| `pl_daily` | Schedule daily at 01:30 (JST) / manual in accelerated mode | Run `nb_silver` → `nb_gold` → trigger agent execution (daily) with a Web activity |
| `nb_silver` | `pl_daily` | Bronze → Silver |
| `nb_gold` | `pl_daily` | Silver → Gold |
| `nb_reset` | Manual | Initialize the demo data |
| `nb_backfill` | Manual (initialization order: `nb_reset` → `nb_backfill` → all parts of I-04 → `pl_daily`) | Generate the past 30 days with the same generator as the mock side (same wheel version, same seed) and ingest the same JSON as contract C2 into Eventhouse `RawIngest` (routed by the update policies, and also appearing in Bronze `bronze_raw` via OneLake integration; revised 2026-11-05; the original plan was to write to Bronze and ingest from OneLake into Eventhouse). `requestId` is `backfill-<runId>`. The generated results are kept in OneLake Files per version and seed, and after initialization they are re-read rather than regenerated. The generator version, counts, and hashes are kept in a manifest (D-66) |

#### 7.4.6 Activator and alternatives for private networking

| Rule | Condition | Action |
|---|---|---|
| `rule_outage` | AQ-01 returns 1 or more rows | Agent execution `POST /runs` (agent=OUTAGE, target=transformerId) |
| `rule_tamper` | AQ-02 | `POST /runs` (agent=THEFT) |
| `rule_lowcredit` | AQ-03 | `POST /runs` (agent=PREPAID) |
| `rule_drop` | AQ-04 | `POST /runs` (agent=THEFT) |

- Trigger only when the state changes, and trigger AQ-03 once per time window as a batch. The target is 10 or fewer per minute (the cap on triggers from Activator is 50 per minute per user; D-66)
- The way Activator calls out (via Power Automate, via a Fabric pipeline, or a direct webhook) is decided during the build (chapter 15 D-Q04). The default proposal is "Activator → Fabric pipeline `pl_trigger_agent` (calls agent execution with a Web activity)"
- Eventstream connects to the private Event Hubs through the workspace managed private endpoint (`mpe-evhns-ama17`, sub-resource namespace) (created and approved on 2026-11-04; Event Hubs keeps public access disabled). With the South India capacity, Eventstream could not use this path and was rejected on the public path, so the Fabric capacity was moved to Central India and connection via the managed private endpoint was confirmed (2026-11-04, D-56). In a workspace with managed private endpoints, the Spark starter pool cannot be used, and starting a session takes 3–5 minutes
- Inbound to the workspace (portal, API) is public + Entra ID authentication, and inbound protection (workspace Private Link, IP firewall) is not used (a known demo deviation; production uses workspace Private Link or an IP firewall)
- The original alternative (restricting Event Hubs public access to "selected networks + trusted Microsoft services") is no longer needed

### 7.5 Agent execution (`func-ama17-agentrun-dev-ins-002`)

#### 7.5.1 Function list

| Function | Trigger | Processing |
|---|---|---|
| `runs_http` | HTTP `POST /runs` | Alert trigger. Receives the agent, target, and correlation ID, and starts the run |
| `runs_daily` | HTTP (from `pl_daily`) | Daily run of all agents (A-01, A-02, A-03, A-05) |
| `tools_*` | HTTP (from Agent Service) | Read tools (7.5.3) |

#### 7.5.2 Run processing flow
1. Assign a run ID and record it in `runs` (G-07)
2. Narrow down the targets in advance with rules (e.g. exclude customers with the vulnerable flag, without consent, or within the notice period from disconnection targets, G-04). On top of that, the execution platform enforces caps on the number of runs and proposals per agent and per data day, a cap on triggers per hour, and the degree of parallelism (default 4). Anything over the caps is not run, and the counts are kept in `runs` (D-66)
3. Create a conversation in Foundry Agent Service, and run the agent (a new-agent Prompt agent, specified by name and version) with the Responses API, passing the targets and instructions (cap of 10 tool calls, cap of 2,000 output tokens, G-06. How to set these in the new API is checked during implementation; caps that cannot be set are compensated for by the execution platform's timeouts, usage checks, and row limits on the tool side)
4. Validate the output JSON against the schema (G-02). If it does not conform, re-run only once; if it still does not conform, mark it `rejected_by_guardrail`
5. Confirm that the referenced evidence actually exists (G-03)
6. Judge harmful expressions and prompt attacks with Content Safety (G-05)
7. Post-check G-04 (whether proposals that include disconnection are aimed at protected customers)
8. Register passing proposals as `pending_review` in the ledger, queue, and WORM
9. Send OpenTelemetry spans to Application Insights (run ID, token counts, judgments)

#### 7.5.3 Read tools (tools given to the agents)

| Tool | Contents | Source |
|---|---|---|
| `get_energy_balance(assetId, from, to)` | Loss-rate trend | `gold_energy_balance` |
| `get_meter_series(meterId, from, to, granularity)` | 15-minute or daily values | `silver_readings` / `gold_daily_meter` |
| `get_meter_events(meterId, from, to, types)` | Event list | `silver_events` |
| `get_prepaid_status(customerId)` | Balance, protection flags, consent, notice history | `gold_prepaid_status` |
| `get_arrears(customerId)` | Receivables and payment type | `gold_arrears` |
| `get_theft_features(meterId)` | Theft features | `gold_theft_features` |
| `get_area_candidates(assetId, top)` | Candidates within an area (transformer) (top by peerRatio, etc. Only when triggered by a person in S7 can peerRatio alone make a candidate; D-67) | `gold_theft_features` |
| `get_outage_cluster(transformerId, since)` | Outage concentration status | Eventhouse (AQ-01) |
| `get_policy(topic)` | Common rules based on the global standard (notice periods, times and days when disconnection is not done, handling of protected customers) | Configuration file (Blob, versioned) |

- Tools are registered in Agent Service with OpenAPI definitions and can be called only with the key stored in the project connection
- Return values are at most 200 rows and 32 KB or less. Tools that target an area return only aggregates or the top 20 or fewer. 15-minute values are limited to 2 days (D-66). Items that can identify individuals are not included

#### 7.5.4 Agent definitions

| Agent | Instructions (summary) | Available tools | Output types |
|---|---|---|---|
| A-01 Energy balance reconciliation | For transformers and feeders whose loss rate exceeds the threshold, create hypotheses of the causes and investigation proposals | get_energy_balance, get_meter_series, get_theft_features | `LOSS_INVESTIGATION` |
| A-02 Theft patterns | Gather evidence of tampering and sudden consumption changes, and create enforcement candidates with confidence levels. Do not draw definitive conclusions | get_meter_events, get_meter_series, get_theft_features, get_energy_balance | `THEFT_CASE_CANDIDATE` |
| A-03 Prepaid operations | Check the balance and protection conditions, and propose notices, disconnection notices, disconnection, and reconnection. Disconnection only when 7 days (data time) have passed since the disconnection notice. Do not propose disconnection notices or disconnection for protected customers, customers without consent (including expired or withdrawn), customers within the notice period, or during times when disconnection is not done (customer's local time) (common rules of the global standard) | get_prepaid_status, get_meter_series, get_policy | `LOW_CREDIT_NOTICE`, `DISCONNECT_NOTICE`, `DISCONNECT`, `RECONNECT` |
| A-04 Outage and dispatch | Estimate the outage extent and number of affected customers, and propose dispatch priority | get_outage_cluster, get_meter_events | `OUTAGE_DISPATCH` |
| A-05 Collections | Depending on the receivables category, create reminder messages per language and installment plans within approved conditions | get_arrears, get_policy | `COLLECTION_MESSAGE` |

- Model: `gpt-54-mini` (temperature 0.2). Consider using the Batch API for daily runs (within what the response-time constraints allow)
- Comparison candidate: GPT-5.4 (deployment for evaluation. Compare quality, latency, and cost per proposal with the evaluation set in 7.5.5, and record the decision. Confirmed available in South India, 2026-11-02)
- Prompts are versioned, and the version number is recorded in each proposal

#### 7.5.5 Evaluation
- Use Foundry's evaluation features to measure groundedness, harmfulness, and schema conformance rate weekly (in the demo, once with the run results of S1–S6)
- False positives among theft candidates are recorded by matching them against the scenario's ground-truth labels
- The evaluation set (inputs and ground-truth labels for S1–S6) goes in `evals/datasets/`, the scoring scripts in `evals/scorers/`, and Foundry's evaluation results are written to `evals/results/` (not under Git). The model name, prompt version, and run date/time are kept in the results

### 7.6 Proposal API (`func-ama17-propapi-dev-ins-002`)

| Function | Method / path | Permission | Processing |
|---|---|---|---|
| `list_proposals` | `GET /proposals?status=published` | Function key (APIM) | Up to 50 `published` items from the ledger, oldest first. Returns the rest with a cursor |
| `ack_proposal` | `POST /proposals/{id}/ack` | Function key (APIM) | Validate the ETag with `If-Match`. Update according to the state transition table and append to WORM |
| `approve_proposal` | `POST /proposals/{id}/decision` | Function key (review screen only) + recording the operator (default proposal: the server side of the review screen fills in the operator from the Easy Auth sign-in information; values entered on the screen are not used; 5.4) | Called from the review screen. If approved, `approved` → `published`; if rejected, `rejected` |
| `expire_timer` | Timer (5 min) | — | Set expired items to `expired` and append to WORM |

### 7.7 Review screen (`app-ama17-review-dev-ins-002`)

| Screen | Contents |
|---|---|
| Approval inbox (`/inbox`) | Lists only `pending_review` proposals approved by the acting role. Filters (agent, autonomy level, status, deadline), counts, sorted by nearest deadline |
| Business pages | `/energy` energy reconciliation (A-01), `/theft` theft detection (A-02; S7 launched only by E), `/prepaid` prepaid accounts (A-03; hand-off for execution = approval by B), `/outage` outages and dispatch (A-04; approved by A, C views the dispatch hand-off status), `/collections` collections (A-05). Which roles can view and act follows the "D-86 permission table" in 04; roles that cannot view a page also get 403 on its details |
| Settings (`/settings`) | Shows, read-only, the reconciliation rules to D and the protection and wording rules (`rules.json`) to G, and records change proposals (item, proposed value, reason). Values are not changed from the screen; changes go through the repository and an approved deployment |
| Detail | Proposal content and reasons, evidence charts (time series from `evidence`), event list, guardrail judgments, Content Safety results, link to the trace (client-side trace of the execution platform) |
| Decision | Approve, reject, enter reason (only the role that matches the kind of proposal can approve; 5.4). L3/L4 can be approved in bulk. However, disconnection notices and disconnections (`DISCONNECT_NOTICE`, `DISCONNECT`) are approved one at a time even at L3, and L2 one at a time. The approval method is held as a setting and enforced on both the screen and the proposal API (`approve_proposal`) (attempting to approve a one-at-a-time proposal through a bulk request returns 403) |
| History | State transitions, decision maker, date/time |

Implementation: Python (FastAPI + server-side rendering). The screen is in English, and times are shown in both UTC and IST (specification F-706). Sign-in, roles, and recording the operator are as in 5.4. Hand-off only shows the status after approval (published → fetched → received → result); there is no new approval stage and no button that operates OT.

---

## 8. Processing Sequences

### 8.1 Receiving meter readings

```mermaid
sequenceDiagram
  participant J as Mock HES/MDMS (Central India)
  participant A as APIM
  participant E as Event Hubs
  participant S as Eventstream
  participant K as Eventhouse
  participant L as Lakehouse
  J->>A: POST /v1/readings (CIM XML, mTLS, Key, X-Request-Id)
  A->>A: Validate IP, certificate, rate, XSD
  A->>A: Shape CIM XML → JSON (policy expression)
  A->>E: Send (JSON, MI, dataType=readings)
  A-->>J: 202 Accepted
  E->>S: AMQP (evhcg-eventstream)
  S->>K: Append to RawIngest, 1 row per message
  K->>K: Route by dataType with update policies   (1 row per item in Readings)
  K-->>L: OneLake integration (bronze_raw shortcut)
```

### 8.2 Creating proposals from alerts

```mermaid
sequenceDiagram
  participant K as Eventhouse
  participant R as Activator
  participant F as Agent execution
  participant G as Foundry Agent Service
  participant T as Read tools
  participant C as Content Safety
  participant B as Storage (ledger, WORM)
  K->>R: Detect AQ-03 low balance
  R->>F: POST /runs (agent=PREPAID)
  F->>F: Pre-filter targets (G-04)
  F->>G: Create conversation, run with Responses API
  G->>T: get_prepaid_status / get_policy
  T-->>G: Results (no personally identifying items)
  G-->>F: Proposal JSON
  F->>F: Validate schema, evidence, protection conditions
  F->>C: Safety check
  F->>B: Register as pending_review (ledger, queue, WORM)
```

### 8.3 Approval and proposal retrieval

```mermaid
sequenceDiagram
  participant U as Operator
  participant W as Review screen
  participant P as Proposal API
  participant B as Storage
  participant A as APIM
  participant J as Mock HES/MDMS
  U->>W: Sign in (Entra ID, Conditional Access)
  W->>P: POST /proposals/{id}/decision (approve)
  P->>B: approved→published, append to WORM
  J->>A: GET /v1/proposals (every 5 minutes)
  A->>P: Forward (VNet)
  P-->>J: published proposals
  J->>A: POST /v1/proposals/{id}/ack (received)
  A->>P: Forward
  P->>B: received, append to WORM
```

---

## 9. Monitoring and Logging Design

| Target | Collected in | Main items | Alerts (demo) |
|---|---|---|---|
| APIM | Log Analytics | Response code, latency, request ID, source IP | 5 or more 5xx in 5 minutes, spike in 401/403 |
| Event Hubs | Log Analytics / metrics | Incoming count, throttling | Throttling occurred |
| Functions (2 apps) | Application Insights | Run ID, duration, exceptions, token counts, guardrail judgments | Exceptions, guardrail failure rate over 20% |
| Foundry | Application Insights (trace integration) | Model calls, tool calls (mainly the execution platform's client-side traces sent with Entra ID; Foundry's service-side traces are supplementary, and whether they arrive is being checked) | Response failures |
| Fabric | Monitoring hub | Run status of Eventstream, pipelines, notebooks | `pl_daily` failure (Fabric notification) |
| App Service | Application Insights | Screen operations, approvals and rejections | Spike in access denials |
| Storage | Log Analytics | Write and delete attempts | Delete attempts on the `audit` container |
| Defender for Cloud | Portal (demo) | Recommendations (foundational CSPM) | — |

- Correlation: put `X-Request-Id` (receiving), `runId` (agent execution), and `proposalId` in all logs
- Log Analytics daily caps: South India 0.5 GB, Central India 0.1 GB (demo values)
- Dashboard: Azure Workbook `wb-ama17-dev` (incoming count, latency, proposal count, count by status, guardrail judgments)

---

## 10. Security Design

| Item | Design |
|---|---|
| Azure Policy | Deny public network access (Storage, Key Vault, Event Hubs, Cognitive Services, App Service), allowed regions (South India / Central India), require diagnostic settings, require tags (`SecurityControl`, `CostControl`, and the other common tags in 2.2). APIM is excluded |
| Defender for Cloud | Only the free foundational CSPM (secure score, recommendations) is enabled. Paid workload protection is not enabled in the demo to keep costs down (in production, enable it and forward alerts to the utility's existing SOC) |
| Encryption | All Microsoft-managed keys (demo). Consider customer-managed keys in production |
| Secrets | Stored only in Key Vault (function keys, client certificates, role allow list). App settings use Key Vault references |
| Personal information | Only pseudonymized member information is sent to Azure. Names, addresses, and phone numbers stay only in the mock MDMS |
| Generative AI | Content Safety (default filters + prompt attack detection), read-only tools, fixed output schema |

---

## 11. Cost Design

### 11.1 Operating options
- No budget cap is set (removed on 2026-10-31; before that it changed from USD 1,000 → USD 1,200 → USD 2,667 per month, converted from yen at USD 1 = JPY 150). Costs are estimated and presented
- Estimated in USD with Japan East list prices (Retail Prices API as of 2026-10-30). Amounts are shown in USD only (the yen figures previously shown were converted at USD 1 = JPY 150; the market rate on 2026-11-20 was about USD 1 = JPY 159 and is not used). Details of taxes, support, and network transfer are not included
- On 2026-10-31 the regions were changed to India (on 2026-11-02 the receiving side was swapped to South India and the mock side to Central India), and the amounts below are assumptions / reference values based on Japan East prices. The purpose is to compare operating options and configuration options by large / medium / small amounts, and large price differences by region are not expected, so no re-estimate with Indian prices is done (decided by the user on 2026-11-02)
- The configuration has been decided as pattern D (overview deck slide 24), and what is compared here is how to operate it. To distinguish them from configuration patterns A–D (overview deck slides 21–25), they are called "operating options 1–3". Operating hours are "weekdays 9:00–20:00 (231 hours per month)"

| Operating option | Contents | Monthly (approx.) | Decision |
|---|---|---|---|
| 1 Always on | Everything 24 hours | About $2,278 | Not adopted. About $839 more than operating option 2 |
| **2 Time control for Fabric only (adopted)** | Pause Fabric F8 outside operating hours. APIM Standard v2 always on | **About $1,439** | Adopted |
| 3 Time control for APIM and Fabric (reference) | Pause Fabric F8, and create APIM Standard v2 with IaC at the start of operating hours and delete it at the end | About $961 | Reference. Not adopted for the demo |

APIM is the demo's only public entry point and is always on. Standard v2 cannot be paused, so operating option 3, which creates it only during operating hours, would save about $478 per month, but it is presented only as one cost-optimization option. Reasons for not adopting it (operational risk is weighed more heavily than the savings; reviewed 2026-11-02):
- Each daily creation requires re-configuring the mutual TLS CA certificate, outbound VNet integration, APIs / policies / products, and the mock side's IP allow list. Creating v2 itself takes a few minutes, but platform changes such as adding CA certificates or configuring the VNet can take 15 minutes or more (Microsoft Learn "Azure API Management v2 tiers", "Create an API Management instance"). The preparation time on demo day becomes unpredictable, and daily rebuilding increases the places that can break
- After deletion, APIM remains in a soft-deleted state for 48 hours, and re-creating it with the same name requires a purge. Purge requires subscription-level permissions (Microsoft Learn "API Management soft-delete"), which brings an operation affecting the whole subscription into daily operations. The builder is the subscription owner and has the permission (confirmed 2026-11-02), but this operation is not brought into demo operations
- This is a separate issue from the reason configuration pattern C (fully private) was not adopted (the most expensive at about USD 0.79 million per year including circuit costs such as ExpressRoute; overview deck slide 25)

### 11.2 Breakdown of operating option 2

| Item | Monthly (USD) |
|---|---|
| API Management Standard v2 (730 hours) | $700 |
| Fabric F8 (231 hours) | $388 |
| AI Search Basic (Agent Service standard setup) | $97 |
| About 12 private endpoints (approx.) | $88 |
| Log Analytics (East 0.5 GB/day + West 0.1 GB/day) | $43 |
| NAT Gateway + static IP (West, approx.) | $36 |
| Azure OpenAI GPT-5.4 mini (Data Zone Standard; estimate uses Global unit prices) | $27 |
| Event Hubs Standard 1 TU | $22 |
| App Service B1 (Linux) | $14 |
| Other (Functions, Container Apps, Storage, Key Vault, Cosmos DB, Container Registry, Content Safety) | $24 |
| **Total** | **$1,439** |

Estimate assumptions
- Unit prices: APIM Standard v2 $0.9589/hour, Fabric $0.21/CU-hour (F8 = 8 CU), AI Search Basic $0.133/hour, Event Hubs Standard $0.03/TU-hour, Log Analytics $3.34/GB (5 GB/month free), GPT-5.4 mini (Global) input $0.75 and output $4.50 per 1 million tokens, App Service B1 Linux $0.019/hour
- Private endpoints ($0.01/hour) and NAT Gateway ($0.045/hour) were estimated with general unit prices because the Japan East / Japan West prices could not be obtained
- Model usage: 25 agent runs per day × 12,000 input and 2,000 output tokens, doubled for demos and testing
- Other items are estimates for small-scale usage

### 11.3 Operations to keep costs down
| Target | Method |
|---|---|
| APIM | Always on (Standard v2 cannot be paused). No daily creation and deletion (see operating option 3 in 11.1) |
| Fabric F8 | Resume at 9:00 and pause at 20:00 on weekdays. On resume, ingest the unprocessed data within Event Hubs' 1-day retention |
| Mock-side jobs | Disable outside operating hours, to prevent data from piling up beyond Event Hubs' retention period (1 day) while Fabric is paused and being lost over the weekend |
| Functions, Container Apps | Consumption billing, 0 always-ready instances, 0 minimum replicas |
| Logs | Daily cap, 30-day retention |

---

## 12. Deployment and Operations Design

### 12.1 Implementation and deployment method
- Implementation is done with **VS Code + GitHub Copilot**. Azure resources are in Bicep (`infra/`), apps in Python 3.13 (`src/`: agent execution `src/agentrun/`, proposal API `src/propapi/`, review screen `src/review/`, mock side `src/mock/`), Fabric item definitions in `src/fabric/`, sample data generation in `src/data/`, the evaluation harness in `evals/`, and tests in `tests/` (`unit/`, `integration/`)
- Python is unified to 3.13, because Fabric's Spark Runtime 2.0 (GA, default) is fixed at 3.13, and Functions Flex Consumption, App Service (Linux), and the Foundry SDK also support 3.13. The Functions SDK uses `azure-functions` 2.x (requires 3.13 or later). Because `EventHubConnector` has been removed in Runtime 2.0, ingestion is limited to Eventstream (confirmed 2026-10-31)
- Deployment is run from VS Code with the Azure CLI (`az deployment group create`). Fabric workspaces and items are created with the Fabric REST API or Git integration
- Start and stop (11.3) are put together in scripts (`infra/scripts/start.ps1`, `infra/scripts/stop.ps1`) and run manually or on an Azure Automation schedule

| Stage | Contents |
|---|---|
| 0 | Create the 2 resource groups (Azure CLI, with required tags) |
| 1 | Network, DNS, Log Analytics, Key Vault |
| 2 | Storage, Event Hubs, Foundry, Content Safety, Functions, App Service (all with PE) |
| 3 | APIM (VNet integration, APIs, policies, XML schemas, products, certificates) |
| 4 | Fabric capacity, workspace, Eventstream, Eventhouse, Lakehouse, Notebooks, Activator |
| 5 | Central India mock side (register the NAT static IP in the APIM allow list) |
| 6 | Bulk generation of sample data (past 30 days; `nb_backfill`; D-66) and scenario initialization |

### 12.2 Operating procedures (demo)

| Procedure | Contents |
|---|---|
| Start | Resume the Fabric capacity → enable the mock-side jobs → confirm receipt (Workbook) |
| Stop | Disable the mock-side jobs → pause the Fabric capacity (APIM is always on, so it is not stopped) |
| Data initialization | Initialize `nb_reset` and the mock-side Tables → `nb_backfill` (past 30 days; re-read the generated results kept in OneLake) → send all parts of member information (I-04) → `pl_daily` |
| Immediate execution of daily processing (demo) | Trigger `pl_daily` (daily processing and A-01) on the spot (an operations script or an administrator operation on the review screen; specification F-408) |
| Investigation of high-loss areas (S7) | Trigger `POST /runs` (`agent=THEFT`, `trigger=manual`, `target=assetId`) with an operations script or an administrator operation on the review screen. The path is the same as immediate execution (follows the result of D-Q04; D-67) |
| Switch scenario | Replace the YAML via the mock HES/MDMS screen or in Blob `seed/` |
| Certificate renewal | Reissue 30 days before expiry and update the mock-side Key Vault |
| Delete | Delete per resource group. Also delete the Fabric workspace and capacity |

---

## 13. Test Design

| Category | Contents |
|---|---|
| Unit | Mock data generation (same values with a fixed seed), XSD validation of the CIM XML assembled by the mock side, schema validation, state transitions, guardrail judgments |
| Integration | CIM XML → JSON shaping in APIM (comparing representative XML with expected JSON; 400 on XSD violations), arrival APIM → Event Hubs → Eventstream → Eventhouse/Lakehouse, proposal API retrieval and acknowledgment |
| Private network check | Each PaaS cannot be reached from the public side, and there is no communication from Azure to the Central India mock side (AC-02, AC-03) |
| Scenarios | Specification chapter 8 S1–S6 |
| Load (optional) | With 2,000 mock meters (the default configuration) in accelerated mode, whether receipt to query fits within 5 minutes |
| Recovery | No data is missed when Fabric is paused → resumed (AC-06) |

---

## 14. Extension Policy for Production (Reference)

| Item | Demo | Production (30 million meters) |
|---|---|---|
| Region | India (South India = receiving side, Central India = mock side) | India (South India, etc.). Follow data location requirements |
| Receiving | APIM Standard v2, Event Hubs Standard 1 TU | APIM Premium (multiple units, zone redundant), Event Hubs Premium / Dedicated |
| Analytics | Fabric F8 | F64 or higher (discount with reservations) |
| Protection | No WAF or DDoS | WAF (Application Gateway / Front Door), DDoS IP Protection |
| Monitoring | Checked in the portal (Defender is foundational CSPM only) | Forward Defender alerts to the utility's existing SOC |
| Audit trail | WORM 7 days, no lock | Statutory period, locked |

---

## 15. Confirmation Results and Remaining Open Items

### 15.1 Confirmed (2026-10-30)

| Item | Result |
|---|---|
| Implementation method | Implement with VS Code + GitHub Copilot |
| Naming conventions | Follow the Cloud Adoption Framework naming conventions and abbreviations (chapter 2) |
| Resource groups | Use `AMA-17-Dev-rg` (receiving side) and `AMA-17-Dev-Moc-rg` (mock side), all built new (on 2026-10-31 the mock side was changed from `AMA-17-Dev-Moc-17`; on 2026-11-02 changed to creating the resource groups themselves with the Azure CLI) |
| Fabric capacity | Newly provision F8 (changed from F2 on 2026-10-31, because F2 lacks processing capacity) |
| Model | GPT-5.4 mini and GPT-5.4 can use Global Standard, Data Zone Standard, and regional provisioned throughput in South India. Central India has no GPT-5 models (confirmed with the Azure CLI on 2026-11-02). The demo uses Data Zone Standard |
| Region | Receiving side is South India (Chennai), mock side is Central India (Pune) (changed from Japan East / Japan West to India on 2026-10-31. On 2026-11-02, confirmed that GPT-5.4 models, Foundry Agent Service, and Content Safety cannot be used in Central India, and swapped the receiving and mock sides) |
| Time | Screen display, the run time of `pl_daily`, and the start/stop hours are in Japan time (confirmed 2026-10-31). Specify the time zone explicitly in schedulers (watch out for those whose default is UTC, e.g. the Container Apps Job cron) |
| Agents | Prepare and demo all 5 |
| Entra ID | No administrative permissions. Conditional Access is assumed to be applied (chapter 5). On 2026-11-04, confirmed that app registrations can be created in the new tenant (resolution of D-Q05; a test app registration was created and deleted). The review screen uses Easy Auth + IP restrictions, and app-to-app calls keep using function keys (user's decision) |
| Tenant home region | Central US (Central US (Iowa); confirmed in Fabric About on 2026-11-04). Because Fabric metadata is placed outside the country, this is a known deviation. It can be moved to India by remapping through support (7.4.1). Not moved for the demo (user's decision) |
| Budget | No cap (removed on 2026-10-31. About USD 1,440 per month with the adopted operating option 2 in chapter 11; reference value based on Japan East prices) |
| Sample data | 2,000 meters (4 feeders × 10 transformers × 50 meters; assumption) and the past 30 days (changed from 3 meters / 90 days on 2026-11-05; D-66). MTR-0001 to 0003 are the main subjects of the scenarios. Country-specific regulations are not handled; the common rules of the global standard are used |

### 15.2 Remaining open items

| No | Item to confirm | Default proposal |
|---|---|---|
| D-Q01 | (Resolved 2026-11-04) Whether mutual TLS (client certificates) can be used as required in APIM Standard v2. Client certificates can be received, but cannot be validated against a custom CA (5.5) | Validate by client certificate thumbprint. In production, choose an APIM tier that can validate against the customer's CA |
| D-Q02 | (Resolved 2026-11-04) Whether Fabric workspace-level inbound protection and managed private endpoints can be used. Managed private endpoints could be used (created and approved to Event Hubs). Inbound protection requires a tenant setting and is not used in the demo (7.4.6) | Inbound is public + Entra ID, outbound is via managed private endpoints |
| D-Q03 | (Resolved 2026-11-04) Subnet requirements of the Foundry Agent Service standard setup (BYO VNet). South India supports Agent Service and Private VNet (confirmed in Microsoft Learn on 2026-11-02; Central India is not supported). The Foundry resource and the VNet must be in the same region | Check the subnet requirements during the build. If it cannot be built, switch to an implementation that calls Azure OpenAI directly from Functions (AI Search and Cosmos DB become unnecessary, saving about USD 100 per month) |
| D-Q04 | How Activator calls agent execution | Web activity via a Fabric pipeline |
| D-Q05 | (Resolved) Whether an app registration for App Service authentication can be created. On 2026-11-04, confirmed that it can be created in the new tenant (15.1) | Review screen uses Easy Auth + IP restrictions (5.4) |
| D-Q06 | (Withdrawn) Time taken to create and delete APIM. Not needed because APIM is always on | — |
| D-Q07 | (Resolved) Availability of services and features was confirmed on 2026-11-02 (everything is available on the receiving side in South India. Because GPT-5 models, Agent Service, and Content Safety cannot be used in Central India, the receiving and mock sides were swapped. Fabric's private connectivity features are D-Q02) | For anything not available, the user decides on an alternative service or a configuration change, on the assumption that data stays within India |
| D-Q08 | (Resolved 2026-11-04. `GroupBy` could not be used, so it was written differently. Within 2 seconds for 1 MB of XML. Because `validate-content` also returns 400 for size overruns, 413 is returned by a separate fragment) Whether CIM XML can be shaped with APIM policy expressions (whether `GroupBy`, `DateTime.Parse`, etc. can be used, processing time for 1 MB of XML, the combination of XSD namespaces and `validate-content`) | If some processing cannot be used, simplify the expressions on the assumption that the mock side outputs XML in an order that is easy to group per interval. If it is still difficult, revisit the option of placing a Python Function for conversion between APIM and Event Hubs (compared and not adopted on 2026-11-02) |
