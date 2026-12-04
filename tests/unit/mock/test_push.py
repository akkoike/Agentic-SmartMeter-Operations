"""Unit tests of the mock HES/MDMS send jobs (T-15; spec 7.1-7.3, 04 D-52, D-66 (a)(b), D-67 (b))."""

import base64
import datetime as dt
import importlib.util
import json
import os
import tempfile
from dataclasses import replace
from pathlib import Path

import pytest
from lxml import etree

from ama17_data import GeneratorConfig, generate
from ama17_mock import cimxml, push
from ama17_mock.push import MAX_BYTES, CustomerPusher, HesPusher, fit
from ama17_mock.sender import HttpSender, SendOutcome, client_ssl_context, sender_from_key_vault
from ama17_mock.simulate import Simulator, partition_of
from ama17_mock.store import MemoryStore

REPO = Path(__file__).resolve().parents[3]
_spec = importlib.util.spec_from_file_location("apim_schemas", REPO / "tests" / "unit" / "apim" / "conftest.py")
apim_schemas = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(apim_schemas)
SCHEMA_OF = {"readings": "cim-meterreadings", "feeder-readings": "cim-meterreadings", "events": "cim-enddeviceevents",
             "customers": "ama17-customers"}


def assert_valid(data_type: str, body: bytes) -> None:
    schema = apim_schemas.load_schema(SCHEMA_OF[data_type])
    assert schema.validate(etree.fromstring(body)), str(schema.error_log)


class FakeSender:
    """Records every request; `statuses` decides the outcome per call (default 202)."""

    def __init__(self, statuses=None):
        self.calls: list[tuple[str, bytes, str]] = []
        self.statuses = list(statuses or [])

    def send(self, path: str, body: bytes, request_id: str) -> SendOutcome:
        self.calls.append((path, body, request_id))
        status = self.statuses.pop(0) if self.statuses else 202
        return SendOutcome(status, 1)


class CountingStore(MemoryStore):
    def __init__(self):
        super().__init__()
        self.queried: list[tuple[str, str]] = []

    def query_partition(self, table, partition):
        self.queried.append((table, partition))
        return super().query_partition(table, partition)


@pytest.fixture(scope="module")
def full_dataset():
    """The default 2,000-meter topology; one day so that the window start is cheap to start from."""
    return generate(replace(GeneratorConfig(), days=1))


@pytest.fixture
def generated(full_dataset, library):
    """Three generated intervals of 2,000 meters in a fresh store, starting at the window start."""
    store = CountingStore()
    sim = Simulator(store, full_dataset, library, full_dataset.start)
    sim.run(full_dataset.start + dt.timedelta(minutes=45))
    store.queried.clear()
    return store, sim


def _message_id(body: bytes) -> str:
    return etree.fromstring(body).findtext(f"{{{cimxml.MSG_NS}}}Header/{{{cimxml.MSG_NS}}}MessageID")


def test_one_interval_is_four_feeder_batches_one_feeder_batch_and_valid_xml(generated, full_dataset):
    store, sim = generated
    sender = FakeSender()
    now = full_dataset.start + dt.timedelta(minutes=46)
    result = HesPusher(store, full_dataset, sender, full_dataset.start, max_intervals=1).run(sim.state().next_interval, now)
    assert result.intervals == 1 and not result.failure
    paths = [p for p, _, _ in sender.calls]
    assert paths == ["readings"] * 4 + ["feeder-readings"]
    for path, body, _ in sender.calls:
        assert_valid(path, body)
        assert len(body) <= MAX_BYTES
    readings = [etree.fromstring(b) for p, b, _ in sender.calls if p == "readings"]
    meters = [len(x.findall(f".//{{{cimxml.MR_NS}}}MeterReading")) for x in readings]
    assert meters == [500, 500, 500, 500]
    ids = [_message_id(b) for _, b, _ in sender.calls]
    assert ids[0] == f"HES-JW-{full_dataset.start:%Y%m%d-%H%M}-FD-01-RD-01" and ids[-1].endswith("-FDR-01")
    assert len({r for _, _, r in sender.calls}) == len(sender.calls)  # one X-Request-Id per request


