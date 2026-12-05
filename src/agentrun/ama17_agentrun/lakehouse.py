"""Read-only access to the Lakehouse lh_ama17 through its SQL analytics endpoint (TDS 1433, Entra ID token of the managed
identity; 04 D-51 (d)) and to the Eventhouse (Kusto REST) for near-real-time outage events. Implements GoldReader (the
runner) and ToolReader (the tools). Every query is parameterised and selects named columns only.

Driver: mssql-python (no ODBC driver needed); if it cannot load, pyodbc with ODBC Driver 18 (preinstalled on the Azure
Functions Python images). Which one runs on Flex Consumption is checked at deployment (T-28)."""

import json
import struct
import threading
import time as clock
import urllib.request
from datetime import date, datetime, timezone

from .ports import Catalog, MeterInfo
from .resilience import CircuitBreaker, retry

SQL_SCOPE = "https://database.windows.net/.default"
KUSTO_SCOPE = "https://kusto.kusto.windows.net/.default"
SQL_COPT_SS_ACCESS_TOKEN = 1256
CATALOG_SECONDS = 600
CONNECTION_SECONDS = 2700


def _token_struct(token: str) -> bytes:
    raw = token.encode("utf-16le")
    return struct.pack(f"<I{len(raw)}s", len(raw), raw)


def _aware(value):
    if isinstance(value, datetime) and value.tzinfo is None:
        return value.replace(tzinfo=timezone.utc)
    return value


