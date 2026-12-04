"""T-30 smoke test of the registered agents A-01..A-03 from the operator PC (inside the D-54 window).

Real: Gold and Silver through the Lakehouse SQL analytics endpoint and the Eventhouse (Azure CLI credential), the
Foundry agents (their OpenAPI tool calls the runner's tools endpoint through the agent subnet), the runner's
pre-filtering, output parsing and guardrails. In memory: the run table and the proposal ledger (Storage is private).
Stubbed: Content Safety (private; checked by the in-VNet POST /runs of T-30). Nothing is published to the mock.

A-02 runs a normal manual launch on one meter. A-01 and A-03 have no candidate in the normal state (S2 and S3 are
set up by T-31), so one candidate is built from the real Gold row and run once with Runner._run.

  python agents_t30.py [--agents A-01 A-02 A-03] [--env dev]
"""

import argparse
import json
import sys
from datetime import datetime, time, timedelta, timezone
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO / "src" / "agentrun"))

from ama17_agentrun.azure_clients import FoundryAgents  # noqa: E402
from ama17_agentrun.config import load_settings  # noqa: E402
from ama17_agentrun.contracts import RunRequest  # noqa: E402
from ama17_agentrun.lakehouse import SqlLakehouse  # noqa: E402
from ama17_agentrun.memory import MemoryProposalStore, MemoryRunStore  # noqa: E402
from ama17_agentrun.ports import ShieldResult  # noqa: E402
from ama17_agentrun.prefilter import Candidate, prepaid_state, theft_signs  # noqa: E402
from ama17_agentrun.rules import load_policy, prepaid_decision  # noqa: E402
from ama17_agentrun.runner import Runner  # noqa: E402


class StubSafety:
    def shield(self, documents):
        return ShieldResult(False, "")

    def analyze(self, text):
        return {"Hate": 0, "SelfHarm": 0, "Sexual": 0, "Violence": 0}


def show(label: str, summary: dict, store: MemoryProposalStore) -> bool:
    print(f"== {label}: status={summary['status']} attempts={summary['attempts']} toolCalls={summary['toolCalls']} "
          f"tokens={summary['inputTokens']}/{summary['outputTokens']} registered={summary['registered']} "
          f"rejected={summary['rejectedByGuardrail']} {summary.get('error', '')} {summary.get('guardrail', '')}")
    for pid in summary["proposalIds"]:
        p = store.ledger[pid]
        fails = [f"{c['id']}: {c['detail']}" for c in p["guardrailsApplied"] if c["result"] == "fail"]
        print(f"   {pid} {p['proposalType']} {p['target']} confidence={p['confidence']} status={p['status']} "
              f"agentVersion={p['model']['agentVersion']} evidence={len(p['evidence'])} messages={len(p['messages'])}")
        print(f"   summary: {p['summary'].get('en', '')[:200]}")
        for f in fails:
            print(f"   FAIL {f[:300]}")
    return summary["status"] == "done"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--agents", nargs="+", default=["A-01", "A-02", "A-03"])
    parser.add_argument("--env", default="dev")
    args = parser.parse_args()
    outputs = json.loads((REPO / ".azure" / args.env / "outputs.json").read_text(encoding="utf-8-sig"))
    fabric = json.loads((REPO / ".azure" / args.env / "fabric.json").read_text(encoding="utf-8-sig"))

    from azure.identity import AzureCliCredential

    credential = AzureCliCredential()
    data = SqlLakehouse(fabric["lakehouseSqlEndpoint"], fabric["lakehouseDatabase"], credential,
                        fabric["eventhouseUri"], fabric["eventhouseDatabase"])
    settings, policy = load_settings(), load_policy()
    store, runs = MemoryProposalStore(), MemoryRunStore()
    agents = FoundryAgents(outputs["rxFoundryProjectEndpoint"], credential)
    runner = Runner(settings, policy, data, agents, StubSafety(), runs, store)
    latest = data.latest_date()
    data_time = datetime.combine(latest + timedelta(days=1), time(1, 0), timezone.utc)
    catalog = data.catalog()
    print(f"latest Gold day {latest}, dataTime {data_time.isoformat()}")
    ok = True

    if "A-02" in args.agents:
        rows = [r for r in data.theft_features(latest) if r.get("transformerId") == "TR-04"
                and len(theft_signs(r, settings, True)) >= 2]
        meter = max(rows, key=lambda r: r.get("score") or 0)["meterId"]
        request = RunRequest(agent="A-02", trigger="manual", target={"meterId": meter},
                             correlationId=f"t30-smoke-a02-{meter}", dataTime=data_time)
        result = runner.launch(request)
        print(f"A-02 launch {result.launch_id} {result.status} {result.counts}")
        for s in result.runs:
            ok &= show(f"A-02 {meter}", s, store)

    if "A-01" in args.agents:
        row = max(data.energy_balance(latest), key=lambda r: r.get("lossRate") or 0)
        context = {k: row.get(k) for k in ("assetId", "assetType", "suppliedKWh", "meteredKWh", "lossKWh", "lossRate",
                                           "baselineLossRate", "deteriorationPoints", "thresholdExceeded")}
        candidate = Candidate(target={"assetId": row["assetId"]}, priority=1.0,
                              context=context | {"date": latest.isoformat()}, allowed_types=frozenset({"LOSS_INVESTIGATION"}))
        request = RunRequest(agent="A-01", trigger="manual", target={"assetId": row["assetId"]},
                             correlationId=f"t30-smoke-a01-{row['assetId']}", dataTime=data_time)
        ok &= show(f"A-01 {row['assetId']} (forced)", runner._run(request, candidate, "L-T30-SMOKE", catalog), store)

    if "A-03" in args.agents:
        row = min((r for r in data.prepaid_status() if r.get("daysLeft") is not None), key=lambda r: r["daysLeft"])
        state = prepaid_state(row, store)
        decision = prepaid_decision(state, data_time, policy)
        allowed = frozenset(decision.allowed) or frozenset(settings.agent("A-03").proposal_types)
        context = {"customerId": row["customerId"], "meterId": row["meterId"], "balance": row.get("balance"),
                   "daysLeft": row.get("daysLeft"), "vulnerableFlag": state.vulnerable, "timeZone": state.time_zone,
                   "preferredLanguage": row.get("preferredLanguage"), "disconnected": state.disconnected, "noticeAt": None,
                   "allowedProposalTypes": sorted(allowed), "excludedByRules": decision.excluded, "policy": policy.summary()}
        candidate = Candidate(target={"customerId": row["customerId"], "meterId": row["meterId"]}, priority=1.0,
                              context=context, allowed_types=allowed, excluded=decision.excluded, state=state)
        request = RunRequest(agent="A-03", trigger="manual", target={"customerId": row["customerId"]},
                             correlationId=f"t30-smoke-a03-{row['customerId']}", dataTime=data_time)
        print(f"A-03 rules allowed={sorted(decision.allowed)} excluded={decision.excluded}")
        ok &= show(f"A-03 {row['customerId']} (forced)", runner._run(request, candidate, "L-T30-SMOKE", catalog), store)

    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
