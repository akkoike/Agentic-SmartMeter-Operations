"""Contract C2 (T-67, 04 D-66 (c)②): for the same intervals, the JSON that APIM makes from the mock side's CIM XML
equals the JSON that nb_backfill writes with ama17_data.contract. See README.md for what is compared."""

import json
from dataclasses import replace
from decimal import Decimal

import policy_harness
import pytest

from ama17_data import GeneratorConfig, contract, generate
from ama17_mock.push import HesPusher
from ama17_mock.scenarios import ScenarioLibrary
from ama17_mock.sender import SendOutcome
from ama17_mock.simulate import Simulator
from ama17_mock.store import MemoryStore

POLICY_OF = {"readings": "i01-readings.xml", "events": "i02-events.xml", "feeder-readings": "i03-feeder-readings.xml"}
INTERVALS = 3
SCENARIO = "S3_theft"  # MAGNETIC_TAMPER event and lowered metering from the second interval


class CapturingSender:
    def __init__(self):
        self.calls: list[tuple[str, bytes]] = []

    def send(self, path, body, request_id):
        self.calls.append((path, body))
        return SendOutcome(202, 1)


def _config() -> GeneratorConfig:
    return replace(GeneratorConfig(), days=1)  # default 2,000-meter topology; the window start is cheap to start from


def _mock_side(config: GeneratorConfig, tmp_path):
    """Live path: metersim writes the tables, hespush builds the XML; APIM's C# turns it into JSON."""
    dataset = generate(config)
    library = ScenarioLibrary()
    store = MemoryStore()
    sim = Simulator(store, dataset, library, dataset.start)
    sim.activate(SCENARIO, dataset.start + dataset.step)
    sim.run(dataset.start + dataset.step * INTERVALS)
    sender = CapturingSender()
    result = HesPusher(store, dataset, sender, dataset.start).run(sim.state().next_interval, dataset.start)
    assert result.intervals == INTERVALS and not result.failure
    pairs = []
    for i, (path, body) in enumerate(sender.calls):
        file = tmp_path / f"{i:03d}-{path}.xml"
        file.write_bytes(body)
        pairs.append((POLICY_OF[path], file))
    work = tmp_path / "harness"
    work.mkdir()
    outputs = policy_harness.run(policy_harness.build(sorted(set(POLICY_OF.values())), work), pairs)
    errors = [o["error"] for o in outputs if "error" in o]
    assert not errors, errors
    return [json.loads(o["output"], parse_float=Decimal) for o in outputs]


def _backfill_side(config: GeneratorConfig) -> list[dict]:
    """Backfill path: the generator's rows wrapped by ama17_data.contract, as nb_backfill writes them."""
    dataset = generate(config)
    scenario = ScenarioLibrary().build(SCENARIO, dataset.start + dataset.step, config.seed)
    request_id, prefix = contract.backfill_ids("contract-test")
    stop = dataset.start + dataset.step * INTERVALS
    return list(contract.iter_messages(dataset, request_id=request_id, batch_prefix=prefix, stop=stop, adj=scenario))


@pytest.fixture(scope="module")
def apim_messages(tmp_path_factory):
    if not policy_harness.dotnet():
        pytest.skip("dotnet SDK not found; the contract test needs the local policy harness")
    return _mock_side(_config(), tmp_path_factory.mktemp("contract"))


@pytest.fixture(scope="module")
def backfill_messages():
    return _backfill_side(_config())


def test_the_intervals_cover_normal_missing_estimated_and_events(backfill_messages):
    rows = [r for m in backfill_messages if m["dataType"] == "readings" for r in m["readings"]]
    assert {r["quality"] for r in rows} == {"VALID", "MISSING", "ESTIMATED"}
    assert any(r.get("balance") is not None for r in rows)
    events = [e for m in backfill_messages if m["dataType"] == "events" for e in m["events"]]
    assert {e["eventType"] for e in events} == {"MAGNETIC_TAMPER"}
    assert len({r["intervalStart"] for r in rows}) == INTERVALS


def test_apim_json_equals_the_backfill_json(apim_messages, backfill_messages):
    ours, theirs = contract.comparable(backfill_messages), contract.comparable(apim_messages)
    assert set(ours) == set(theirs) == {"readings", "feeder-readings", "events"}
    for data_type in ours:
        assert theirs[data_type]["headers"] == ours[data_type]["headers"]
        assert len(theirs[data_type]["rows"]) == len(ours[data_type]["rows"])
        for mine, apim in zip(ours[data_type]["rows"], theirs[data_type]["rows"]):
            assert apim == mine, (data_type, mine, apim)


def test_route_fields_are_set_by_each_route(apim_messages, backfill_messages):
    assert {m["requestId"] for m in backfill_messages} == {"backfill-contract-test"}
    assert all(m["batchId"].startswith("bf-contract-test-") for m in backfill_messages)
    assert {m["requestId"] for m in apim_messages} == {policy_harness.TEST_REQUEST_ID}
    assert all(m["batchId"].startswith("HES-JW-") for m in apim_messages)


def test_a_generator_change_on_one_side_breaks_the_contract(apim_messages):
    """Stands in for a different generator version on the backfill side (a 0.1 % change of the noise)."""
    changed = _backfill_side(replace(_config(), noise_sd=GeneratorConfig.noise_sd + 0.001))
    assert contract.comparable(changed)["readings"] != contract.comparable(apim_messages)["readings"]
