"""Local preview of the theft page with the high-loss areas and the S7 launch (T-68, T-87; visual check) with sample run
records, sample S7 candidates and a simulated Easy Auth sign-in. Never deployed: it injects the Easy Auth headers.

  .venv\\Scripts\\python tests\\unit\\review\\preview_s7.py [vigilance|headend|field]   then open http://127.0.0.1:8766/theft

Only Vigilance can start an investigation (04 D-86 (c)). The stub runner answers after 2 seconds and records the launch
like the runner does, so the page shows it."""

import json
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import uvicorn  # noqa: E402
from test_areas import ADMIN, FIELD, NOW, RUNS, s7_candidate  # noqa: E402
from test_review import APPROVER, InProcessApi, LedgerView, proposal  # noqa: E402

from ama17_propapi.clock import FixedClock  # noqa: E402
from ama17_propapi.ledger import MemoryLedger  # noqa: E402
from ama17_propapi.service import ProposalService  # noqa: E402
from ama17_review.app import create_app  # noqa: E402
from ama17_review.areas import MemoryRuns  # noqa: E402

WHO = {"vigilance": ADMIN, "headend": APPROVER, "field": FIELD}[sys.argv[1] if len(sys.argv) > 1 else "vigilance"]
runs = MemoryRuns(RUNS)
ledger = MemoryLedger()
for p in (s7_candidate(154, 0.86), s7_candidate(155, 0.81), s7_candidate(151, 0.35), proposal(1)):
    ledger.add(p)


class StubRunnerLauncher:
    def __init__(self):
        self.pool = ThreadPoolExecutor(max_workers=1)

    def busy(self, asset_id):
        return False

    def start(self, asset_id, body):
        return self.pool.submit(self._run, body)

    def _run(self, body):
        time.sleep(2)
        counts = {"candidates": 13, "executed": 13, "skippedByQuota": 0, "registered": 13, "rejectedByGuardrail": 0}
        runs.rows.append({"PartitionKey": "launch|2026-11-03", "RowKey": "L-20261103-PREVIEW", "agent": "A-02", "trigger": "manual",
                          "status": "done", "startedAt": datetime.now(timezone.utc).isoformat(), "target": json.dumps(body["target"]),
                          "correlationId": body["correlationId"], **counts,
                          "record": json.dumps({"notRunAboveTop": [], "area": {"assetId": body["target"]["assetId"]}})})
        return 200, {"status": "done", "counts": counts}


app = create_app(LedgerView(ledger), InProcessApi(ProposalService(ledger, FixedClock(NOW))), now=lambda: NOW,
                 runs=runs, launcher=StubRunnerLauncher(), launch_wait=5)


@app.middleware("http")
async def simulated_easy_auth(request, call_next):
    request.scope["headers"] = [h for h in request.scope["headers"] if not h[0].startswith(b"x-ms-client-principal")] + [
        (k.encode(), v.encode()) for k, v in WHO.items()]
    return await call_next(request)


if __name__ == "__main__":
    uvicorn.run(app, host="127.0.0.1", port=8766)
