"""nb_run_agent (T-20, T-99): the requests each route sends and the record it leaves. The notebook code runs with stubs for
the Fabric globals (notebookutils, spark, the parameters cell and the setup cell) and a fake Fabric REST API; no Spark,
no network."""

import io
import json
import time
import urllib.error
import urllib.request
from datetime import date, datetime
from pathlib import Path

import pytest

MAIN = Path(__file__).resolve().parents[3] / "src" / "fabric" / "nb_run_agent" / "main.py"


class Exit(Exception):
    pass


class Stubs:
    def __init__(self):
        self.secrets, self.tokens, self.exit_value = [], [], None
        outer = self

        class Credentials:
            @staticmethod
            def getSecret(vault, name):
                outer.secrets.append((vault, name))
                return "k-secret"

            @staticmethod
            def getToken(audience):
                outer.tokens.append(audience)
                return "fabric-token"

        class Notebook:
            @staticmethod
            def exit(value):
                outer.exit_value = value
                raise Exit(value)

        class Utils:
            credentials, notebook = Credentials, Notebook

        self.notebookutils = Utils


class Spark:
    def __init__(self):
        self.queries = []

    def sql(self, query):
        self.queries.append(query)
        assert "silver_readings" in query or "gold_energy_balance" in query
        value = datetime(2026, 11, 6, 7, 45) if "silver_readings" in query else date(2026, 12, 2)

        class Result:
            @staticmethod
            def collect():
                return [{"t": value, "d": value}]

        return Result()


class Fabric:
    """Fake Fabric REST API (T-99): get lakehouse, refreshMetadata (200 or 202 + operation), operation state and result."""

    TABLES = [{"tableName": "gold_energy_balance", "status": "Success", "lastSuccessfulSyncDateTime": "2026-12-02T03:00:00Z"},
              {"tableName": "silver_customers", "status": "NotRun", "lastSuccessfulSyncDateTime": "2026-12-01T03:00:00Z"},
              {"tableName": "bronze_raw", "status": "Success", "lastSuccessfulSyncDateTime": "2026-12-02T03:00:00Z"}]

    def __init__(self):
        self.mode, self.polls_before_done, self.polls = "sync", 1, 0
        self.tables = [dict(t) for t in self.TABLES]

    def answer(self, method, url):
        """(status, headers, body)"""
        if method == "GET" and url.endswith("/workspaces/ws-1/lakehouses/lh-1"):
            return 200, {}, {"id": "lh-1", "properties": {"sqlEndpointProperties": {"id": "sql-1", "provisioningStatus": "Success"}}}
        if method == "POST" and url.endswith("/workspaces/ws-1/sqlEndpoints/sql-1/refreshMetadata"):
            if self.mode == "error":
                return 500, {}, {"errorCode": "InternalError", "message": "boom"}
            if self.mode == "busy-then-sync":
                self.mode = "sync"
                return 400, {"Retry-After": "2"}, {"errorCode": "LockConflict", "message": "busy"}
            if self.mode in ("lro", "lro-failed", "never"):
                return 202, {"Location": "https://api.fabric.microsoft.com/v1/operations/op-1", "x-ms-operation-id": "op-1",
                             "Retry-After": "3"}, None
            return 200, {}, {"value": self.tables}
        if method == "GET" and url.endswith("/operations/op-1"):
            self.polls += 1
            if self.mode == "never" or self.polls < self.polls_before_done:
                return 200, {"Retry-After": "3"}, {"status": "Running"}
            return 200, {}, {"status": "Failed" if self.mode == "lro-failed" else "Succeeded",
                             "error": {"errorCode": "SqlSyncFailed"} if self.mode == "lro-failed" else None}
        if method == "GET" and url.endswith("/operations/op-1/result"):
            return 200, {}, {"value": self.tables}
        raise AssertionError(f"unexpected Fabric call {method} {url}")


class Response(io.BytesIO):
    def __init__(self, status, body, headers=None):
        super().__init__(json.dumps(body).encode() if body is not None else b"")
        self.status, self.headers = status, headers or {}

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False


