import os
import sys
from dataclasses import replace
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
# AMA17_DATA_FROM_WHEEL=1 takes ama17_data from the installed wheel (T-63); the mock app itself always comes from src.
_paths = [REPO / "src" / "mock"] if os.environ.get("AMA17_DATA_FROM_WHEEL") == "1" else [REPO / "src" / "data", REPO / "src" / "mock"]
for path in _paths:
    if str(path) not in sys.path:
        sys.path.insert(0, str(path))

from ama17_data import GeneratorConfig, generate  # noqa: E402
from ama17_mock.scenarios import ScenarioLibrary  # noqa: E402
from ama17_mock.simulate import Simulator  # noqa: E402
from ama17_mock.store import MemoryStore  # noqa: E402

END = datetime(2026, 11, 2, tzinfo=timezone.utc)


@pytest.fixture(scope="session")
def small_config() -> GeneratorConfig:
    """TR-01 with 50 meters (the scenario meters) and a second, hotspot transformer; two days."""
    return replace(GeneratorConfig(), days=2, feeders=1, transformers_per_feeder=2, meters_per_transformer=50)


@pytest.fixture(scope="session")
def library() -> ScenarioLibrary:
    return ScenarioLibrary()


@pytest.fixture
def simulator(small_config, library):
    def make(switch: datetime | None = None, **kwargs) -> Simulator:
        return Simulator(MemoryStore(), generate(small_config), library, switch or END - timedelta(days=1), **kwargs)
    return make