class SqlLakehouse:
    def __init__(self, endpoint: str, database: str, credential, kusto_uri: str = "", kusto_database: str = "",
                 timeout: int = 60):
        self.endpoint, self.database, self.credential, self.timeout = endpoint, database, credential, timeout
        self.kusto_uri, self.kusto_database = kusto_uri.rstrip("/"), kusto_database
        self.breaker = CircuitBreaker("lakehouse-sql")
        self.kusto_breaker = CircuitBreaker("eventhouse")
        self._catalog: tuple[float, Catalog] | None = None
        self._lock = threading.Lock()
        self._local = threading.local()

    # ---- plumbing ---------------------------------------------------------------------------------------------------
    def _connect(self):
        token = _token_struct(self.credential.get_token(SQL_SCOPE).token)
        try:
            import mssql_python

            return mssql_python.connect(f"Server={self.endpoint},1433;Database={self.database};Encrypt=yes;",
                                        attrs_before={SQL_COPT_SS_ACCESS_TOKEN: token}, timeout=self.timeout)
        except ImportError:
            import pyodbc

            return pyodbc.connect(f"Driver={{ODBC Driver 18 for SQL Server}};Server={self.endpoint},1433;"
                                  f"Database={self.database};Encrypt=yes;", attrs_before={SQL_COPT_SS_ACCESS_TOKEN: token},
                                  timeout=self.timeout)

    def query(self, sql: str, *params) -> list[dict]:
        def run() -> list[dict]:
            connection = self._connection()
            try:
                cursor = connection.cursor()
                cursor.execute(sql, params) if params else cursor.execute(sql)
                names = [c[0] for c in cursor.description]
                return [{n: _aware(v) for n, v in zip(names, row)} for row in cursor.fetchall()]
            except Exception:
                self._drop()  # a broken connection is not reused; the retry opens a new one
                raise

        return retry(run, attempts=3, base_delay=1.0, breaker=self.breaker)

    def _connection(self):
        """One connection per thread, reused for CONNECTION_SECONDS (inside the token lifetime)."""
        cached = getattr(self._local, "connection", None)
        if cached and clock.monotonic() - cached[0] < CONNECTION_SECONDS:
            return cached[1]
        self._drop()
        connection = self._connect()
        self._local.connection = (clock.monotonic(), connection)
        return connection

    def _drop(self) -> None:
        cached = getattr(self._local, "connection", None)
        self._local.connection = None
        if cached:
            try:
                cached[1].close()
            except Exception:  # noqa: BLE001 - already broken
                pass

    # ---- GoldReader ---------------------------------------------------------------------------------------------------
    def catalog(self) -> Catalog:
        with self._lock:
            if self._catalog and clock.monotonic() - self._catalog[0] < CATALOG_SECONDS:
                return self._catalog[1]
        rows = self.query("SELECT meterId, customerId, transformerId, feederId FROM silver_customers")
        catalog = Catalog({r["meterId"]: MeterInfo(r["meterId"], r["customerId"], r["transformerId"], r["feederId"]) for r in rows})
        with self._lock:
            self._catalog = (clock.monotonic(), catalog)
        return catalog

    def _latest(self, table: str, day: date) -> date | None:
        rows = self.query(f"SELECT MAX([date]) AS d FROM {table} WHERE [date] <= ?", day)
        return rows[0]["d"] if rows else None

    def energy_balance(self, day: date) -> list[dict]:
        latest = self._latest("gold_energy_balance", day)
        return self.query("SELECT assetId, assetType, [date], suppliedKWh, meteredKWh, lossKWh, lossRate, thresholdExceeded, "
                          "baselineLossRate, deteriorationPoints, deteriorated, meters FROM gold_energy_balance WHERE [date] = ?",
                          latest) if latest else []

    def theft_features(self, day: date) -> list[dict]:
        latest = self._latest("gold_theft_features", day)
        return self.query("SELECT meterId, transformerId, [date], tamperEvents, consumptionRatio, peerRatio, zoneLossRate, score "
                          "FROM gold_theft_features WHERE [date] = ?", latest) if latest else []

    def _with_consent(self, rows: list[dict]) -> list[dict]:
        for r in rows:
            r["consent"] = json.loads(r.pop("consentJson") or "[]")
        return rows

    def prepaid_status(self) -> list[dict]:
        return self._with_consent(self.query(
            "SELECT customerId, meterId, vulnerableFlag, consentJson, lastNoticeAt, preferredLanguage, timeZone, balance, "
            "balanceAt, dailyCost, daysLeft FROM gold_prepaid_status"))

    def arrears(self) -> list[dict]:
        return self.query("SELECT customerId, meterId, paymentType, arrearsAmount, maxDaysPastDue, collectionEfficiency, "
                          "preferredLanguage, lastNoticeAt, vulnerableFlag FROM gold_arrears")

    def customer(self, customer_id: str) -> dict | None:
        """For the runner only (Prompt Shields on remarks); the tools never return remarks."""
        rows = self.query("SELECT customerId, meterId, transformerId, feederId, timeZone, remarks FROM silver_customers "
                          "WHERE customerId = ?", customer_id)
        return rows[0] if rows else None

    # ---- ToolReader -----------------------------------------------------------------------------------------------------
    def latest_date(self) -> date | None:
        rows = self.query("SELECT MAX([date]) AS d FROM gold_energy_balance")
        return rows[0]["d"] if rows else None

    def energy_balance_range(self, asset_id: str, start: date, end: date) -> list[dict]:
        return self.query("SELECT assetId, assetType, [date], suppliedKWh, meteredKWh, lossKWh, lossRate, thresholdExceeded, "
                          "baselineLossRate, deteriorationPoints, deteriorated, meters FROM gold_energy_balance "
                          "WHERE assetId = ? AND [date] BETWEEN ? AND ?", asset_id, start, end)

    def readings(self, meter_id: str, start: datetime, end: datetime) -> list[dict]:
        return self.query("SELECT TOP 400 meterId, intervalStart, importKWh, exportKWh, voltageV, quality, sourceQuality, balance "
                          "FROM silver_readings WHERE meterId = ? AND intervalStart >= ? AND intervalStart < ? ORDER BY intervalStart",
                          meter_id, start.replace(tzinfo=None), end.replace(tzinfo=None))

    def daily_meter(self, meter_id: str, start: date, end: date) -> list[dict]:
        return self.query("SELECT meterId, [date], kWh, missingRate, maxDemandKW, baselineRatio FROM gold_daily_meter "
                          "WHERE meterId = ? AND [date] BETWEEN ? AND ?", meter_id, start, end)

    def events(self, meter_id: str, start: datetime, end: datetime) -> list[dict]:
        return self.query("SELECT TOP 400 eventId, meterId, occurredAt, eventType, severity FROM silver_events "
                          "WHERE meterId = ? AND occurredAt >= ? AND occurredAt < ? ORDER BY occurredAt",
                          meter_id, start.replace(tzinfo=None), end.replace(tzinfo=None))

    def prepaid(self, customer_id: str) -> dict | None:
        rows = self._with_consent(self.query(
            "SELECT customerId, meterId, vulnerableFlag, consentJson, lastNoticeAt, preferredLanguage, timeZone, balance, "
            "balanceAt, dailyCost, daysLeft FROM gold_prepaid_status WHERE customerId = ?", customer_id))
        return rows[0] if rows else None

    def arrears_of(self, customer_id: str) -> dict | None:
        rows = self.query("SELECT customerId, meterId, paymentType, arrearsAmount, maxDaysPastDue, collectionEfficiency, "
                          "preferredLanguage, lastNoticeAt FROM gold_arrears WHERE customerId = ?", customer_id)
        return rows[0] if rows else None

    def billing(self, customer_id: str) -> list[dict]:
        return self.query("SELECT TOP 12 billingPeriod, billedKWh, billedAmount, dueDate, paidAmount, daysPastDue FROM silver_billing "
                          "WHERE customerId = ? ORDER BY billingPeriod DESC", customer_id)

    def theft_features_of(self, meter_id: str, start: date, end: date) -> list[dict]:
        return self.query("SELECT meterId, transformerId, [date], tamperEvents, consumptionRatio, peerRatio, zoneLossRate, score "
                          "FROM gold_theft_features WHERE meterId = ? AND [date] BETWEEN ? AND ?", meter_id, start, end)

    def outage_events(self, meter_ids: list[str], since: datetime) -> list[dict]:
        """Eventhouse MeterEvents (seconds behind the meters, unlike the daily Silver)."""
        if not self.kusto_uri:
            return []
        csl = ("declare query_parameters(since:datetime, meters:dynamic);\n"
               "MeterEvents | where occurredAt >= since and meterId in (meters) and eventType in ('POWER_OUTAGE', 'POWER_RESTORE')\n"
               "| project eventId, meterId, occurredAt, eventType, severity | order by occurredAt asc | take 1000")
        body = {"db": self.kusto_database, "csl": csl, "properties": json.dumps({"Parameters": {
            "since": f"datetime({since.astimezone(timezone.utc):%Y-%m-%dT%H:%M:%SZ})", "meters": f"dynamic({json.dumps(meter_ids)})"}})}

        def run() -> list[dict]:
            request = urllib.request.Request(f"{self.kusto_uri}/v1/rest/query", data=json.dumps(body).encode("utf-8"), method="POST",
                                             headers={"Authorization": "Bearer " + self.credential.get_token(KUSTO_SCOPE).token,
                                                      "Content-Type": "application/json"})
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                table = json.loads(response.read())["Tables"][0]
            names = [c["ColumnName"] for c in table["Columns"]]
            return [dict(zip(names, row)) for row in table["Rows"]]

        rows = retry(run, attempts=3, base_delay=1.0, breaker=self.kusto_breaker)
        for r in rows:
            r["occurredAt"] = datetime.fromisoformat(str(r["occurredAt"]).replace("Z", "+00:00"))
        return rows
