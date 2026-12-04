# nb_run_agent (04 D-33; T-30, T-20): start launches of the agent runner from Fabric.
# Path: this notebook -> managed private endpoint mpe-func-agentrun -> the runner (public access disabled).
# The function key is read from Key Vault through mpe-kv-ama17 as the user who runs the notebook (for a pipeline run,
# the pipeline's last modified user) and is never written.
# Parameters (the parameters cell; pl_trigger_agent and pl_daily pass them):
#   route           runs (one C3 launch, POST /api/runs), daily (one C3 launch per agent of `agents`, trigger=daily,
#                   correlationId "<correlation_id>:<agent>"), window (POST /api/runs/window: the runner reads the
#                   meters of the rule; AQ-03)
#   agent, trigger, target (JSON object of IDs), rule (window only), agents (daily only, comma separated)
#   correlation_id  required; the Activator passes the alert key, so the same alert runs once
#   data_time       ISO 8601 UTC, the data clock; empty: now, or for daily the end of the latest interval in silver_readings
# Constants RUNNER_HOST, VAULT_URI, KEY_NAME, WORKSPACE_ID, LAKEHOUSE_ID come from the setup cell written by
# 3e-fabric-run-agent.ps1 (names and IDs only).
# Every request and answer (never the key or a token) goes to Files/runs/<correlation_id>.json in lh_ama17.
# Route daily (T-99): before the first POST, the metadata of the SQL analytics endpoint of lh_ama17 is synchronized
# (Fabric REST refreshMetadata, as the user who runs the notebook), because the runner reads Gold through that endpoint
# and it lagged behind nb_gold (T-95: the A-01 runs read 11-15 and 11-30 while Gold had 12-02). The record gets the
# result of the synchronization (sqlEndpointSync) and the latest Gold day that Spark sees (lakehouseGoldDate), next to
# the day A-01 read (goldCheck).
import json
import os
import re
import time
import urllib.error
import urllib.request
from datetime import date, datetime, timedelta, timezone

RUNS_DIR = globals().get("RUNS_DIR", "/lakehouse/default/Files/runs")
DAILY_AGENTS = ("A-01", "A-02", "A-03", "A-05")
FABRIC_API = "https://api.fabric.microsoft.com/v1"
# Upper bound of the wait for refreshMetadata. pl_daily gives run_agents 30 min and the launches need most of it.
SYNC_TIMEOUT_SECONDS = globals().get("SYNC_TIMEOUT_SECONDS", 300)


def _iso(t):
    return t.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def daily_data_time():
    """End of the latest 15-minute interval in Silver: the daily run looks at the complete days before it."""
    latest = spark.sql("SELECT MAX(intervalStart) AS t FROM silver_readings").collect()[0]["t"]
    if latest is None:
        raise RuntimeError("silver_readings is empty")
    return _iso(latest.replace(tzinfo=timezone.utc) + timedelta(minutes=15))


def plan_requests(route, agent, trigger, target, rule, agents, correlation_id, data_time):
    """(path, body) pairs to send, in order."""
    if not re.fullmatch(r"[A-Za-z0-9._:-]{1,100}", correlation_id or ""):
        raise ValueError("correlation_id is required (letters, digits and ._:- only, at most 100)")
    if route == "runs":
        return [("runs", {"agent": agent, "trigger": trigger, "target": json.loads(target or "{}"),
                          "correlationId": correlation_id, "dataTime": data_time})]
    if route == "daily":
        chosen = [a.strip() for a in (agents or ",".join(DAILY_AGENTS)).split(",") if a.strip()]
        if not chosen or set(chosen) - set(DAILY_AGENTS):
            raise ValueError(f"agents must be a subset of {DAILY_AGENTS}")
        return [("runs", {"agent": a, "trigger": "daily", "target": {}, "correlationId": f"{correlation_id}:{a}",
                          "dataTime": data_time}) for a in chosen]
    if route == "window":
        return [("runs/window", {"agent": agent, "rule": rule, "correlationId": correlation_id, "dataTime": data_time})]
    raise ValueError("route must be runs, daily or window")