@pytest.fixture
def run(monkeypatch, tmp_path):
    sent, log, sleeps = [], [], []
    fabric = Fabric()

    def urlopen(request, timeout):
        url, method = request.full_url, request.get_method()
        log.append(f"{method} {url}")
        if url.startswith("https://api.fabric.microsoft.com/"):
            assert request.headers.get("Authorization") == "Bearer fabric-token"
            status, headers, body = fabric.answer(method, url)
            if status >= 400:
                raise urllib.error.HTTPError(url, status, "error", headers, io.BytesIO(json.dumps(body).encode()))
            return Response(status, body, headers)
        body = json.loads(request.data)
        sent.append({"url": url, "key": request.headers.get("X-functions-key"), "body": body})
        status = 500 if body.get("agent") == "A-05" and body.get("trigger") == "daily" and FAIL_A05 else 200
        answer = {"launchId": f"L-{len(sent)}", "status": "done", "counts": {"registered": 0}}
        if body.get("agent") == "A-01":
            answer["record"] = {"goldDate": RUNNER_GOLD_DATE, "assets": 3}
        if status >= 400:
            raise urllib.error.HTTPError(request.full_url, status, "error", {}, io.BytesIO(b'{"error":"launch failed"}'))
        return Response(status, answer)

    monkeypatch.setattr(urllib.request, "urlopen", urlopen)
    clock = [1000.0]
    monkeypatch.setattr(time, "monotonic", lambda: clock[0])

    def sleep(seconds):
        sleeps.append(seconds)
        clock[0] += seconds

    monkeypatch.setattr(time, "sleep", sleep)

    def execute(**parameters):
        sent.clear()
        log.clear()
        sleeps.clear()
        stubs = Stubs()
        scope = {"agent": "A-02", "trigger": "manual", "target": "{}", "correlation_id": "", "data_time": "", "route": "runs",
                 "rule": "", "agents": "", "RUNNER_HOST": "func-x.azurewebsites.net", "VAULT_URI": "https://kv-x.vault.azure.net/",
                 "KEY_NAME": "agentrun-fabric-key", "WORKSPACE_ID": "ws-1", "LAKEHOUSE_ID": "lh-1", "RUNS_DIR": str(tmp_path),
                 "notebookutils": stubs.notebookutils, "spark": Spark(), "__name__": "__main__"}
        scope.update(parameters)
        stubs.log, stubs.sleeps, stubs.fabric = log, sleeps, fabric
        try:
            exec(compile(MAIN.read_text(encoding="utf-8"), str(MAIN), "exec"), scope)
        except Exit:
            pass
        record_path = tmp_path / f"{scope['correlation_id']}.json"
        record = json.loads(record_path.read_text(encoding="utf-8")) if record_path.exists() else None
        return list(sent), record, stubs

    execute.fabric = fabric
    return execute


FAIL_A05 = False
RUNNER_GOLD_DATE = "2026-12-02"


def test_alert_route_sends_one_c3_launch_with_the_key_from_key_vault(run):
    sent, record, stubs = run(agent="A-04", trigger="alert", target='{"assetId":"TR-01"}', correlation_id="AQ-01-TR-01-202611060915",
                              data_time="2026-11-06T09:15:00Z")
    assert [s["url"] for s in sent] == ["https://func-x.azurewebsites.net/api/runs"]
    assert sent[0]["body"] == {"agent": "A-04", "trigger": "alert", "target": {"assetId": "TR-01"},
                               "correlationId": "AQ-01-TR-01-202611060915", "dataTime": "2026-11-06T09:15:00Z"}
    assert sent[0]["key"] == "k-secret" and stubs.secrets == [("https://kv-x.vault.azure.net/", "agentrun-fabric-key")]
    assert record["status"] == 200 and record["response"]["status"] == "done"
    assert "k-secret" not in json.dumps(record)


