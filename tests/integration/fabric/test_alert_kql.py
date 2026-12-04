"""Alert queries AQ-01..AQ-04 (T-20; src/fabric/kqldb_ama17/DatabaseSchema.kql, section "Alerts") run on the Eventhouse
query endpoint with synthetic datatables. Read-only: the functions are sent as `let` statements with each query, nothing
is created or ingested. The last tests run the wrappers on the live tables (S1, the normal state: no alert).

Needs `az login` (the operator can query kqldb_ama17) and .azure/<env>/fabric.json (eventhouseUri, eventhouseDatabase).
Run:  $env:AMA17_KQL_TESTS = '1'; .venv\\Scripts\\python -m pytest tests/integration/fabric -q
"""

import json
import os
import re
import subprocess
import time
import urllib.error
import urllib.request
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
SCHEMA = REPO / "src" / "fabric" / "kqldb_ama17" / "DatabaseSchema.kql"
ENV = os.environ.get("AMA17_ENV", "dev")

pytestmark = pytest.mark.skipif(os.environ.get("AMA17_KQL_TESTS") != "1", reason="set AMA17_KQL_TESTS=1 (needs az login)")

_FUNCTION = re.compile(r"^\.create-or-alter function with \(.*?\) (\w+)\((.*)\) \{$")


def functions_as_lets(text: str) -> str:
    """Every `.create-or-alter function ... Name(params) {` block (ending at a line `}`) as `let Name = (params) {...};`."""
    lets, lines, i = [], text.splitlines(), 0
    while i < len(lines):
        m = _FUNCTION.match(lines[i])
        if not m:
            i += 1
            continue
        body = []
        i += 1
        while lines[i] != "}":
            body.append(lines[i])
            i += 1
        lets.append(f"let {m.group(1)} = ({m.group(2)}) {{\n" + "\n".join(body) + "\n};")
        i += 1
    return "\n".join(lets)


LETS = functions_as_lets(SCHEMA.read_text(encoding="utf-8"))


