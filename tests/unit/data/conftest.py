import os
import sys
from dataclasses import replace
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
# AMA17_DATA_FROM_WHEEL=1 tests the installed wheel instead of src/data (T-63, src/data/build-wheel.ps1 -Verify).
if os.environ.get("AMA17_DATA_FROM_WHEEL") != "1":
    sys.path.insert(0, str(REPO / "src" / "data"))

from ama17_data import GeneratorConfig, generate  # noqa: E402


@pytest.fixture(scope="session")
def default_config() -> GeneratorConfig:
    return GeneratorConfig()


@pytest.fixture(scope="session")
def sample(default_config):
    """Two days of the full 2,000-meter topology, materialised once for the whole session."""
    dataset = generate(replace(default_config, days=2))
    batches = list(dataset.iter_intervals())
    billing = dataset.billing()
    return dataset, batches, billing
