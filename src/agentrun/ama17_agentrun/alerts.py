"""Window launches (T-20; 04 D-66 (f)①, design doc 7.4.6): a rule over many meters fires once per time window, and the
runner reads the targets itself instead of receiving one Activator invocation per meter.

POST /runs/window  {"agent": "A-03", "rule": "AQ-03", "correlationId", "dataTime"}
  AQ-03 (low credit): the prepaid meters whose latest balance in the Eventhouse is at the threshold or below
  (KQL function LowCreditNow in kqldb_ama17), lowest balance first, at most MAX_WINDOW_TARGETS. Gold is computed once a
  day, so for these meters the balance and the days it lasts come from the Eventhouse (FreshPrepaidReader); everything
  else (protection flag, consent, notices) still comes from Gold. Each meter is one C3 launch (trigger=alert,
  correlationId "<correlationId>:<meterId>"), so the common rules, the limits per agent, data day and hour, the
  duplicate check and the guardrails apply as for any alert.
"""

import copy
import json
import logging
import urllib.request
from datetime import datetime, timezone
from typing import Literal, Protocol

from pydantic import BaseModel, ConfigDict, Field, ValidationError, field_validator

from .http import _errors, handle_run
from .resilience import CircuitBreaker, retry
from .runner import Runner

LOW_CREDIT_THRESHOLD = 100.0  # INR; spec AQ-03 (design doc 7.4.3)
MAX_WINDOW_TARGETS = 10  # meters per window; the rest waits for the next window or the daily run (counted in the answer)
KUSTO_SCOPE = "https://kusto.kusto.windows.net/.default"
log = logging.getLogger("ama17.agentrun")


class WindowRequest(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    agent: Literal["A-03"]
    rule: Literal["AQ-03"]
    correlationId: str = Field(pattern=r"^[A-Za-z0-9._:-]{1,100}$")  # room for ":<meterId>" within the C3 limit of 128
    dataTime: datetime

    @field_validator("dataTime")
    @classmethod
    def _utc(cls, value: datetime) -> datetime:
        if value.tzinfo is None:
            raise ValueError("must carry a time zone (UTC)")
        return value.astimezone(timezone.utc)


class LowCreditSource(Protocol):
    def low_credit(self, threshold: float) -> list[dict]: ...  # {meterId, balance, balanceAt}


class EventhouseLowCredit:
    """KQL function LowCreditNow(threshold) in the Eventhouse (Kusto REST, managed identity; read-only)."""

    def __init__(self, uri: str, database: str, credential, timeout: int = 60):
        self.uri, self.database, self.credential, self.timeout = uri.rstrip("/"), database, credential, timeout
        self.breaker = CircuitBreaker("eventhouse-alerts")

    def low_credit(self, threshold: float) -> list[dict]:
        if not self.uri:
            raise RuntimeError("AMA17_EVENTHOUSE_URI is not set")
        body = {"db": self.database, "csl": "declare query_parameters(threshold:real);\nLowCreditNow(threshold) | take 1000",
                "properties": json.dumps({"Parameters": {"threshold": f"real({float(threshold)})"}})}

        def run() -> list[dict]:
            request = urllib.request.Request(f"{self.uri}/v1/rest/query", data=json.dumps(body).encode("utf-8"), method="POST",
                                             headers={"Authorization": "Bearer " + self.credential.get_token(KUSTO_SCOPE).token,
                                                      "Content-Type": "application/json"})
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                table = json.loads(response.read())["Tables"][0]
            names = [c["ColumnName"] for c in table["Columns"]]
            return [dict(zip(names, row)) for row in table["Rows"]]

        return retry(run, attempts=3, base_delay=1.0, breaker=self.breaker)


class FreshPrepaidReader:
    """A GoldReader whose prepaid rows carry the latest balance of the given meters (days left recomputed with Gold's
    daily cost). Every other method is Gold's."""

    def __init__(self, reader, latest: dict[str, dict]):
        self._reader, self._latest = reader, latest

    def __getattr__(self, name):
        return getattr(self._reader, name)

    def prepaid_status(self) -> list[dict]:
        rows = []
        for row in self._reader.prepaid_status():
            fresh = self._latest.get(row.get("meterId"))
            if fresh is not None:
                row = dict(row, balance=float(fresh["balance"]), balanceAt=fresh.get("balanceAt"))
                cost = row.get("dailyCost")
                row["daysLeft"] = row["balance"] / cost if cost else row.get("daysLeft")
            rows.append(row)
        return rows


def handle_window(body: bytes, runner: Runner, source: LowCreditSource) -> tuple[int, dict]:
    try:
        request = WindowRequest.model_validate_json(body or b"{}")
    except ValidationError as error:
        return 400, {"error": "invalid request", "details": _errors(error)}
    try:
        rows = source.low_credit(LOW_CREDIT_THRESHOLD)
    except Exception:  # noqa: BLE001 - details go to the log, not to the caller
        log.exception("window %s: cannot read the targets", request.correlationId)
        return 500, {"error": "cannot read the targets"}
    rows = sorted((r for r in rows if r.get("meterId") and r.get("balance") is not None), key=lambda r: (float(r["balance"]), r["meterId"]))
    targets, skipped = rows[:MAX_WINDOW_TARGETS], max(0, len(rows) - MAX_WINDOW_TARGETS)
    window = copy.copy(runner)
    window.reader = FreshPrepaidReader(runner.reader, {r["meterId"]: r for r in targets})
    launches = {}
    for r in targets:
        launch = {"agent": request.agent, "trigger": "alert", "target": {"meterId": r["meterId"]},
                  "correlationId": f"{request.correlationId}:{r['meterId']}", "dataTime": request.dataTime.isoformat()}
        status, payload = handle_run(json.dumps(launch).encode("utf-8"), window)
        launches[r["meterId"]] = {"httpStatus": status, **payload}
    worst = max((v["httpStatus"] for v in launches.values()), default=200)
    return (200 if worst < 500 else 500), {"rule": request.rule, "correlationId": request.correlationId,
                                           "threshold": LOW_CREDIT_THRESHOLD, "meters": len(rows),
                                           "skippedOverWindowLimit": skipped, "launches": launches}