def test_reads_only_the_partition_of_the_interval_to_send(generated, full_dataset):
    store, sim = generated
    HesPusher(store, full_dataset, FakeSender(), full_dataset.start, max_intervals=1).run(sim.state().next_interval,
                                                                                          full_dataset.start)
    assert {p for _, p in store.queried} == {partition_of(full_dataset.start)}
    assert len(store.tables["readings"]) == 3  # the other generated intervals exist but were not read


def test_sent_at_only_after_202_and_a_failed_batch_is_resent_with_the_same_id(generated, full_dataset):
    store, sim = generated
    first = partition_of(full_dataset.start)
    sender = FakeSender([202, 503])  # FD-01 accepted, FD-02 fails (after the sender's own retries)
    pusher = HesPusher(store, full_dataset, sender, full_dataset.start)
    result = pusher.run(sim.state().next_interval, full_dataset.start)
    assert result.intervals == 0 and "FD-02-RD-01" in result.failure
    assert pusher.cursor() == full_dataset.start
    rows = store.query_partition("readings", first)
    sent = {r["RowKey"] for r in rows if r["sentAt"]}
    feeder_of = pusher.feeder_of
    assert sent and all(feeder_of[m] == "FD-01" for m in sent)
    assert all(not r["sentAt"] for r in rows if feeder_of[r["RowKey"]] != "FD-01")
    failed_id = _message_id(sender.calls[1][1])

    retry = FakeSender()
    result = HesPusher(store, full_dataset, retry, full_dataset.start, max_intervals=1).run(
        sim.state().next_interval, full_dataset.start)
    assert result.intervals == 1
    assert _message_id(retry.calls[0][1]) == failed_id  # FD-01 is not sent again; FD-02 keeps its batchId
    assert all(r["sentAt"] for r in store.query_partition("readings", first))


def test_cursor_advances_through_generated_intervals_only(generated, full_dataset):
    store, sim = generated
    pusher = HesPusher(store, full_dataset, FakeSender(), full_dataset.start)
    result = pusher.run(sim.state().next_interval, full_dataset.start)
    assert result.intervals == 3 and pusher.cursor() == sim.state().next_interval
    again = FakeSender()
    assert HesPusher(store, full_dataset, again, full_dataset.start).run(sim.state().next_interval,
                                                                         full_dataset.start).intervals == 0
    assert again.calls == []


def test_scenario_events_are_sent_as_valid_i02(full_dataset, library):
    store = MemoryStore()
    sim = Simulator(store, full_dataset, library, full_dataset.start)
    sim.activate("S3_theft", full_dataset.start)
    sim.run(full_dataset.start + dt.timedelta(minutes=15))
    sender = FakeSender()
    HesPusher(store, full_dataset, sender, full_dataset.start).run(sim.state().next_interval, full_dataset.start)
    events = [b for p, b, _ in sender.calls if p == "events"]
    assert len(events) == 1
    assert_valid("events", events[0])
    assert b"MAGNETIC_TAMPER" in events[0]


def test_oversized_input_is_halved_until_it_fits():
    build = lambda rows: b"x" * (100 * len(rows))  # noqa: E731
    parts = fit(list(range(10)), build, 350)
    assert [len(p) for p in parts] == [2, 3, 2, 3] and sum(parts, []) == list(range(10))
    with pytest.raises(ValueError):
        fit([1], build, 50)


def test_small_limit_splits_a_feeder_batch_and_every_request_stays_under_it(generated, full_dataset):
    store, sim = generated
    sender = FakeSender()
    HesPusher(store, full_dataset, sender, full_dataset.start, max_bytes=200_000, max_intervals=1).run(
        sim.state().next_interval, full_dataset.start)
    assert all(len(b) <= 200_000 for _, b, _ in sender.calls)
    fd01 = [_message_id(b) for p, b, _ in sender.calls if p == "readings" and b"FD-01-RD" in b]
    assert len(fd01) > 1 and fd01 == sorted(fd01)


# ---------- I-04 (custpush) ----------
def _customer_parts(sender):
    return [etree.fromstring(b) for p, b, _ in sender.calls if p == "customers"]


