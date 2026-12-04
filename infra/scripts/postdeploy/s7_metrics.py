"""S7 evaluation (T-68; 03 D-65, R-06, R-23, R-24; 02 FR-10 and the "enforcement conversion rate" metric). Used by 3h-s7.ps1 -Verify.

Reads one JSON object on stdin, collected read-only from Application Insights and the Lakehouse SQL analytics endpoint:
  {"assetId": "TR-04",
   "candidates": ["MTR-0154", ...],                      meters the runner ran A-02 for (run spans of the launch)
   "proposals": {"PRP-...": "MTR-0154", ...},           registered proposals (pending_review) and their meter
   "decisions": {"PRP-...": [{"decision": "approve", "approvalMode": "single", "success": true}, ...]},
   "acks": {"PRP-...": "executed" | "failed"},          the mock side's result (T-16: from the generator's labels)
   "gold": {"date": "2026-11-06", "areaSuppliedKWh": .., "areaLossKWh": .., "networkSuppliedKWh": .., "networkLossKWh": ..}}

Prints one JSON object: precision and recall against the generator's ground truth (tampered meters; the legitimately
low households are negatives), the conversion rate (executed among the candidates the mock answered), and the loss
rate reduction if the confirmed meters were fixed. The reduction is an ESTIMATE on synthetic data (03 R-24): the hidden
energy of a confirmed meter is its configured daily consumption times the share it does not record (generator
settings), divided by the Gold supply of the same day. Nothing here is sent anywhere."""

import json
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO / "src" / "data"))

from ama17_data.config import GeneratorConfig  # noqa: E402
from ama17_data.topology import build_topology  # noqa: E402


def evaluate(data: dict, config: GeneratorConfig | None = None) -> dict:
    topology = build_topology(config or GeneratorConfig())
    asset = data["assetId"]
    meters = {m.meter_id: m for m in topology.meters if m.transformer_id == asset}
    labelled = {m for m, x in meters.items() if x.tampered}
    candidates = [m for m in data.get("candidates", []) if m]
    chosen = set(candidates)
    true_pos = chosen & labelled
    proposals = data.get("proposals", {})
    acks = data.get("acks", {})
    decisions = data.get("decisions", {})
    executed = sorted(proposals[p] for p, s in acks.items() if s == "executed" and p in proposals)
    failed = sorted(proposals[p] for p, s in acks.items() if s == "failed" and p in proposals)
    published = sorted(p for p, ds in decisions.items() if any(d.get("decision") == "approve" and d.get("success") for d in ds))
    bulk_accepted = sorted(p for p, ds in decisions.items()
                           if any(d.get("decision") == "approve" and d.get("approvalMode") == "bulk" and d.get("success") for d in ds))
    hidden = {m: x.daily_kwh * (1 - x.metered_fraction) for m, x in meters.items() if x.tampered}
    gold = data.get("gold") or {}

    def drop(kwh: float, supplied) -> float | None:
        return round(100 * kwh / supplied, 2) if supplied else None

    confirmed_kwh = sum(hidden.get(m, 0.0) for m in executed)
    all_kwh = sum(hidden.values())
    return {
        "assetId": asset, "metersInArea": len(meters), "labelledInArea": len(labelled),
        "legitLowInArea": sorted(m for m, x in meters.items() if x.legit_low),
        "candidates": len(chosen), "labelledInCandidates": sorted(true_pos),
        "falsePositives": sorted(chosen - labelled),
        "falsePositivesLegitLow": sorted(m for m in chosen - labelled if m in meters and meters[m].legit_low),
        "missedLabelled": sorted(labelled - chosen),
        "precision": round(len(true_pos) / len(chosen), 4) if chosen else None,
        "recall": round(len(true_pos) / len(labelled), 4) if labelled else None,
        "registered": len(proposals), "published": len(published), "bulkApprovalsAccepted": bulk_accepted,
        "answered": len(executed) + len(failed), "executed": executed, "failed": failed,
        "conversionRate": round(len(executed) / (len(executed) + len(failed)), 4) if executed or failed else None,
        "mockAgreesWithLabels": all(m in labelled for m in executed) and all(m not in labelled for m in failed),
        "estimate": {
            "note": "ESTIMATE on synthetic data (03 R-24): configured daily kWh x unrecorded share of the confirmed meters "
                    "/ Gold supplied kWh of the day; not a result",
            "goldDate": gold.get("date"), "hiddenKWhPerDayConfirmed": round(confirmed_kwh, 2),
            "areaLossRate": round(100 * gold["areaLossKWh"] / gold["areaSuppliedKWh"], 2) if gold.get("areaSuppliedKWh") else None,
            "areaDropPointsIfConfirmedFixed": drop(confirmed_kwh, gold.get("areaSuppliedKWh")),
            "areaDropPointsIfAllLabelledFixed": drop(all_kwh, gold.get("areaSuppliedKWh")),
            "networkLossRate": round(100 * gold["networkLossKWh"] / gold["networkSuppliedKWh"], 2) if gold.get("networkSuppliedKWh") else None,
            "networkDropPointsIfConfirmedFixed": drop(confirmed_kwh, gold.get("networkSuppliedKWh")),
        },
    }


if __name__ == "__main__":
    print(json.dumps(evaluate(json.loads(sys.stdin.read() or "{}")), ensure_ascii=False, indent=1))
