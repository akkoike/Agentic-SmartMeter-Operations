## How to check lineage, ingestion runs and security recommendations (FR-19)

Fabric lineage and the Monitoring hub are not Azure resources, so this workbook cannot read them. Check them in the Fabric portal (spec F-407, F-804; Purview is not used). Check the security recommendations in the two tables below (Azure Resource Graph) and in the portal (spec F-805).

### 1. Data lineage (OneLake catalog and lineage view)

1. Sign in to the [Fabric portal](https://app.fabric.microsoft.com) and open the workspace `ws-ama17-dev-inc`. You need a workspace role (Admin, Member, Contributor or Viewer). Viewers do not see the data source cards.
2. Switch the workspace view to **Lineage view**. Opening lineage from an item's menu (OneLake catalog item) shows the same graph.
3. Check that the path from the source of the readings to Gold is connected in this order (acceptance criterion of 02 FR-19).

| Order | Item (type) | Content |
|---|---|---|
| 1 | Azure Event Hubs `evhns-ama17-dev-ins-001` (data source) | I-01 to I-04 accepted by APIM |
| 2 | Eventstream `es_ingest` | Source `src-evh-ingest` → destination `dst-kqldb-rawingest` |
| 3 | KQL database `kqldb_ama17` (Eventhouse) | Landing tables `RawIngest` and `CustomerSnapshots` (Delta through OneLake availability) |
| 4 | Lakehouse `lh_ama17` | Shortcuts `bronze_raw` and `bronze_customers` (Bronze) |
| 5 | Notebooks `nb_silver` → `nb_gold` (run in order by the pipeline `pl_daily`) | `silver_*` → `gold_*` such as `gold_energy_balance` |

4. The past 30 days (`nb_backfill`) did not pass the API entry point, so their request IDs start with `bf-` and the manifest tells them apart (03 GAP-28).
5. Relations that the lineage view does not show (the source tables of shortcuts, the tables a notebook reads and writes) are checked in the Lakehouse table list (shortcut icon) and the notebook's default lakehouse; record the missing relations in the E2E record (T-39).

### 2. Ingestion and processing runs (Monitoring hub)

1. In the Fabric portal, open **Monitoring hub** from the left menu and filter by the workspace `ws-ama17-dev-inc`.
2. Check that these runs **succeeded** with the expected start time and duration: the pipeline `pl_daily` (`silver` → `gold` → `run_agents`) and the notebooks `nb_silver`, `nb_gold` and `nb_run_agent` (started from `pl_trigger_agent`).
3. Open the eventstream `es_ingest` and check that the source and destination are **running** and the number of incoming events grows. If it has stopped, first check whether the Fabric capacity `fcama17devinc001` is paused.

### 3. Security recommendations (Defender for Cloud foundational CSPM)

1. The tables below show the number of recommendations of the two resource groups (by state and severity) and the list of unhealthy ones. "Open" in the list goes to the recommendation in the portal.
2. In the portal, open **Microsoft Defender for Cloud → Recommendations** and filter by the resource groups `AMA-17-Dev-rg` and `AMA-17-Dev-Moc-rg`. The secure score is in **Defender for Cloud → Overview**.
3. Recommendations caused by the deviations accepted for the demo (APIM, the review screen and the mock side with public entry points; see `.github/copilot-instructions.md` and the exemptions of 06 T-34) must have an explainable reason. Decide and record whether to act on any other High.
4. Paid workload protection is not enabled in the demo (design doc chapter 10). In production, enable it and send the alerts to the utility's existing SOC.

If the tables are empty, check that the viewer may read security assessments in Azure Resource Graph (Reader on the subscription or resource group, or Security Reader).