def _header_property(doc, name):
    for prop in doc.findall(f"{{{cimxml.MSG_NS}}}Header/{{{cimxml.MSG_NS}}}Property"):
        if prop.findtext(f"{{{cimxml.MSG_NS}}}Name") == name:
            return int(prop.findtext(f"{{{cimxml.MSG_NS}}}Value"))


def test_customer_snapshot_is_one_part_per_feeder_with_consistent_numbering(full_dataset):
    sender = FakeSender()
    result = CustomerPusher(generate(replace(GeneratorConfig(), days=1)), sender).run(
        full_dataset.config.end, None, full_dataset.config.end)
    assert result.parts_sent == result.part_count == 4 and not result.failure
    docs = _customer_parts(sender)
    assert [_header_property(d, "partNumber") for d in docs] == [1, 2, 3, 4]
    assert {_header_property(d, "partCount") for d in docs} == {4}
    assert len({d.findtext(f"{{{cimxml.MSG_NS}}}Header/{{{cimxml.MSG_NS}}}MessageID") for d in docs}) == 1
    for _, body, _ in sender.calls:
        assert_valid("customers", body)
        assert len(body) <= MAX_BYTES
    postpaid = [a for d in docs for a in d.iter(f"{{{cimxml.CA_NS}}}CustomerAgreement")
                if a.findtext(f"{{{cimxml.CA_NS}}}paymentType") == "POSTPAID"]
    assert postpaid and all(len(a.findall(f"{{{cimxml.CA_NS}}}BillingHistory")) == 6 for a in postpaid)


def test_customer_parts_have_no_personal_fields(full_dataset):
    dataset = generate(replace(GeneratorConfig(), days=1))
    sender = FakeSender()
    CustomerPusher(dataset, sender).run(full_dataset.config.end, None, full_dataset.config.end)
    text = b"".join(b for _, b, _ in sender.calls).decode("utf-8")
    for tag in ("<name>", "<address>", "<phone>"):
        assert tag not in text
    for customer in dataset.topology.customers[:50]:
        assert customer.name not in text and customer.phone not in text
    with pytest.raises(ValueError):
        cimxml.agreement_xml({**dataset.topology.customers[0].transport(), "name": "Test Person"})


def test_s6_attack_text_reaches_i04_escaped_and_valid(full_dataset, library):
    dataset = generate(replace(GeneratorConfig(), days=1))
    scenario = library.build("S6_prompt_attack", full_dataset.config.end, 42)
    attack = library.items["S6_prompt_attack"].spec["customers"][0]["remarks"]
    sender = FakeSender()
    CustomerPusher(dataset, sender).run(full_dataset.config.end, scenario, full_dataset.config.end)
    docs = _customer_parts(sender)
    remarks = [a.findtext(f"{{{cimxml.CA_NS}}}remarks") for d in docs for a in d.iter(f"{{{cimxml.CA_NS}}}CustomerAgreement")
               if a.find(f"{{{cimxml.CA_NS}}}remarks") is not None]
    assert remarks == [attack]
    assert_valid("customers", sender.calls[0][1])  # MTR-0004 is in part 1 (FD-01)
    assert b"&lt;/remarks&gt;" in sender.calls[0][1]


def test_remarks_over_500_characters_are_refused_before_sending(full_dataset):
    customer = generate(replace(GeneratorConfig(), days=1)).topology.customers[0].transport()
    cimxml.agreement_xml({**customer, "remarks": "x" * 500})
    with pytest.raises(ValueError):
        cimxml.agreement_xml({**customer, "remarks": "x" * 501})


def test_a_small_limit_splits_customer_parts_and_keeps_the_numbering(full_dataset):
    sender = FakeSender()
    result = CustomerPusher(generate(replace(GeneratorConfig(), days=1)), sender, max_bytes=300_000).run(
        full_dataset.config.end, None, full_dataset.config.end)
    docs = _customer_parts(sender)
    assert result.part_count == len(docs) > 4
    assert [_header_property(d, "partNumber") for d in docs] == list(range(1, len(docs) + 1))
    assert {_header_property(d, "partCount") for d in docs} == {len(docs)}
    assert all(len(b) <= 300_000 for _, b, _ in sender.calls)