def test_daily_route_launches_each_agent_with_the_data_clock_of_silver(run):
    sent, record, _ = run(route="daily", agents="A-01", correlation_id="daily-run-1")
    assert [s["body"] for s in sent] == [{"agent": "A-01", "trigger": "daily", "target": {}, "correlationId": "daily-run-1:A-01",
                                          "dataTime": "2026-11-06T08:00:00Z"}]
    sent2, record2, _ = run(route="daily", correlation_id="daily-run-2", data_time="2026-11-06T16:30:00Z")
    assert [s["body"]["agent"] for s in sent2] == ["A-01", "A-02", "A-03", "A-05"]
    assert len(record2["calls"]) == 4 and record2["dataTime"] == "2026-11-06T16:30:00Z"


def test_window_route_asks_the_runner_to_read_the_meters(run):
    sent, record, _ = run(route="window", agent="A-03", trigger="alert", rule="AQ-03", correlation_id="AQ-03-202611061000",
                          data_time="2026-11-06T09:30:00Z")
    assert sent[0]["url"].endswith("/api/runs/window")
    assert sent[0]["body"] == {"agent": "A-03", "rule": "AQ-03", "correlationId": "AQ-03-202611061000", "dataTime": "2026-11-06T09:30:00Z"}


@pytest.mark.parametrize("parameters", [{"correlation_id": ""}, {"correlation_id": "bad id"}, {"correlation_id": "c", "route": "x"},
                                        {"correlation_id": "c", "route": "daily", "agents": "A-04"}])
def test_bad_parameters_send_nothing(run, parameters):
    with pytest.raises(ValueError):
        run(**parameters)


def test_a_server_error_fails_the_notebook_after_recording(run, tmp_path):
    global FAIL_A05
    FAIL_A05 = True
    try:
        with pytest.raises(RuntimeError, match="HTTP 500"):
            run(route="daily", correlation_id="daily-fail", data_time="2026-11-06T16:30:00Z")
        record = json.loads((tmp_path / "daily-fail.json").read_text(encoding="utf-8"))
        assert [c["status"] for c in record["calls"]] == [200, 200, 200, 500]
    finally:
        FAIL_A05 = False


# ---- T-99: metadata synchronization of the SQL analytics endpoint before the daily launches ----------------------------
def test_daily_route_synchronizes_the_sql_endpoint_before_the_first_launch(run):
    sent, record, stubs = run(route="daily", agents="A-01", correlation_id="daily-sync", data_time="2026-12-03T00:00:00Z")
    fabric_calls = [i for i, line in enumerate(stubs.log) if "api.fabric.microsoft.com" in line]
    runner_calls = [i for i, line in enumerate(stubs.log) if "func-x.azurewebsites.net" in line]
    assert stubs.log[fabric_calls[0]].endswith("/workspaces/ws-1/lakehouses/lh-1")
    assert any(line == "POST https://api.fabric.microsoft.com/v1/workspaces/ws-1/sqlEndpoints/sql-1/refreshMetadata" for line in stubs.log)
    assert max(fabric_calls) < min(runner_calls), stubs.log
    assert stubs.tokens == ["pbi"] and len(sent) == 1
    sync = record["sqlEndpointSync"]
    assert sync["status"] == "ok" and sync["sqlEndpointId"] == "sql-1" and sync["tables"] == {"Success": 2, "NotRun": 1}
    assert sync["failed"] == [] and sync["goldEnergyBalance"] == {"status": "Success", "lastSuccessfulSyncDateTime": "2026-12-02T03:00:00Z"}
    assert isinstance(sync["seconds"], float)
    assert record["lakehouseGoldDate"] == "2026-12-02"
    assert record["goldCheck"] == {"lakehouse": "2026-12-02", "runner": "2026-12-02", "match": True}
    assert "fabric-token" not in json.dumps(record) and "k-secret" not in json.dumps(record)


def test_the_lakehouse_gold_day_is_bounded_by_the_data_day_the_runner_reads(run):
    spark = Spark()
    _, record, _ = run(route="daily", agents="A-01", correlation_id="daily-day", data_time="2026-12-03T00:15:00Z", spark=spark)
    assert any("gold_energy_balance" in q and "DATE'2026-12-02'" in q for q in spark.queries), spark.queries
    assert record["lakehouseGoldDate"] == "2026-12-02"


