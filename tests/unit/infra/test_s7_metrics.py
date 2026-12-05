"""Unit tests of the S7 evaluation used by 3h-s7.ps1 -Verify (T-68): precision, recall, conversion rate and the loss
rate reduction estimate, against the generator's ground truth (default configuration, as deployed: version 0.2.0)."""

import importlib.util
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("s7_metrics", REPO / "infra" / "scripts" / "postdeploy" / "s7_metrics.py")
s7 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(s7)

TAMPERED = ["MTR-0154", "MTR-0155", "MTR-0160", "MTR-0168", "MTR-0170", "MTR-0181", "MTR-0185", "MTR-0191", "MTR-0192",
            "MTR-0193", "MTR-0198", "MTR-0199"]


def sample(candidates, executed, failed, bulk=False):
    proposals = {f"P-{m}": m for m in candidates}
    decisions = {f"P-{m}": [{"decision": "approve", "approvalMode": "single", "success": True}] for m in executed + failed}
    if bulk:
        decisions[f"P-{candidates[0]}"].insert(0, {"decision": "approve", "approvalMode": "bulk", "success": False})
    acks = {f"P-{m}": "executed" for m in executed} | {f"P-{m}": "failed" for m in failed}
    return {"assetId": "TR-04", "candidates": candidates, "proposals": proposals, "decisions": decisions, "acks": acks,
            "gold": {"date": "2026-11-06", "areaSuppliedKWh": 600.0, "areaLossKWh": 204.0,
                     "networkSuppliedKWh": 20000.0, "networkLossKWh": 4400.0}}


def test_tr04_ground_truth_matches_the_t24_and_t32_records():
    result = s7.evaluate(sample(TAMPERED + ["MTR-0151"], TAMPERED[:2], ["MTR-0151"]))
    assert result["labelledInArea"] == 12 and result["legitLowInArea"] == ["MTR-0151"]
    assert result["labelledInCandidates"] == TAMPERED and result["missedLabelled"] == []
    assert result["falsePositivesLegitLow"] == ["MTR-0151"] and result["precision"] == round(12 / 13, 4) and result["recall"] == 1.0
    assert result["conversionRate"] == round(2 / 3, 4) and result["mockAgreesWithLabels"]


def test_estimate_is_labelled_and_grows_with_the_confirmed_meters():
    few = s7.evaluate(sample(TAMPERED, TAMPERED[:3], []))["estimate"]
    all_ = s7.evaluate(sample(TAMPERED, TAMPERED, []))["estimate"]
    assert "ESTIMATE" in few["note"] and few["areaLossRate"] == 34.0 and few["networkLossRate"] == 22.0
    assert 0 < few["areaDropPointsIfConfirmedFixed"] < all_["areaDropPointsIfConfirmedFixed"] == all_["areaDropPointsIfAllLabelledFixed"]
    assert all_["networkDropPointsIfConfirmedFixed"] < all_["areaDropPointsIfConfirmedFixed"]


def test_bulk_attempts_are_reported_only_when_accepted():
    result = s7.evaluate(sample(TAMPERED[:2], TAMPERED[:2], [], bulk=True))
    assert result["bulkApprovalsAccepted"] == [] and result["published"] == 2
