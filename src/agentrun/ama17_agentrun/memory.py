"""In-memory implementations of the ports, for the unit tests and for running the runner locally."""

import copy
import threading
from datetime import date

from .ports import Catalog


class MemoryRunStore:
    def __init__(self):
        self._rows: dict[str, dict[str, dict]] = {}
        self._versions: dict[tuple[str, str], int] = {}
        self._lock = threading.Lock()

    def _bump(self, pk: str, rk: str) -> None:
        self._versions[(pk, rk)] = self._versions.get((pk, rk), 0) + 1

    def insert(self, pk: str, rk: str, entity: dict) -> bool:
        with self._lock:
            part = self._rows.setdefault(pk, {})
            if rk in part:
                return False
            part[rk] = dict(entity)
            self._bump(pk, rk)
            return True

    def upsert(self, pk: str, rk: str, entity: dict) -> None:
        with self._lock:
            self._rows.setdefault(pk, {})[rk] = dict(entity)
            self._bump(pk, rk)

    def replace_if(self, pk: str, rk: str, entity: dict, etag: str) -> bool:
        with self._lock:
            if rk not in self._rows.get(pk, {}) or str(self._versions[(pk, rk)]) != etag:
                return False
            self._rows[pk][rk] = dict(entity)
            self._bump(pk, rk)
            return True

    def delete_if(self, pk: str, rk: str, etag: str) -> bool:
        with self._lock:
            if rk not in self._rows.get(pk, {}) or str(self._versions[(pk, rk)]) != etag:
                return False
            del self._rows[pk][rk]
            self._versions.pop((pk, rk), None)
            return True
    def count(self, pk: str) -> int:
        with self._lock:
            return len(self._rows.get(pk, {}))

    def get(self, pk: str, rk: str) -> dict | None:
        with self._lock:
            row = self._rows.get(pk, {}).get(rk)
            return dict(row, _etag=str(self._versions[(pk, rk)])) if row else None

    def rows(self, prefix: str = "") -> list[dict]:
        with self._lock:
            return [dict(r, PartitionKey=pk, RowKey=rk) for pk, part in self._rows.items() if pk.startswith(prefix)
                    for rk, r in part.items()]


class MemoryProposalStore:
    def __init__(self, fail_audit: bool = False):
        self.audit: list[tuple[str, int, str, dict]] = []  # (proposalId, seq, status, document)
        self.ledger: dict[str, dict] = {}
        self.queue: list[str] = []
        self.fail_audit = fail_audit
        self._lock = threading.Lock()

    def append_audit(self, proposal: dict, seq: int) -> None:
        if self.fail_audit:
            raise OSError("audit store unavailable")
        with self._lock:
            self.audit.append((proposal["proposalId"], seq, proposal["status"], copy.deepcopy(proposal)))

    def put(self, proposal: dict) -> None:
        with self._lock:
            self.ledger[proposal["proposalId"]] = copy.deepcopy(proposal)

    def notify(self, proposal_id: str) -> None:
        with self._lock:
            self.queue.append(proposal_id)

    def find(self, customer_or_meter: str, statuses: tuple[str, ...]) -> list[dict]:
        with self._lock:
            return [copy.deepcopy(p) for p in self.ledger.values() if p["status"] in statuses
                    and customer_or_meter in (p["target"].get("customerId"), p["target"].get("meterId"),
                                                    p["target"].get("assetId"))]

    def by_status(self, status: str) -> list[dict]:
        return [p for p in self.ledger.values() if p["status"] == status]


class MemoryGoldReader:
    """Gold and Silver rows held in memory. energy_balance and theft_features rows carry a `date` (datetime.date)."""

    def __init__(self, catalog: Catalog, energy_balance=(), theft_features=(), prepaid_status=(), arrears=(),
                 customers=()):
        self._catalog = catalog
        self.tables = {"energy_balance": list(energy_balance), "theft_features": list(theft_features),
                       "prepaid_status": list(prepaid_status), "arrears": list(arrears)}
        self.customers = {c["customerId"]: c for c in customers}

    def catalog(self) -> Catalog:
        return self._catalog

    def _latest(self, table: str, day: date) -> list[dict]:
        days = [r["date"] for r in self.tables[table] if r["date"] <= day]
        return [dict(r) for r in self.tables[table] if days and r["date"] == max(days)]

    def energy_balance(self, day: date) -> list[dict]:
        return self._latest("energy_balance", day)

    def theft_features(self, day: date) -> list[dict]:
        return self._latest("theft_features", day)

    def prepaid_status(self) -> list[dict]:
        return [dict(r) for r in self.tables["prepaid_status"]]

    def arrears(self) -> list[dict]:
        return [dict(r) for r in self.tables["arrears"]]

    def billing(self, customer_id):
        return [dict(r) for r in self.tables.get("billing", ()) if r["customerId"] == customer_id]

    def outage_events(self, meter_ids, since):
        wanted = set(meter_ids)
        return [dict(r) for r in self.tables.get("events", ()) if r["meterId"] in wanted and r["occurredAt"] >= since
                and r["eventType"] in ("POWER_OUTAGE", "POWER_RESTORE")]

    def customer(self, customer_id: str) -> dict | None:
        row = self.customers.get(customer_id)
        return dict(row) if row else None


class MemoryLakehouse(MemoryGoldReader):
    """MemoryGoldReader plus the rows the tools read (ToolReader). Dates are datetime.date, times aware datetimes."""

    def __init__(self, catalog: Catalog, readings=(), daily_meter=(), events=(), billing=(), **gold):
        super().__init__(catalog, **gold)
        self.tables |= {"readings": list(readings), "daily_meter": list(daily_meter), "events": list(events),
                        "billing": list(billing)}

    def latest_date(self):
        days = [r["date"] for r in self.tables["energy_balance"] + self.tables["theft_features"]]
        return max(days) if days else None

    def energy_balance_range(self, asset_id, start, end):
        return [dict(r) for r in self.tables["energy_balance"] if r["assetId"] == asset_id and start <= r["date"] <= end]

    def readings(self, meter_id, start, end):
        return [dict(r) for r in self.tables["readings"] if r["meterId"] == meter_id and start <= r["intervalStart"] < end]

    def daily_meter(self, meter_id, start, end):
        return [dict(r) for r in self.tables["daily_meter"] if r["meterId"] == meter_id and start <= r["date"] <= end]

    def events(self, meter_id, start, end):
        return [dict(r) for r in self.tables["events"] if r["meterId"] == meter_id and start <= r["occurredAt"] < end]

    def prepaid(self, customer_id):
        return next((dict(r) for r in self.tables["prepaid_status"] if r["customerId"] == customer_id), None)

    def arrears_of(self, customer_id):
        return next((dict(r) for r in self.tables["arrears"] if r["customerId"] == customer_id), None)

    def theft_features_of(self, meter_id, start, end):
        return [dict(r) for r in self.tables["theft_features"] if r["meterId"] == meter_id and start <= r["date"] <= end]
