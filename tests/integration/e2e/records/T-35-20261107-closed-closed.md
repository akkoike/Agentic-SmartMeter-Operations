# T-35 E2E run 20261107-closed closed

Synthetic data only. Written by tests/integration/e2e/Invoke-E2E.ps1; addresses, GUIDs, mail addresses and trace IDs removed.

## Closed network (AC-02, AC-03): OK

- since: 2026-10-31T12:28:09Z

| Result | Check | Detail |
|---|---|---|
| OK | C-foundry | Foundry public network access Disabled, IP rules 0 (D-54) |
| OK | C-appi | Application Insights local auth disabled = True (D-39) |
| OK | C-evh-public | Event Hubs public network access Disabled |
| OK | C-evh-localauth | Event Hubs local auth enabled (D-55 option A; disableLocalAuth = False) |
| OK | C-evh-hub-rules | rules of evh-ingest: sas-fabric-listen=Listen (expected sas-fabric-listen=Listen only) |
| OK | C-evh-ns-rules | namespace rules: RootManageSharedAccessKey (only RootManageSharedAccessKey or none) |
| OK | C-fabric-capacity | capacity fcama17devinc001 in centralindia (expected centralindia) |
| OK | C-fabric-legacy-capacity | legacy capacity fcama17devins001 absent (capacities: fcama17devinc001) |
| OK | C-fabric-workspace | workspace ws-ama17-dev-inc is the one in fabric.json |
| OK | C-fabric-legacy-workspace | legacy workspace ws-ama17-dev absent |
| OK | C-evh-fabric-pe | Fabric managed private endpoint connections on Event Hubs: 1, of ws-ama17-dev-inc and Approved: 1 (all connections: 2) |
| OK | C-foundation | 3a-deploy.ps1 -Verify |
| OK | D-mock-ingress | mock side apps with ingress: 1 (the screen), allow-listed sources: 1, apps open to everyone: 0 |
| OK | D-mock-allowlist | the mock screen does not allow the API Management addresses |
| OK | D-mock-http-log | mock screen HTTP log since 2026-10-31T12:28:09Z: 34 requests from 1 source(s), outside the allow list: 0 |
| OK | D-rx-dependencies | dependencies from the receiving apps to the mock side since 2026-10-31T12:28:09Z: 0 |
| OK | D-apim-backends | APIM backends (2) do not point to the mock side |
| OK | D-peering | VNet peerings between or out of the two sides: 0 |
| OK | D-roles | receiving-side identities with roles in the mock group: 0 |