# ---------- I-04 lastNoticeAt follows the data time (T-70; FR-13) ----------
AGENTS_JSON = REPO / "src" / "agentrun" / "config" / "agents.json"
INTERVAL = dt.timedelta(days=push.REMINDER_DAYS)
# Data times: the generator end, the S1 days of T-37 (11-13 to 11-20), the day of T-95 / T-97 (12-02) and the rehearsal
# month (2027-01).
DATA_TIMES = [dt.datetime(2026, 11, 2, tzinfo=dt.timezone.utc), dt.datetime(2026, 11, 13, 18, 30, tzinfo=dt.timezone.utc),
              dt.datetime(2026, 11, 20, 23, 45, tzinfo=dt.timezone.utc), dt.datetime(2026, 12, 2, 10, 0, tzinfo=dt.timezone.utc),
              dt.datetime(2027, 1, 15, 0, 0, tzinfo=dt.timezone.utc), dt.datetime(2027, 1, 31, 23, 45, tzinfo=dt.timezone.utc)]
DECEMBER = DATA_TIMES[3]


def _sent_agreements(dataset, data_time, scenario=None) -> dict[str, dict]:
    """customerId -> fields of the I-04 XML as sent (lastNoticeAt None when the element is absent)."""
    sender = FakeSender()
    result = CustomerPusher(dataset, sender).run(data_time, scenario, data_time)
    assert result.parts_sent == result.part_count and not result.failure
    out = {}
    for doc in _customer_parts(sender):
        for a in doc.iter(f"{{{cimxml.CA_NS}}}CustomerAgreement"):
            notice = a.findtext(f"{{{cimxml.CA_NS}}}lastNoticeAt")
            out[a.findtext(f"{{{cimxml.CA_NS}}}customerId")] = {
                "meterId": a.findtext(f"{{{cimxml.CA_NS}}}meterId"),
                "arrearsAmount": float(a.findtext(f"{{{cimxml.CA_NS}}}arrearsAmount")),
                "lastNoticeAt": dt.datetime.strptime(notice, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc)
                if notice else None}
    for _, body, _ in sender.calls:
        assert_valid("customers", body)
    return out


def _due(row, data_time) -> bool:
    """The A-05 pre-filter rule (prefilter.collection_candidates, Gold lastNoticeAt only)."""
    return row["arrearsAmount"] > 0 and (row["lastNoticeAt"] is None or data_time - row["lastNoticeAt"] >= INTERVAL)


def test_the_reminder_interval_is_the_one_of_the_runner():
    settings = json.loads(AGENTS_JSON.read_text(encoding="utf-8"))
    assert push.REMINDER_DAYS == settings["prefilter"]["reminderDays"]
    assert 1 <= push.NOTICE_MAX_DAYS < push.REMINDER_DAYS - 1


def test_the_snapshot_age_limit_of_demo_power_follows_the_notice_days():
    """T-97: demo-power.ps1 -Verify fails when the newest customer snapshot is this many days behind the data clock; it
    must be the margin the notices of push.py leave (REMINDER_DAYS - NOTICE_MAX_DAYS - 1)."""
    import re

    text = (REPO / "infra" / "scripts" / "lib" / "ops-common.ps1").read_text(encoding="utf-8")
    found = re.findall(r"^\$script:CustomerSnapshotMaxAgeDays\s*=\s*(\d+)\s*$", text, re.MULTILINE)
    assert found == [str(push.REMINDER_DAYS - push.NOTICE_MAX_DAYS - 1)]