def post(path, body, key):
    request = urllib.request.Request(f"https://{RUNNER_HOST}/api/{path}", data=json.dumps(body).encode(), method="POST",
                                     headers={"Content-Type": "application/json", "x-functions-key": key})
    started = time.monotonic()
    try:
        with urllib.request.urlopen(request, timeout=600) as response:
            status, text = response.status, response.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as error:
        status, text = error.code, error.read().decode("utf-8", "replace")
    try:
        payload = json.loads(text)
    except json.JSONDecodeError:
        payload = {"raw": text[:2000]}
    return {"path": path, "request": body, "status": status, "seconds": round(time.monotonic() - started, 3),
            "at": datetime.now(timezone.utc).isoformat(), "response": payload}


def fabric_request(method, url, token, body=None):
    """(status, headers, parsed body) of one Fabric REST call; HTTP errors are answers, not exceptions."""
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(url, data=data, method=method,
                                     headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            status, headers, text = response.status, dict(response.headers or {}), response.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as error:
        status, headers, text = error.code, dict(error.headers or {}), error.read().decode("utf-8", "replace")
    try:
        payload = json.loads(text) if text else {}
    except json.JSONDecodeError:
        payload = {"raw": text[:500]}
    return status, {k.lower(): v for k, v in headers.items()}, payload


def _wait(headers, deadline, default=5):
    seconds = max(1, min(30, int(headers.get("retry-after") or default)))
    if time.monotonic() + seconds > deadline:
        raise TimeoutError(f"refreshMetadata did not finish within {SYNC_TIMEOUT_SECONDS} s")
    time.sleep(seconds)


def _error_text(status, payload):
    return f"HTTP {status} {payload.get('errorCode', '')} {payload.get('message', payload.get('raw', ''))}".strip()[:500]


def summarize_sync(tables):
    """Counts per status (Success / Failure / NotRun), the failed tables and the state of gold_energy_balance."""
    counts, failed, gold = {}, [], None
    for t in tables:
        counts[t.get("status", "Unknown")] = counts.get(t.get("status", "Unknown"), 0) + 1
        if t.get("status") == "Failure":
            error = t.get("error") or {}
            failed.append({"table": t.get("tableName"), "errorCode": error.get("errorCode"), "message": (error.get("message") or "")[:300]})
        if (t.get("tableName") or "").split(".")[-1] == "gold_energy_balance":
            gold = {k: t.get(k) for k in ("status", "lastSuccessfulSyncDateTime")}
    return {"tables": counts, "failed": failed, "goldEnergyBalance": gold}


def sync_sql_endpoint():
    """refreshMetadata of the SQL analytics endpoint of the default lakehouse; waits at most SYNC_TIMEOUT_SECONDS.
    Never raises: the outcome (ok / partial / failed) goes to the record."""
    started = time.monotonic()
    deadline = started + SYNC_TIMEOUT_SECONDS
    result = {"status": "failed"}
    try:
        workspace, lakehouse = globals().get("WORKSPACE_ID"), globals().get("LAKEHOUSE_ID")
        if not workspace or not lakehouse:
            raise RuntimeError("WORKSPACE_ID / LAKEHOUSE_ID are not set (run 3e-fabric-run-agent.ps1 to update the notebook)")
        token = notebookutils.credentials.getToken("pbi")
        status, _, item = fabric_request("GET", f"{FABRIC_API}/workspaces/{workspace}/lakehouses/{lakehouse}", token)
        if status != 200:
            raise RuntimeError(f"get lakehouse: {_error_text(status, item)}")
        endpoint = ((item.get("properties") or {}).get("sqlEndpointProperties") or {}).get("id")
        if not endpoint:
            raise RuntimeError("the lakehouse has no SQL analytics endpoint ID")
        result["sqlEndpointId"] = endpoint
        url = f"{FABRIC_API}/workspaces/{workspace}/sqlEndpoints/{endpoint}/refreshMetadata"
        body = {"timeout": {"timeUnit": "Seconds", "value": SYNC_TIMEOUT_SECONDS}}
        while True:
            status, headers, payload = fabric_request("POST", url, token, body)
            # 429 and a busy endpoint (LockConflict) are worth another try within the limit.
            if status == 429 or (status >= 400 and (payload.get("isRetriable") or payload.get("errorCode") == "LockConflict")):
                _wait(headers, deadline)
                continue
            break
        if status == 202:
            operation = headers.get("x-ms-operation-id")
            state_url = f"{FABRIC_API}/operations/{operation}" if operation else headers.get("location")
            if not state_url:
                raise RuntimeError("refreshMetadata answered 202 without Location or x-ms-operation-id")
            while True:
                _wait(headers, deadline)
                status, headers, state = fabric_request("GET", state_url, token)
                if status == 200 and state.get("status") in ("Succeeded", "Failed"):
                    break
            if state["status"] == "Failed":
                raise RuntimeError(f"refreshMetadata failed: {json.dumps(state.get('error'))[:500]}")
            status, _, payload = fabric_request("GET", f"{state_url.rstrip('/')}/result", token)
        if status != 200:
            raise RuntimeError(f"refreshMetadata: {_error_text(status, payload)}")
        result.update(summarize_sync(payload.get("value") or []))
        result["status"] = "partial" if result["failed"] else "ok"
    except Exception as error:  # the daily run goes on without the synchronization (see main)
        result["error"] = f"{type(error).__name__}: {error}"[:500]
    result["seconds"] = round(time.monotonic() - started, 3)
    return result


def lakehouse_gold_date(data_time):
    """Latest gold_energy_balance day that Spark (the Delta table itself) sees on or before the data day the runner
    reads (the complete day before the data time; prefilter.py)."""
    try:
        day = (datetime.fromisoformat(data_time.replace("Z", "+00:00")).date() - timedelta(days=1)).isoformat()
        latest = spark.sql(f"SELECT MAX(`date`) AS d FROM gold_energy_balance WHERE `date` <= DATE'{day}'").collect()[0]["d"]
        return latest.isoformat() if isinstance(latest, date) else latest
    except Exception as error:
        return {"error": f"{type(error).__name__}: {error}"[:300]}


def gold_check(lakehouse_date, calls):
    """The Gold day A-01 read through the SQL analytics endpoint against the one Spark sees."""
    runner = next((c["response"].get("record", {}).get("goldDate") for c in calls
                   if c["request"].get("agent") == "A-01" and isinstance(c["response"].get("record"), dict)), None)
    return {"lakehouse": lakehouse_date, "runner": runner,
            "match": None if runner is None or not isinstance(lakehouse_date, str) else runner == lakehouse_date}


def main():
    when = data_time or (daily_data_time() if route == "daily" else _iso(datetime.now(timezone.utc)))
    requests = plan_requests(route, agent, trigger, target, rule, agents, correlation_id, when)
    sync, gold_date = None, None
    if route == "daily":
        # T-99: synchronize the SQL analytics endpoint before the runner reads Gold through it. A failed or slow
        # synchronization does not stop the launches: the daily run (A-01 reconciliation, A-02/A-03/A-05) must still
        # happen, and at worst reads the previous Gold day as before; the record shows it (sqlEndpointSync, goldCheck)
        # so the run can be repeated once the endpoint has caught up.
        sync = sync_sql_endpoint()
        gold_date = lakehouse_gold_date(when)
        print(json.dumps({"sqlEndpointSync": {k: sync.get(k) for k in ("status", "seconds", "tables", "error") if k in sync},
                          "lakehouseGoldDate": gold_date}))
    key = notebookutils.credentials.getSecret(VAULT_URI, KEY_NAME)
    calls = [post(path, body, key) for path, body in requests]
    record = {"route": route, "correlationId": correlation_id, "dataTime": when, "calls": calls,
              # the single-call shape of T-30 (3e-fabric-run-agent.ps1 -Verify reads it)
              "request": calls[0]["request"], "status": max(c["status"] for c in calls), "response": calls[0]["response"],
              "seconds": round(sum(c["seconds"] for c in calls), 3)}
    if route == "daily":
        record.update({"sqlEndpointSync": sync, "lakehouseGoldDate": gold_date, "goldCheck": gold_check(gold_date, calls)})
    os.makedirs(RUNS_DIR, exist_ok=True)
    with open(f"{RUNS_DIR}/{correlation_id}.json", "w", encoding="utf-8") as f:
        json.dump(record, f, ensure_ascii=False)
    print(json.dumps({"route": route, "calls": [{k: c[k] for k in ("path", "status", "seconds")} for c in calls]}))
    if record["status"] >= 500:
        raise RuntimeError(f"the runner answered HTTP {record['status']}")
    notebookutils.notebook.exit(json.dumps({"status": record["status"], "launchIds": [c["response"].get("launchId") for c in calls]}))


main()
