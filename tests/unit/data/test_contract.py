"""Contract C2 (T-63): the generator builds the same JSON that APIM produces from the CIM XML (I-01 to I-03)."""

import json
from dataclasses import replace
from decimal import Decimal
from pathlib import Path

import pytest

from ama17_data import contract, generate

CASES = Path(__file__).resolve().parents[2] / "integration" / "apim" / "cases"
HEADER_KEYS = ["dataType", "requestId", "batchId", "hesId", "sentAt", "schemaVersion"]


@pytest.fixture(scope="module")
def messages(sample):
    dataset, batches, _ = sample
    request_id, prefix = contract.backfill_ids("run1")
    return [contract.interval_messages(dataset, b, request_id=request_id, batch_prefix=prefix) for b in batches[:4]]


def test_envelope_keys_follow_the_apim_policies(messages):
    for message in messages[0]:
        assert list(message) == HEADER_KEYS + [contract.ROWS_KEY[message["dataType"]]]
        assert message["hesId"] == "MOCK-HES-JW" and message["schemaVersion"] == "1.0"


@pytest.mark.parametrize("case", ["i01-readings", "i02-events", "i03-feeder-readings"])
def test_header_matches_the_apim_test_cases(case):
    """The expected JSON of the APIM tests has the same header and row key (requestId is set by APIM at run time)."""
    expected = json.loads((CASES / f"{case}.json").read_text(encoding="utf-8"))
    data_type = expected["dataType"]
    assert contract.ROWS_KEY[data_type] in expected
    assert [k for k in HEADER_KEYS if k != "requestId"] == [k for k in expected if k in HEADER_KEYS]
    assert (expected["hesId"], expected["schemaVersion"]) == (contract.HES_ID, contract.SCHEMA_VERSION)


def test_one_readings_batch_per_feeder_and_interval(sample, messages):
    dataset, batches, _ = sample
    first = messages[0]
    readings = [m for m in first if m["dataType"] == "readings"]
    assert len(readings) == 4 and all(len(m["readings"]) == 500 for m in readings)
    assert [m["batchId"] for m in readings] == [f"bf-run1-{batches[0].interval_start:%Y%m%d%H%M}-RD-{n:04d}"
                                                for n in range(1, 5)]
    feeder_of = {m.meter_id: m.feeder_id for m in dataset.topology.meters}
    assert all(len({feeder_of[r["meterId"]] for r in m["readings"]}) == 1 for m in readings)
    feeder = [m for m in first if m["dataType"] == "feeder-readings"]
    assert len(feeder) == 1 and len(feeder[0]["feederReadings"]) == 44
    assert not [m for m in first if m["dataType"] == "events"]  # normal state has no events


def test_rows_are_the_generator_rows_unchanged(sample, messages):
    _, batches, _ = sample
    for batch, msgs in zip(batches, messages):
        sent = [r for m in msgs if m["dataType"] == "readings" for r in m["readings"]]
        assert sorted(sent, key=lambda r: r["meterId"]) == sorted(batch.readings, key=lambda r: r["meterId"])


def test_backfill_ids_and_default_sent_at(sample, messages):
    _, batches, _ = sample
    assert {m["requestId"] for ms in messages for m in ms} == {"backfill-run1"}
    assert all(m["batchId"].startswith("bf-run1-") for ms in messages for m in ms)
    assert {m["sentAt"] for m in messages[0]} == {batches[1].interval_start.strftime("%Y-%m-%dT%H:%M:%SZ")}
    with pytest.raises(ValueError):
        contract.backfill_ids("bad id/../")


def test_split_when_a_feeder_exceeds_the_batch_size(sample):
    dataset, batches, _ = sample
    msgs = contract.interval_messages(dataset, batches[0], request_id="r", batch_prefix="p", max_readings=200)
    sizes = [len(m["readings"]) for m in msgs if m["dataType"] == "readings"]
    assert sizes == [200, 200, 100] * 4


def test_events_get_their_own_message(default_config):
    small = generate(replace(default_config, days=1, feeders=1, transformers_per_feeder=1, meters_per_transformer=5))
    batch = next(small.iter_intervals())
    batch.events = [{"eventId": "e1", "meterId": "MTR-0001", "occurredAt": "2026-11-01T00:03:00Z",
                     "eventType": "COVER_OPEN", "severity": "WARN", "attributes": {"durationSec": "12"}}]
    msgs = contract.interval_messages(small, batch, request_id="r", batch_prefix="p")
    events = [m for m in msgs if m["dataType"] == "events"]
    assert len(events) == 1 and events[0]["events"] == batch.events and events[0]["batchId"].endswith("-EVT-0001")


def test_comparable_ignores_route_fields_batching_and_number_format(messages):
    ours = contract.comparable(messages[0])
    rebatched = []
    for m in messages[0]:
        rows = m[contract.ROWS_KEY[m["dataType"]]]
        for i in range(0, len(rows), 333):  # another split, other route fields, numbers parsed as Decimal
            part = json.loads(json.dumps(m), parse_float=Decimal)
            part.update(requestId="apim-xyz", batchId=f"HES-{i}", sentAt="2026-11-02T00:31:05Z")
            part[contract.ROWS_KEY[m["dataType"]]] = json.loads(json.dumps(rows[i:i + 333]), parse_float=Decimal)
            rebatched.append(part)
    assert contract.comparable(reversed(rebatched)) == ours


def test_comparable_detects_a_changed_value(messages):
    ours = contract.comparable(messages[0])
    changed = json.loads(json.dumps(messages[0]))
    changed[0]["readings"][0]["importKWh"] += 0.0001
    assert contract.comparable(changed) != ours
    other_schema = json.loads(json.dumps(messages[0]))
    other_schema[0]["schemaVersion"] = "1.1"
    assert contract.comparable(other_schema) != ours