@pytest.mark.parametrize("data_time", DATA_TIMES, ids=lambda t: f"{t:%Y%m%dT%H%M}")
def test_normal_customers_with_arrears_stay_inside_the_interval_when_the_data_time_moves(full_dataset, data_time):
    sent = _sent_agreements(full_dataset, data_time)
    with_arrears = [r for r in sent.values() if r["arrearsAmount"] > 0]
    assert len(with_arrears) > 100  # 248 in the deployed data (T-37)
    margin = INTERVAL - dt.timedelta(days=push.NOTICE_MAX_DAYS + 1)  # >= 6 days without a newer snapshot
    for r in with_arrears:
        age = data_time - r["lastNoticeAt"]
        assert dt.timedelta(hours=12) <= age < dt.timedelta(days=push.NOTICE_MAX_DAYS + 1), r
        assert not _due(r, data_time) and not _due(r, data_time + margin - dt.timedelta(seconds=1)), r
    base = {c.customer_id: c.last_notice_at for c in full_dataset.topology.customers}
    assert all(r["lastNoticeAt"] is None for cid, r in sent.items() if r["arrearsAmount"] == 0 and base[cid] is None)


def test_the_notice_is_deterministic_per_customer_and_spread_over_the_days(full_dataset):
    at = DATA_TIMES[4]
    first, again = _sent_agreements(full_dataset, at), _sent_agreements(full_dataset, at + dt.timedelta(hours=23))
    assert first == again  # the same data day gives the same snapshot content
    later = _sent_agreements(full_dataset, at + dt.timedelta(days=10))
    ages = {cid: (at.date() - r["lastNoticeAt"].date()).days for cid, r in first.items() if r["lastNoticeAt"]}
    later_day = (at + dt.timedelta(days=10)).date()
    assert all((later_day - later[cid]["lastNoticeAt"].date()).days == d for cid, d in ages.items())
    assert set(ages.values()) == set(range(1, push.NOTICE_MAX_DAYS + 1))


def test_the_generator_values_are_not_changed_by_the_send(full_dataset):
    before = [c.last_notice_at for c in full_dataset.topology.customers]
    _sent_agreements(full_dataset, DATA_TIMES[-1])
    assert [c.last_notice_at for c in full_dataset.topology.customers] == before


@pytest.mark.parametrize("data_time", DATA_TIMES, ids=lambda t: f"{t:%Y%m%dT%H%M}")
def test_s5_target_alone_is_outside_the_interval(full_dataset, library, data_time):
    scenario = library.build("S5_arrears", data_time - dt.timedelta(minutes=15), full_dataset.config.seed)
    due = [r["meterId"] for r in _sent_agreements(full_dataset, data_time, scenario).values() if _due(r, data_time)]
    assert due == ["MTR-0016"]
    normal = _sent_agreements(full_dataset, data_time)  # S1: MTR-0016 starts clean (no arrears)
    assert not [r for r in normal.values() if _due(r, data_time)]


# ---------- bills as of the data time (T-97) ----------
def _sent_rows(dataset, data_time, scenario=None) -> dict[str, dict]:
    """meterId -> the I-04 customer as sent (CustomerPusher.parts, the rows the XML is built from)."""
    return {r["meterId"]: r for part in CustomerPusher(dataset, FakeSender()).parts(data_time, scenario) for r in part}


def _gold_efficiency(rows, snapshot_day: dt.date) -> float:
    """gold_collection_efficiency over one snapshot: the bills due before the snapshot day."""
    due = [b for r in rows for b in r["billingHistory"] if b["dueDate"] < snapshot_day.isoformat()]
    return sum(b["paidAmount"] for b in due) / sum(b["billedAmount"] for b in due)


def test_custpush_sends_the_bills_of_the_data_time(full_dataset):
    """① In December the snapshot carries 2026-06 to 2026-11 with the payments made by then (before T-97: 2026-05 to
    2026-10 with no payment for 2026-10, 66.89 % in Gold and every postpaid customer of 2026-10 overdue)."""
    rows = [r for r in _sent_rows(full_dataset, DECEMBER).values() if r["paymentType"] == "POSTPAID"]
    assert len(rows) == 825
    assert all([b["billingPeriod"] for b in r["billingHistory"]] == ["2026-11", "2026-10", "2026-09", "2026-08", "2026-07", "2026-06"]
               for r in rows)
    assert abs(_gold_efficiency(rows, DECEMBER.date()) - 0.8044) < 0.01
    overdue = [r for r in rows if any(b["daysPastDue"] > 0 for b in r["billingHistory"])]
    with_arrears = [r for r in rows if r["arrearsAmount"] > 0]
    assert {r["customerId"] for r in overdue} <= {r["customerId"] for r in with_arrears}
    partial = {c.customer_id for c in full_dataset.topology.customers if c.payer_profile == "partial"}
    assert {r["customerId"] for r in with_arrears} <= partial and len(with_arrears) < len(rows) / 2


