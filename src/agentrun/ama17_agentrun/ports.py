"""Interfaces between the runner and the outside (Gold, Foundry, Content Safety, Storage). The Azure implementations are
in azure_clients.py; memory.py has in-memory ones for the unit tests and local runs."""

from dataclasses import dataclass, field
from datetime import date, datetime
from typing import Protocol

from .config import AgentSettings


@dataclass(frozen=True)
class MeterInfo:
    meter_id: str
    customer_id: str
    transformer_id: str
    feeder_id: str


@dataclass
class Catalog:
    """The IDs the runner accepts (C3: an unknown target is 400) and that evidence may refer to (G-03)."""
    meters: dict[str, MeterInfo] = field(default_factory=dict)

    def __post_init__(self):
        self.customers = {m.customer_id: m for m in self.meters.values()}
        self.assets = {m.transformer_id for m in self.meters.values()} | {m.feeder_id for m in self.meters.values()}

    def known(self, target: dict[str, str]) -> bool:
        return (all(v in self.meters for k, v in target.items() if k == "meterId")
                and all(v in self.assets for k, v in target.items() if k == "assetId")
                and all(v in self.customers for k, v in target.items() if k == "customerId"))

    def related(self, target: dict[str, str]) -> set[str]:
        """The target IDs and the meters, customers and assets they belong to or contain."""
        ids = set(target.values())
        for meter in self.meters.values():
            if {meter.meter_id, meter.customer_id} & ids:
                ids |= {meter.meter_id, meter.customer_id, meter.transformer_id, meter.feeder_id}
        if "assetId" in target:
            asset = target["assetId"]
            for meter in self.meters.values():
                if asset in (meter.transformer_id, meter.feeder_id):
                    ids |= {meter.meter_id, meter.customer_id, meter.transformer_id, meter.feeder_id}
        return ids


class GoldReader(Protocol):
    """Read-only access to the Lakehouse (Gold and Silver tables). Rows are dicts with the table's column names.
    energy_balance and theft_features return the rows of the latest Gold date on or before `day`."""
    def catalog(self) -> Catalog: ...
    def energy_balance(self, day: date) -> list[dict]: ...
    def theft_features(self, day: date) -> list[dict]: ...
    def prepaid_status(self) -> list[dict]: ...
    def arrears(self) -> list[dict]: ...
    def billing(self, customer_id: str) -> list[dict]: ...  # silver_billing, newest first (A-05 facts; D-68)
    def outage_events(self, meter_ids: list[str], since: datetime) -> list[dict]: ...  # Eventhouse (A-04 facts)
    def customer(self, customer_id: str) -> dict | None: ...


class ToolReader(Protocol):
    """Read-only data for the agent tools (C4). Every method returns plain rows (dicts) for the IDs and period asked;
    the tools choose the columns, so no other column reaches an agent."""
    def catalog(self) -> Catalog: ...
    def latest_date(self) -> date | None: ...  # latest Gold date
    def energy_balance_range(self, asset_id: str, start: date, end: date) -> list[dict]: ...
    def readings(self, meter_id: str, start: datetime, end: datetime) -> list[dict]: ...  # silver_readings
    def daily_meter(self, meter_id: str, start: date, end: date) -> list[dict]: ...  # gold_daily_meter
    def events(self, meter_id: str, start: datetime, end: datetime) -> list[dict]: ...  # silver_events
    def prepaid(self, customer_id: str) -> dict | None: ...  # gold_prepaid_status
    def arrears_of(self, customer_id: str) -> dict | None: ...  # gold_arrears
    def billing(self, customer_id: str) -> list[dict]: ...  # silver_billing
    def theft_features_of(self, meter_id: str, start: date, end: date) -> list[dict]: ...
    def outage_events(self, meter_ids: list[str], since: datetime) -> list[dict]: ...  # Eventhouse MeterEvents

@dataclass(frozen=True)
class ToolCall:
    name: str
    arguments: dict


@dataclass
class AgentResult:
    text: str
    conversation_id: str
    response_id: str
    agent_name: str
    agent_version: str
    model: str
    input_tokens: int = 0
    output_tokens: int = 0
    tool_calls: list[ToolCall] = field(default_factory=list)


class AgentClient(Protocol):
    def invoke(self, agent: AgentSettings, prompt: str, conversation_id: str | None = None) -> AgentResult: ...


@dataclass(frozen=True)
class ShieldResult:
    attack: bool
    detail: str = ""


class SafetyClient(Protocol):
    def shield(self, documents: list[str]) -> ShieldResult: ...
    def analyze(self, text: str) -> dict[str, int]: ...


class RunStore(Protocol):
    """Table `runs`: run and launch records, and the slots that make the limits hold across instances."""
    def insert(self, pk: str, rk: str, entity: dict) -> bool: ...  # False if the row exists
    def upsert(self, pk: str, rk: str, entity: dict) -> None: ...
    def count(self, pk: str) -> int: ...
    def get(self, pk: str, rk: str) -> dict | None: ...  # with "_etag"
    def replace_if(self, pk: str, rk: str, entity: dict, etag: str) -> bool: ...  # False if the row changed
    def delete_if(self, pk: str, rk: str, etag: str) -> bool: ...  # False if the row changed or is gone


class ProposalStore(Protocol):
    """Proposal ledger (Table `proposals`, PK = status), WORM audit (Blob `audit`) and queue `q-proposals-new`."""
    def append_audit(self, proposal: dict, seq: int) -> None: ...  # raises if it cannot write (C8)
    def put(self, proposal: dict) -> None: ...
    def notify(self, proposal_id: str) -> None: ...
    def find(self, customer_or_meter: str, statuses: tuple[str, ...]) -> list[dict]: ...  # customer, meter or asset ID
