"""Version pinning of the generator (T-63, 04 D-66 (c)①). The mock side (T-17) and nb_backfill (T-66) must produce the
same values; they agree on the version, so the values of a version must never change.

If test_output_is_pinned_for_this_version fails, the generated values changed: bump __version__ in
src/data/ama17_data/__init__.py and add the new fingerprint to PINNED (never edit an existing entry).
"""

import hashlib
import json
import os
import tomllib
from dataclasses import replace
from datetime import datetime, timezone
from pathlib import Path

import ama17_data
from ama17_data import __version__, generate

REPO = Path(__file__).resolve().parents[3]

# Fingerprint of the default configuration (seed 42, 2,000 meters) over the 2-day window of the `sample` fixture:
# readings, feeder readings, events, bills and the customer records sent to Azure.
PINNED = {
    "0.2.0": "f7d6b508c0568a124a6921a3208b4e317a31e044e5684249fbe47bf9d1ad8b45",
}


def fingerprint(dataset, batches, billing) -> str:
    digest = hashlib.sha256()

    def add(row: dict) -> None:
        digest.update(json.dumps(row, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode())
        digest.update(b"\n")

    for batch in batches:
        for row in (*batch.readings, *batch.feeder_readings, *batch.events):
            add(row)
    for row in billing:
        add(row)
    for customer in dataset.topology.customers:
        add(customer.transport())
    return digest.hexdigest()


def test_output_is_pinned_for_this_version(sample):
    assert __version__ in PINNED, f"no fingerprint pinned for version {__version__}; add it to PINNED"
    assert fingerprint(*sample) == PINNED[__version__], (
        "generated values changed without a version bump: bump __version__ and pin the new fingerprint")


# Bills as of later data times (T-97): the mock side sends them with each customer snapshot and 3g-demo-data.ps1 -Verify
# recomputes them locally, so they are pinned like the window-end output (added to 0.2.0 without changing its values).
PINNED_AS_OF = {
    "0.2.0": "818e3f587f45b268a6a8989c4d66419feb4dc2df4630b01f57cbd233614db160",
}
AS_OF = [datetime(2026, 12, 2, 10, 0, tzinfo=timezone.utc), datetime(2027, 1, 31, 23, 45, tzinfo=timezone.utc)]


def fingerprint_as_of(dataset) -> str:
    digest = hashlib.sha256()
    for at in AS_OF:
        for customer in dataset.customers_at(at):
            digest.update(json.dumps(customer.transport(), sort_keys=True, separators=(",", ":")).encode())
            digest.update(b"\n")
    return digest.hexdigest()


def test_bills_as_of_a_data_time_are_pinned_for_this_version(sample):
    assert __version__ in PINNED_AS_OF, f"no fingerprint pinned for version {__version__}; add it to PINNED_AS_OF"
    assert fingerprint_as_of(sample[0]) == PINNED_AS_OF[__version__], (
        "bills as of a data time changed without a version bump: bump __version__ and pin the new fingerprint")


def test_fingerprint_detects_a_logic_change(default_config, sample):
    """A change in the generated values (here a 0.1 % noise change) changes the fingerprint."""
    changed = generate(replace(default_config, days=2, noise_sd=default_config.noise_sd + 0.001))
    batches = list(changed.iter_intervals())
    assert fingerprint(changed, batches, changed.billing()) != fingerprint(*sample)


def test_version_is_defined_once():
    pyproject = tomllib.loads((REPO / "src" / "data" / "pyproject.toml").read_text(encoding="utf-8"))
    assert "version" not in pyproject["project"] and "version" in pyproject["project"]["dynamic"]
    assert pyproject["tool"]["setuptools"]["dynamic"]["version"] == {"attr": "ama17_data.__version__"}
    assert pyproject["project"]["dependencies"] == []


def test_package_comes_from_where_the_run_expects():
    location = Path(ama17_data.__file__).resolve()
    if os.environ.get("AMA17_DATA_FROM_WHEEL") == "1":
        assert REPO / "src" not in location.parents, f"expected the installed wheel, got {location}"
    else:
        assert location.parent == REPO / "src" / "data" / "ama17_data"