def test_a_stale_endpoint_shows_in_the_gold_check(run, monkeypatch):
    monkeypatch.setitem(globals(), "RUNNER_GOLD_DATE", "2026-11-30")
    _, record, _ = run(route="daily", agents="A-01", correlation_id="daily-stale", data_time="2026-12-03T00:00:00Z")
    assert record["goldCheck"] == {"lakehouse": "2026-12-02", "runner": "2026-11-30", "match": False}


def test_a_long_running_refresh_is_followed_to_its_result(run):
    run.fabric.mode, run.fabric.polls_before_done = "lro", 3
    _, record, stubs = run(route="daily", agents="A-01", correlation_id="daily-lro", data_time="2026-12-03T00:00:00Z")
    assert record["sqlEndpointSync"]["status"] == "ok" and record["sqlEndpointSync"]["tables"]["Success"] == 2
    assert any(line.endswith("/operations/op-1/result") for line in stubs.log)
    assert stubs.sleeps == [3, 3, 3] and record["sqlEndpointSync"]["seconds"] == 9.0


def test_a_busy_endpoint_is_tried_again(run):
    run.fabric.mode = "busy-then-sync"
    _, record, stubs = run(route="daily", agents="A-01", correlation_id="daily-busy", data_time="2026-12-03T00:00:00Z")
    assert record["sqlEndpointSync"]["status"] == "ok" and stubs.sleeps == [2]


def test_failed_tables_are_recorded_as_partial(run):
    run.fabric.tables[0] = {"tableName": "gold_energy_balance", "status": "Failure", "lastSuccessfulSyncDateTime": "2026-11-30T03:00:00Z",
                            "error": {"errorCode": "DeltaTableNotFound", "message": "Delta table not found"}}
    _, record, _ = run(route="daily", agents="A-01", correlation_id="daily-partial", data_time="2026-12-03T00:00:00Z")
    sync = record["sqlEndpointSync"]
    assert sync["status"] == "partial" and sync["tables"] == {"Failure": 1, "NotRun": 1, "Success": 1}
    assert sync["failed"] == [{"table": "gold_energy_balance", "errorCode": "DeltaTableNotFound", "message": "Delta table not found"}]


@pytest.mark.parametrize("mode, reason", [("error", "HTTP 500 InternalError boom"), ("lro-failed", "SqlSyncFailed"),
                                          ("never", "did not finish within 300 s")])
def test_a_failed_synchronization_still_launches_and_is_recorded(run, mode, reason):
    run.fabric.mode = mode
    sent, record, stubs = run(route="daily", correlation_id=f"daily-{mode}", data_time="2026-12-03T00:00:00Z")
    assert [s["body"]["agent"] for s in sent] == ["A-01", "A-02", "A-03", "A-05"]
    assert record["status"] == 200 and stubs.exit_value is not None
    sync = record["sqlEndpointSync"]
    assert sync["status"] == "failed" and reason in sync["error"], sync
    assert record["lakehouseGoldDate"] == "2026-12-02" and record["goldCheck"]["runner"] == "2026-12-02"
    if mode == "never":
        assert sync["seconds"] <= 300


def test_missing_ids_in_the_setup_cell_are_recorded_and_the_launches_run(run):
    sent, record, stubs = run(route="daily", agents="A-01", correlation_id="daily-noids", data_time="2026-12-03T00:00:00Z",
                              WORKSPACE_ID="", LAKEHOUSE_ID="")
    assert len(sent) == 1 and not any("api.fabric.microsoft.com" in line for line in stubs.log)
    assert record["sqlEndpointSync"]["status"] == "failed" and "WORKSPACE_ID" in record["sqlEndpointSync"]["error"]


def test_other_routes_do_not_synchronize(run):
    _, record, stubs = run(agent="A-04", trigger="alert", target='{"assetId":"TR-01"}', correlation_id="AQ-01-x",
                           data_time="2026-11-06T09:15:00Z")
    assert not any("api.fabric.microsoft.com" in line for line in stubs.log) and stubs.tokens == []
    assert "sqlEndpointSync" not in record and "goldCheck" not in record
