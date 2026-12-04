import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
for path in (REPO / "src" / "data", REPO / "src" / "mock", REPO / "tests" / "unit" / "apim" / "harness"):
    if str(path) not in sys.path:
        sys.path.insert(0, str(path))
