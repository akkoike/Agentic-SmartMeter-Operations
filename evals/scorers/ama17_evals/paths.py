"""Locations and import paths. The harness imports the runner (src/agentrun) and the generator (src/data) as code."""

import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
EVALS = REPO / "evals"
DATASETS = EVALS / "datasets"
RESULTS = EVALS / "results"
REPORTS = EVALS / "reports"

for p in (REPO / "src" / "agentrun", REPO / "src" / "data"):
    if str(p) not in sys.path:
        sys.path.insert(0, str(p))
