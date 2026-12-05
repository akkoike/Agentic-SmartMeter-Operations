"""Proposal ledger (Table `proposals`, PK = status, RK = proposalId; design doc 7.3) and WORM audit (Blob `audit`).
The row format is the one the runner writes (ama17_agentrun.azure_clients.StorageProposalStore): index columns, the
target IDs and the proposal JSON split into json, json1, ... of 30,000 characters.

A status change moves the row: claim (delete the current row only if its Table ETag is unchanged), append to WORM,
insert the row under the new status. If WORM fails, the claimed row is put back (C8: no audit, no transition)."""

import copy
import json
import threading
from dataclasses import dataclass

JSON_CHUNK = 30_000
INDEX = ("proposalType", "agentId", "dataTime", "expiresAt", "createdAt")


@dataclass
class Row:
    proposal: dict
    native_etag: str  # Table ETag of the row (concurrency), not the API ETag


def audit_path(proposal: dict, seq: int) -> str:
    created = proposal["createdAt"]
    return f"proposals/{created[0:4]}/{created[5:7]}/{created[8:10]}/{proposal['proposalId']}/{seq:03d}-{proposal['status']}.json"


def to_entity(proposal: dict) -> dict:
    text = json.dumps(proposal, ensure_ascii=False)
    parts = [text[i:i + JSON_CHUNK] for i in range(0, len(text), JSON_CHUNK)] or [""]
    return {"PartitionKey": proposal["status"], "RowKey": proposal["proposalId"],
            **{k: proposal[k] for k in INDEX if k in proposal}, **proposal.get("target", {}),
            **{("json" if i == 0 else f"json{i}"): p for i, p in enumerate(parts)}}


def from_entity(entity: dict) -> dict:
    keys = ["json"] + sorted((k for k in entity if k.startswith("json") and k[4:].isdigit()), key=lambda k: int(k[4:]))
    return json.loads("".join(entity[k] for k in keys))


class MemoryLedger:
    def __init__(self, fail_audit: bool = False):
        self.rows: dict[str, tuple[dict, int]] = {}  # proposalId -> (proposal, native version)
        self.audit: list[tuple[str, dict]] = []  # (path, document)
        self.fail_audit = fail_audit
        self._lock = threading.Lock()
        self._counter = 0

    def _next(self) -> int:
        self._counter += 1
        return self._counter

    def add(self, proposal: dict) -> None:
        """Test helper: a row as the runner registers it."""
        with self._lock:
            self.rows[proposal["proposalId"]] = (copy.deepcopy(proposal), self._next())

    def get(self, proposal_id: str) -> Row | None:
        with self._lock:
            found = self.rows.get(proposal_id)
            return Row(copy.deepcopy(found[0]), str(found[1])) if found else None

    def by_status(self, status: str) -> list[dict]:
        with self._lock:
            return [copy.deepcopy(p) for p, _ in self.rows.values() if p["status"] == status]

    def claim(self, row: Row) -> bool:
        with self._lock:
            found = self.rows.get(row.proposal["proposalId"])
            if not found or str(found[1]) != row.native_etag:
                return False
            del self.rows[row.proposal["proposalId"]]
            return True

    def restore(self, row: Row) -> None:
        self.add(row.proposal)

    def insert(self, proposal: dict) -> None:
        self.add(proposal)

    def append_audit(self, proposal: dict, seq: int) -> None:
        if self.fail_audit:
            raise OSError("audit store unavailable")
        with self._lock:
            path = audit_path(proposal, seq)
            if any(p == path for p, _ in self.audit):
                raise FileExistsError(path)  # WORM: never overwritten
            self.audit.append((path, copy.deepcopy(proposal)))

    def append_document(self, path: str, document: dict) -> None:
        """WORM record that is not a proposal transition (settings change proposals, D-86 (g))."""
        if self.fail_audit:
            raise OSError("audit store unavailable")
        with self._lock:
            if any(p == path for p, _ in self.audit):
                raise FileExistsError(path)
            self.audit.append((path, copy.deepcopy(document)))


class StorageLedger:
    def __init__(self, table_endpoint: str, blob_endpoint: str, credential):
        from azure.data.tables import TableClient
        from azure.storage.blob import BlobServiceClient

        self.table = TableClient(endpoint=table_endpoint, table_name="proposals", credential=credential)
        self.blobs = BlobServiceClient(blob_endpoint, credential=credential).get_container_client("audit")

    def get(self, proposal_id: str) -> Row | None:
        rows = list(self.table.query_entities("RowKey eq @id", parameters={"id": proposal_id}))
        if not rows:
            return None
        entity = rows[0]
        return Row(from_entity(entity), entity.metadata["etag"])

    def by_status(self, status: str) -> list[dict]:
        return [from_entity(e) for e in self.table.query_entities("PartitionKey eq @s", parameters={"s": status})]

    def claim(self, row: Row) -> bool:
        from azure.core import MatchConditions
        from azure.core.exceptions import ResourceModifiedError, ResourceNotFoundError

        try:
            self.table.delete_entity(row.proposal["status"], row.proposal["proposalId"], etag=row.native_etag,
                                     match_condition=MatchConditions.IfNotModified)
            return True
        except (ResourceModifiedError, ResourceNotFoundError):
            return False

    def restore(self, row: Row) -> None:
        self.table.upsert_entity(to_entity(row.proposal))

    def insert(self, proposal: dict) -> None:
        self.table.create_entity(to_entity(proposal))

    def append_audit(self, proposal: dict, seq: int) -> None:
        data = json.dumps(proposal, ensure_ascii=False, indent=2).encode("utf-8")
        self.blobs.upload_blob(audit_path(proposal, seq), data, overwrite=False)

    def append_document(self, path: str, document: dict) -> None:
        data = json.dumps(document, ensure_ascii=False, indent=2).encode("utf-8")
        self.blobs.upload_blob(path, data, overwrite=False)