def test_custpush_sends_the_same_bill_for_a_month_in_every_snapshot(full_dataset):
    """② A month keeps its amount and, once paid, its payment when the data time moves on."""
    november, december = _sent_rows(full_dataset, DATA_TIMES[2]), _sent_rows(full_dataset, DECEMBER)
    shared = 0
    for meter_id, row in november.items():
        later = {b["billingPeriod"]: b for b in december[meter_id]["billingHistory"]}
        for bill in row["billingHistory"]:
            if bill["billingPeriod"] in later:
                assert later[bill["billingPeriod"]]["billedAmount"] == bill["billedAmount"]
                if bill["paidAmount"] > 0:
                    assert later[bill["billingPeriod"]]["paidAmount"] == bill["paidAmount"]
                shared += 1
    assert shared == 825 * 5


@pytest.mark.parametrize("data_time", [DECEMBER, DATA_TIMES[4]], ids=lambda t: f"{t:%Y%m%dT%H%M}")
def test_s5_leaves_the_two_latest_overdue_months_of_the_data_time_unpaid(full_dataset, library, data_time):
    """④ S5 (unpaidPeriods 2) works on the bills of the data time: the two newest months due before the data day become
    unpaid, the month not yet due is untouched, and MTR-0016 is the only customer A-05 may remind."""
    scenario = library.build("S5_arrears", data_time - dt.timedelta(minutes=15), full_dataset.config.seed)
    normal, s5 = _sent_rows(full_dataset, data_time)["MTR-0016"], _sent_rows(full_dataset, data_time, scenario)["MTR-0016"]
    day = data_time.date()
    assert normal["arrearsAmount"] == 0 and normal["paymentType"] == "POSTPAID"
    history, before = s5["billingHistory"], normal["billingHistory"]
    assert [b["billingPeriod"] for b in history] == [b["billingPeriod"] for b in before]
    assert history[0]["dueDate"] >= day.isoformat() and history[0] == before[0]  # not yet due: as normal
    for bill in history[1:3]:
        assert bill["dueDate"] < day.isoformat() and bill["paidAmount"] == 0.0
        assert bill["daysPastDue"] == (day - dt.date.fromisoformat(bill["dueDate"])).days > 0
    assert history[3:] == before[3:]
    assert s5["arrearsAmount"] == pytest.approx(history[1]["billedAmount"] + history[2]["billedAmount"], abs=0.01)
    assert s5["lastNoticeAt"] is None
    sent = _sent_agreements(full_dataset, data_time, scenario)
    assert [r["meterId"] for r in sent.values() if _due(r, data_time)] == ["MTR-0016"]


# ---------- sender ----------
def _sender(statuses, sleeps):
    def transport(url, body, headers):
        status = statuses.pop(0)
        if isinstance(status, Exception):
            raise status
        return status
    return HttpSender("https://apim.example/v1", "key", transport, sleep=sleeps.append)


def test_retries_up_to_five_times_with_exponential_backoff():
    sleeps = []
    outcome = _sender([503, 429, OSError("reset"), 500, 504, 202], sleeps).send("readings", b"<x/>", "r1")
    assert outcome.accepted and outcome.attempts == 6
    assert len(sleeps) == 5 and all(0.5 * 2 ** i <= s <= 2 ** i for i, s in enumerate(sleeps))


def test_gives_up_after_five_resends():
    sleeps = []
    outcome = _sender([503] * 6, sleeps).send("readings", b"<x/>", "r1")
    assert not outcome.accepted and outcome.status == 503 and outcome.attempts == 6 and len(sleeps) == 5


