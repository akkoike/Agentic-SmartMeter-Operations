"""Unit tests of the backfill helpers (T-66): the C2 messages rebuilt from the stored dataset equal the messages of the
generator itself (contract C2), and a stored dataset is read again instead of being generated again (03 R-21)."""

import json
import sys
from dataclasses import replace
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
for path in (REPO / "src" / "data", REPO / "src" / "fabric"):
    if str(path) not in sys.path:
        sys.path.insert(0, str(path))

import ama17_backfill as backfill  # noqa: E402
from ama17_data import GeneratorConfig, __version__, contract, generate  # noqa: E402

SMALL = replace(GeneratorConfig(), days=2, feeders=2, transformers_per_feeder=2, meters_per_transformer=10)


def _messages(folder: Path) -> list[dict]:
    return [json.loads(line) for f in sorted(folder.glob("c2-*.jsonl")) for line in f.read_text(encoding="utf-8").splitlines()]


def test_messages_from_the_stored_dataset_equal_the_generator(tmp_path):
    folder = backfill.dataset_folder(tmp_path, SMALL)
    manifest, generated = backfill.ensure_dataset(SMALL, folder)
    assert generated and manifest["version"] == __version__ and manifest["rows"]["readings"] == 40 * 96 * 2
    counts = backfill.write_messages(SMALL, folder, "test1", tmp_path / "c2")
    assert counts == {"messages": 96 * 2 * 3, "readings": 40 * 96 * 2, "feederReadings": (4 + 2) * 96 * 2, "files": 2}
    ours = _messages(tmp_path / "c2")
    request_id, prefix = contract.backfill_ids("test1")
    expected = list(contract.iter_messages(generate(SMALL), request_id=request_id, batch_prefix=prefix))
    assert contract.comparable(ours) == contract.comparable(expected)
    assert {m["requestId"] for m in ours} == {"backfill-test1"}
    assert all(m["batchId"].startswith("bf-test1-") for m in ours)
    assert [m["batchId"] for m in ours] == [m["batchId"] for m in expected]


def test_a_stored_dataset_is_read_again(tmp_path):
    folder = backfill.dataset_folder(tmp_path, SMALL)
    first, generated = backfill.ensure_dataset(SMALL, folder)
    again, generated_again = backfill.ensure_dataset(SMALL, folder)
    assert generated and not generated_again and again == first
    _, forced = backfill.ensure_dataset(SMALL, folder, force=True)
    assert forced
    other = replace(SMALL, seed=7)
    assert backfill.dataset_folder(tmp_path, other) != folder


def test_switch_time_and_ingest_command():
    assert backfill.switch_time(GeneratorConfig()) == "2026-11-02T00:00:00Z"
    command = backfill.ingest_command("RawIngest", "abfss://ws@onelake.dfs.fabric.microsoft.com/lh/Files/x.jsonl")
    assert command.startswith(".ingest async into table RawIngest (h'abfss://") and "multijson" in command
    assert ";impersonate'" in command


def test_pending_files_skip_ingested_days():
    files = [Path("c2/c2-20261003.jsonl"), Path("c2/c2-20261004.jsonl"), Path("c2/c2-20261101.jsonl")]
    assert backfill.file_day("c2-20261101.jsonl") == "2026-11-01"
    assert backfill.pending_files(files, {"2026-10-03"}) == files[1:]
    assert backfill.pending_files(files, set()) == files


def test_gap_messages_equal_what_the_mock_sent_live(tmp_path):
    """06 open item #21 (T-31): the intervals the Eventhouse lost are rebuilt exactly as the mock generated them live
    (state at the switch time, then interval by interval), including the prepaid balances after a day of consumption."""
    from datetime import timedelta

    from ama17_data.generator import IntervalBatch

    if str(REPO / "src" / "mock") not in sys.path:
        sys.path.insert(0, str(REPO / "src" / "mock"))
    from ama17_mock.scenarios import ScenarioLibrary
    from ama17_mock.simulate import Simulator, partition_of
    from ama17_mock.store import MemoryStore

    dataset = generate(SMALL)
    switch, step = SMALL.end, dataset.step
    sim = Simulator(MemoryStore(), dataset, ScenarioLibrary(), switch, max_intervals_per_run=200)
    assert sim.run(switch + timedelta(days=1)).intervals == 96

    def live(table, ts):
        return [json.loads(e["payload"]) for e in sim.store.query_partition(table, partition_of(ts))]

    missing = [switch + i * step for i in (0, 1, 50, 94, 95)]
    counts = backfill.gap_messages(SMALL, switch, missing, "gap1", tmp_path / "gap")
    assert counts["files"] == 1 and counts["readings"] == 40 * 5
    ours = [json.loads(line) for f in sorted((tmp_path / "gap").glob("c2gap-*.jsonl"))
            for line in f.read_text(encoding="utf-8").splitlines()]
    request_id, prefix = contract.backfill_ids("gap1")
    expected = [m for ts in missing for m in contract.interval_messages(
        dataset, IntervalBatch(ts, live("readings", ts), live("feeder", ts), live("events", ts)),
        request_id=request_id, batch_prefix=prefix)]
    assert contract.comparable(ours) == contract.comparable(expected)
    assert {m["requestId"] for m in ours} == {"backfill-gap1"}


def test_missing_and_partial_intervals():
    from datetime import datetime, timedelta, timezone

    step = timedelta(minutes=15)
    switch = datetime(2026, 11, 2, tzinfo=timezone.utc)
    present = {switch + 2 * step: 40, switch + 3 * step: 12}
    missing, partial = backfill.missing_intervals(switch, switch + 5 * step, present, step, 40)
    assert missing == [switch, switch + step, switch + 4 * step] and partial == [switch + 3 * step]
