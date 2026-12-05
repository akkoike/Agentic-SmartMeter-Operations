"""Table storage for the mock side (design doc 6.2, 04 D-66 (d)).

readings, feeder and events use PartitionKey = interval (yyyyMMddHHmm) so that one interval is written in
transactions of up to 100 entities and the unsent rows of an interval are read from one partition. The state table
keeps the generator state, the data clock and the active scenario.
"""

import json
from typing import Iterable, Protocol

MAX_BATCH = 100  # Azure Table transaction limit (entities per batch, same partition)
MAX_STRING = 32 * 1024  # Azure Table: a string property holds at most 32K characters (64 KB in UTF-16)
MAX_PROPERTIES = 252  # Azure Table: 255 properties including PartitionKey, RowKey and Timestamp
JSON_CHUNK = 30_000  # characters per property when a JSON value is split


class Store(Protocol):
    def submit(self, table: str, partition: str, entities: list[dict]) -> None: ...  # upsert, one transaction
    def query_partition(self, table: str, partition: str) -> list[dict]: ...
    def partitions_before(self, table: str, partition: str) -> list[str]: ...
    def delete(self, table: str, partition: str, row: str) -> None: ...
    def delete_many(self, table: str, partition: str, rows: list[str]) -> None: ...  # transactions of up to 100
    def get(self, table: str, partition: str, row: str) -> dict | None: ...


def write_partition(store: Store, table: str, partition: str, entities: list[dict]) -> int:
    """Upserts entities of one partition in transactions of at most 100. Returns the number of transactions."""
    count = 0
    for i in range(0, len(entities), MAX_BATCH):
        chunk = entities[i:i + MAX_BATCH]
        for e in chunk:
            if e["PartitionKey"] != partition:
                raise ValueError("all entities of a transaction must share the partition key")
        store.submit(table, partition, chunk)
        count += 1
    return count


def put_json(store: Store, partition: str, row: str, value: dict) -> None:
    """Stores a JSON value in one entity, split over properties json, json1, json2, ... of at most 30,000 characters
    (a state of 1,200 prepaid balances exceeds the 32K limit of one property)."""
    text = json.dumps(value)
    chunks = [text[i:i + JSON_CHUNK] for i in range(0, len(text), JSON_CHUNK)] or [""]
    entity = {"PartitionKey": partition, "RowKey": row, "chunks": len(chunks)}
    for i, chunk in enumerate(chunks):
        entity["json" if i == 0 else f"json{i}"] = chunk
    store.submit("state", partition, [entity])


def get_json(store: Store, partition: str, row: str) -> dict | None:
    entity = store.get("state", partition, row)
    if not entity:
        return None
    count = int(entity.get("chunks", 1))
    return json.loads("".join(entity["json" if i == 0 else f"json{i}"] for i in range(count)))


def check_entity(entity: dict) -> None:
    """The limits Azure Table enforces on one entity (MemoryStore checks them too, so tests catch violations)."""
    if len(entity) > MAX_PROPERTIES + 2:
        raise ValueError(f"entity {entity.get('RowKey')} has more than {MAX_PROPERTIES} properties")
    for key, value in entity.items():
        if isinstance(value, str) and len(value) > MAX_STRING:
            raise ValueError(f"property {key} of {entity.get('RowKey')} exceeds {MAX_STRING} characters")


class MemoryStore:
    """In-memory Store for unit tests and local runs. Records every transaction."""

    def __init__(self):
        self.tables: dict[str, dict[str, dict[str, dict]]] = {}
        self.transactions: list[tuple[str, str, int]] = []

    def submit(self, table: str, partition: str, entities: list[dict]) -> None:
        if not 0 < len(entities) <= MAX_BATCH:
            raise ValueError("a transaction holds 1 to 100 entities")
        part = self.tables.setdefault(table, {}).setdefault(partition, {})
        for e in entities:
            check_entity(e)
            part[e["RowKey"]] = dict(e)
        self.transactions.append((table, partition, len(entities)))

    def query_partition(self, table: str, partition: str) -> list[dict]:
        return [dict(e) for e in self.tables.get(table, {}).get(partition, {}).values()]

    def partitions_before(self, table: str, partition: str) -> list[str]:
        return sorted(p for p in self.tables.get(table, {}) if p < partition)

    def delete(self, table: str, partition: str, row: str) -> None:
        part = self.tables.get(table, {}).get(partition, {})
        part.pop(row, None)
        if not part:
            self.tables.get(table, {}).pop(partition, None)

    def delete_many(self, table: str, partition: str, rows: list[str]) -> None:
        for i in range(0, len(rows), MAX_BATCH):
            chunk = rows[i:i + MAX_BATCH]
            for row in chunk:
                self.delete(table, partition, row)
            self.transactions.append((table, partition, -len(chunk)))

    def get(self, table: str, partition: str, row: str) -> dict | None:
        entity = self.tables.get(table, {}).get(partition, {}).get(row)
        return dict(entity) if entity else None


class AzureTableStore:
    """Azure Table storage with the mock side's managed identity (no keys; design doc 5.2)."""

    def __init__(self, endpoint: str, credential=None):
        from azure.data.tables import TableServiceClient  # imported lazily: unit tests do not need the SDK
        from azure.identity import DefaultAzureCredential

        self._service = TableServiceClient(endpoint=endpoint, credential=credential or DefaultAzureCredential())
        self._clients = {}

    def _table(self, name: str):
        if name not in self._clients:
            self._clients[name] = self._service.create_table_if_not_exists(name)
        return self._clients[name]

    def submit(self, table: str, partition: str, entities: list[dict]) -> None:
        self._table(table).submit_transaction([("upsert", e) for e in entities])

    def query_partition(self, table: str, partition: str) -> list[dict]:
        return [dict(e) for e in self._table(table).query_entities("PartitionKey eq @pk", parameters={"pk": partition})]

    def partitions_before(self, table: str, partition: str) -> list[str]:
        rows = self._table(table).query_entities("PartitionKey lt @pk", parameters={"pk": partition}, select=["PartitionKey"])
        return sorted({r["PartitionKey"] for r in rows})

    def delete(self, table: str, partition: str, row: str) -> None:
        self._table(table).delete_entity(partition, row)

    def delete_many(self, table: str, partition: str, rows: list[str]) -> None:
        """Deletes in transactions of 100 (one row at a time, a reset after an accelerated day of 2,000 meters did not
        finish in the job's 600 s; T-39 2026-11-08). A transaction with a row already gone fails as a whole; its rows
        are then deleted one by one (delete_entity ignores a missing row)."""
        from azure.data.tables import TableTransactionError

        client = self._table(table)
        for i in range(0, len(rows), MAX_BATCH):
            chunk = rows[i:i + MAX_BATCH]
            try:
                client.submit_transaction([("delete", {"PartitionKey": partition, "RowKey": r}) for r in chunk])
            except TableTransactionError:
                for r in chunk:
                    client.delete_entity(partition, r)

    def get(self, table: str, partition: str, row: str) -> dict | None:
        from azure.core.exceptions import ResourceNotFoundError

        try:
            return dict(self._table(table).get_entity(partition, row))
        except ResourceNotFoundError:
            return None


def entities_for(rows: Iterable[dict], partition: str, row_key: str) -> list[dict]:
    """Wraps D-0x rows as table entities: payload as JSON, sentAt empty until the HES push (T-15)."""
    return [{"PartitionKey": partition, "RowKey": r[row_key], "payload": json.dumps(r, separators=(",", ":")), "sentAt": ""}
            for r in rows]