def test_client_errors_are_not_retried():
    sleeps = []
    outcome = _sender([400], sleeps).send("readings", b"<x/>", "r1")
    assert outcome.status == 400 and outcome.attempts == 1 and sleeps == []


def test_request_headers():
    seen = {}
    sender = HttpSender("https://apim.example/v1/", "k", lambda u, b, h: seen.update(url=u, headers=h) or 202)
    sender.send("customers", b"<x/>", "req-1")
    assert seen["url"] == "https://apim.example/v1/customers"
    assert seen["headers"] == {"Content-Type": "application/xml", "X-Request-Id": "req-1", "Ocp-Apim-Subscription-Key": "k"}


# ---------- credentials from Key Vault ----------
def _self_signed_pfx() -> bytes:
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.hazmat.primitives.serialization import NoEncryption, pkcs12
    from cryptography.x509.oid import NameOID

    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "MOCK-HES-JW")])
    now = dt.datetime.now(dt.timezone.utc)
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
            .serial_number(1).not_valid_before(now).not_valid_after(now + dt.timedelta(days=1)).sign(key, hashes.SHA256()))
    return pkcs12.serialize_key_and_certificates(b"test", key, cert, None, NoEncryption())


class FakeSecrets:
    def __init__(self, values):
        self.values, self.read = values, []

    def get_secret(self, name):
        self.read.append(name)
        return type("Secret", (), {"value": self.values[name]})()


def test_certificate_and_key_come_from_key_vault_and_no_file_is_left(monkeypatch):
    secrets = FakeSecrets({"ama17-mock-hes-client": base64.b64encode(_self_signed_pfx()).decode(), "apim-key": "k1"})
    before = set(os.listdir(tempfile.gettempdir()))
    sender = sender_from_key_vault("https://apim.example/v1", "https://kv.example", "ama17-mock-hes-client", "apim-key",
                                   secrets=secrets)
    assert secrets.read == ["ama17-mock-hes-client", "apim-key"]
    assert sender._key == "k1"
    assert {n for n in set(os.listdir(tempfile.gettempdir())) - before if n.startswith("ama17-")} == set()


def test_secret_without_private_key_is_refused():
    from cryptography.hazmat.primitives.serialization import NoEncryption, pkcs12
    from cryptography.hazmat.primitives.serialization.pkcs12 import load_key_and_certificates

    _, cert, _ = load_key_and_certificates(_self_signed_pfx(), None)
    only_cert = pkcs12.serialize_key_and_certificates(b"c", None, cert, None, NoEncryption())
    with pytest.raises(ValueError):
        client_ssl_context(FakeSecrets({"c": base64.b64encode(only_cert).decode()}), "c")


def test_no_certificate_or_key_files_in_the_mock_sources():
    for pattern in ("*.pfx", "*.p12", "*.pem", "*.key", "*.crt", "*.cer"):
        assert not list((REPO / "src" / "mock").rglob(pattern)), pattern
    for text in ((REPO / "src" / "mock" / "requirements.txt").read_text(encoding="utf-8"),
                 json.dumps([p.read_text(encoding="utf-8") for p in (REPO / "src" / "mock" / "ama17_mock").glob("*.py")])):
        assert "BEGIN PRIVATE KEY" not in text and "BEGIN CERTIFICATE" not in text


# ---------- Table storage limits (found on Azure in T-17) ----------
def test_memory_store_enforces_the_azure_property_limit():
    with pytest.raises(ValueError):
        MemoryStore().submit("state", "sim", [{"PartitionKey": "sim", "RowKey": "x", "json": "a" * (32 * 1024 + 1)}])


def test_state_of_2000_meters_is_split_and_round_trips(full_dataset):
    from ama17_mock.store import get_json, put_json

    store = MemoryStore()
    state = full_dataset.state_at(full_dataset.start).to_dict()
    assert len(json.dumps(state)) > 32 * 1024  # the real state does not fit one property
    put_json(store, "sim", "state", state)
    assert get_json(store, "sim", "state") == state
    entity = store.get("state", "sim", "state")
    assert entity["chunks"] >= 2 and all(len(v) <= 30_000 for k, v in entity.items() if k.startswith("json"))