@pytest.fixture(scope="module")
def kusto():
    cfg = json.loads((REPO / ".azure" / ENV / "fabric.json").read_text(encoding="utf-8-sig"))
    token = subprocess.run("az account get-access-token --resource https://kusto.kusto.windows.net --query accessToken -o tsv",
                           shell=True, capture_output=True, text=True, check=True).stdout.strip()

    def query(csl: str) -> list[dict]:
        body = json.dumps({"db": cfg["eventhouseDatabase"], "csl": LETS + "\n" + csl}).encode("utf-8")
        request = urllib.request.Request(f"{cfg['eventhouseUri']}/v1/rest/query", data=body, method="POST",
                                         headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(request, timeout=120) as response:
                table = json.loads(response.read())["Tables"][0]
        except urllib.error.HTTPError as error:
            raise AssertionError(error.read().decode("utf-8", "replace")[:3000]) from None
        names = [c["ColumnName"] for c in table["Columns"]]
        return [dict(zip(names, row)) for row in table["Rows"]]

    return query


W0, W1 = "datetime(2026-11-06T10:00:00Z)", "datetime(2026-11-06T10:01:00Z)"  # the window of ingestion under test
BEFORE, INSIDE = "datetime(2026-11-06T09:59:00Z)", "datetime(2026-11-06T10:00:30Z)"
TOPOLOGY = ("datatable(meterId: string, transformerId: string)['MTR-0001','TR-01','MTR-0002','TR-01','MTR-0003','TR-01',"
            "'MTR-0004','TR-01','MTR-0101','TR-02','MTR-0102','TR-02','MTR-0201','TR-03']")


def events(*rows) -> str:
    cells = ",".join(f"'{m}',datetime({t}),'{e}',{it}" for m, t, e, it in rows)
    return f"datatable(meterId: string, occurredAt: datetime, eventType: string, it: datetime)[{cells}]"


# ---- AQ-01 outage cluster --------------------------------------------------------------------------------------------

def test_aq01_fires_once_when_a_transformer_reaches_two_meters(kusto):
    rows = kusto(f"AlertOutageOn({events(*[(f'MTR-000{n}', '2026-11-06T09:15:00Z', 'POWER_OUTAGE', INSIDE) for n in range(1, 5)])}, "
                 f"{TOPOLOGY}, {W0}, {W1})")
    assert len(rows) == 1
    row = rows[0]
    assert (row["rule"], row["agent"], row["trigger"], row["route"]) == ("AQ-01", "A-04", "alert", "runs")
    assert json.loads(row["target"]) == {"assetId": "TR-01"}
    assert row["alertKey"] == "AQ-01-TR-01-202611060915" and row["meters"] == 4
    assert row["dataTime"] == "2026-11-06T09:15:00Z"


def test_aq01_does_not_fire_again_while_the_cluster_lasts_or_for_one_meter(kusto):
    already = [("MTR-0001", "2026-11-06T09:15:00Z", "POWER_OUTAGE", BEFORE), ("MTR-0002", "2026-11-06T09:15:00Z", "POWER_OUTAGE", BEFORE),
               ("MTR-0003", "2026-11-06T09:20:00Z", "POWER_OUTAGE", INSIDE),  # third meter of a cluster already alerted
               ("MTR-0101", "2026-11-06T09:20:00Z", "POWER_OUTAGE", INSIDE),  # one meter only on TR-02
               ("MTR-0201", "2026-11-06T09:20:00Z", "MAGNETIC_TAMPER", INSIDE)]
    assert kusto(f"AlertOutageOn({events(*already)}, {TOPOLOGY}, {W0}, {W1})") == []


def test_aq01_meters_more_than_15_data_minutes_apart_are_no_cluster(kusto):
    rows = [("MTR-0101", "2026-11-06T08:00:00Z", "POWER_OUTAGE", BEFORE), ("MTR-0102", "2026-11-06T09:20:00Z", "POWER_OUTAGE", INSIDE)]
    assert kusto(f"AlertOutageOn({events(*rows)}, {TOPOLOGY}, {W0}, {W1})") == []


def test_aq01_rows_per_window_are_capped(kusto):
    rows = [(m, "2026-11-06T09:15:00Z", "POWER_OUTAGE", INSIDE) for m in ("MTR-0001", "MTR-0002", "MTR-0101", "MTR-0102")]
    assert len(kusto(f"AlertOutageOn({events(*rows)}, {TOPOLOGY}, {W0}, {W1}, 1)")) == 1
    assert len(kusto(f"AlertOutageOn({events(*rows)}, {TOPOLOGY}, {W0}, {W1})")) == 2


# ---- AQ-02 tamper ----------------------------------------------------------------------------------------------------

def test_aq02_fires_on_a_new_tamper_event(kusto):
    rows = kusto(f"AlertTamperOn({events(('MTR-0001', '2026-11-06T09:30:00Z', 'MAGNETIC_TAMPER', INSIDE))}, {W0}, {W1})")
    assert len(rows) == 1
    assert rows[0]["alertKey"] == "AQ-02-MTR-0001-202611060930" and json.loads(rows[0]["target"]) == {"meterId": "MTR-0001"}
    assert (rows[0]["agent"], rows[0]["route"], rows[0]["dataTime"]) == ("A-02", "runs", "2026-11-06T09:30:00Z")


def test_aq02_repeated_tamper_within_15_data_minutes_does_not_fire(kusto):
    rows = [("MTR-0001", "2026-11-06T09:30:00Z", "COVER_OPEN", BEFORE), ("MTR-0001", "2026-11-06T09:40:00Z", "MAGNETIC_TAMPER", INSIDE),
            ("MTR-0002", "2026-11-06T09:00:00Z", "COVER_OPEN", BEFORE), ("MTR-0002", "2026-11-06T09:40:00Z", "COVER_OPEN", INSIDE),
            ("MTR-0003", "2026-11-06T09:40:00Z", "POWER_OUTAGE", INSIDE)]
    fired = kusto(f"AlertTamperOn({events(*rows)}, {W0}, {W1})")
    assert [r["alertKey"] for r in fired] == ["AQ-02-MTR-0002-202611060940"]


# ---- AQ-03 low credit ------------------------------------------------------------------------------------------------

def balances(*rows) -> str:
    cells = ",".join(f"'{m}',datetime({t}),{b},{it}" for m, t, b, it in rows)
    return f"datatable(meterId: string, intervalStart: datetime, balance: real, it: datetime)[{cells}]"


def test_aq03_one_row_per_window_for_the_meters_that_cross_the_threshold(kusto):
    rows = [("MTR-0002", "2026-11-06T09:00:00Z", 150.0, BEFORE), ("MTR-0002", "2026-11-06T09:15:00Z", 80.0, INSIDE),
            ("MTR-0003", "2026-11-06T09:15:00Z", 60.0, INSIDE),  # no earlier reading in the lookback: counts as crossing
            ("MTR-0004", "2026-11-06T09:00:00Z", 90.0, BEFORE), ("MTR-0004", "2026-11-06T09:15:00Z", 70.0, INSIDE),  # already low
            ("MTR-0005", "2026-11-06T09:15:00Z", 300.0, INSIDE)]
    fired = kusto(f"AlertLowCreditOn({balances(*rows)}, {W0}, {W1})")
    assert len(fired) == 1
    assert fired[0]["alertKey"] == "AQ-03-202611061000" and fired[0]["meters"] == 2
    assert (fired[0]["agent"], fired[0]["route"], fired[0]["target"]) == ("A-03", "window", "{}")
    assert fired[0]["dataTime"] == "2026-11-06T09:30:00Z"


def test_aq03_no_row_without_a_crossing(kusto):
    rows = [("MTR-0004", "2026-11-06T09:00:00Z", 90.0, BEFORE), ("MTR-0004", "2026-11-06T09:15:00Z", 70.0, INSIDE),
            ("MTR-0005", "2026-11-06T09:15:00Z", 300.0, INSIDE)]
    assert kusto(f"AlertLowCreditOn({balances(*rows)}, {W0}, {W1})") == []


# ---- AQ-04 consumption drop ------------------------------------------------------------------------------------------

def drop_readings(zero_intervals: int) -> str:
    """30 days of 1 kWh per 15 minutes for MTR-0001 and MTR-0002; MTR-0001 reads 0 over the last `zero_intervals`.
    Only the last interval is ingested inside the window."""
    return f"""(range i from 0 to 2879 step 1
| extend intervalStart = datetime(2026-10-07T10:00:00Z) + i * 15m
| extend meterId = pack_array('MTR-0001', 'MTR-0002') | mv-expand meterId to typeof(string)
| extend importKWh = iff(meterId == 'MTR-0001' and i > 2879 - {zero_intervals}, 0.0, 1.0)
| extend it = iff(i == 2879, {INSIDE}, {BEFORE})
| project meterId, intervalStart, importKWh, it)"""


def test_aq04_fires_when_the_ratio_crosses_below_40_percent(kusto):
    # 58 zero intervals: 24-hour ratio 9.5/24 = 0.396 now; 57 at the previous data time: 9.75/24 = 0.406.
    fired = kusto(f"AlertConsumptionDropOn({drop_readings(58)}, {W0}, {W1})")
    assert [(r["alertKey"], json.loads(r["target"])) for r in fired] == [("AQ-04-MTR-0001-202611061000", {"meterId": "MTR-0001"})]
    assert fired[0]["dataTime"] == "2026-11-06T10:00:00Z" and fired[0]["agent"] == "A-02"


def test_aq04_does_not_fire_again_once_below_or_above_the_ratio(kusto):
    assert kusto(f"AlertConsumptionDropOn({drop_readings(70)}, {W0}, {W1})") == []  # crossed in an earlier window
    assert kusto(f"AlertConsumptionDropOn({drop_readings(40)}, {W0}, {W1})") == []  # 14/24 = 0.58


# ---- live tables (the normal state S1: no alert) ---------------------------------------------------------------------

def test_wrappers_on_the_live_tables_return_no_alert_in_the_normal_state(kusto):
    started = time.monotonic()
    for query in ("let e = AlertWindowEnd(1m); AlertOutage(e - 1m, e)", "let e = AlertWindowEnd(1m); AlertTamper(e - 1m, e)",
                  "let e = AlertWindowEnd(1m); AlertLowCredit(e - 1m, e)", "let e = AlertWindowEnd(5m); AlertConsumptionDrop(e - 5m, e)",
                  # a whole day of windows at once: still no crossing in the normal state
                  "let e = AlertWindowEnd(1m); AlertLowCredit(e - 1d, e)", "let e = AlertWindowEnd(1m); AlertConsumptionDrop(e - 1h, e)"):
        assert kusto(query) == [], query
    print(f"live wrappers: {time.monotonic() - started:.1f} s for 6 queries")


def test_topology_and_low_credit_targets_on_the_live_tables(kusto):
    topology = kusto("MeterTopology() | summarize meters = count(), transformers = dcount(transformerId), feeders = dcount(feederId)")[0]
    assert topology == {"meters": 2000, "transformers": 40, "feeders": 4}
    assert kusto("LowCreditNow()") == []
    assert kusto("print t = IsoUtc(datetime(2026-11-06T07:45:00Z))")[0]["t"] == "2026-11-06T07:45:00Z"
