"""Data access of the review screen: the proposal ledger (read only) and the proposal API for decisions (C6)."""

import json
import threading
import time
import urllib.error
import urllib.request


def from_entity(entity: dict) -> dict:
    keys = ["json"] + sorted((k for k in entity if k.startswith("json") and k[4:].isdigit()), key=lambda k: int(k[4:]))
    return json.loads("".join(entity[k] for k in keys))


def etag(proposal: dict) -> str:
    """The API ETag of the proposal API (ama17_propapi.service.etag)."""
    return f'"{proposal.get("version", 1)}"'


class MemoryProposals:
    def __init__(self, proposals=()):
        self.items = {p["proposalId"]: p for p in proposals}

    def list(self) -> list[dict]:
        return list(self.items.values())

    def get(self, proposal_id: str) -> dict | None:
        return self.items.get(proposal_id)


class TableProposals:
    """Table `proposals` of stama17devins002 with the app's managed identity (read only)."""

    def __init__(self, table_endpoint: str, credential, max_rows: int = 2000):
        from azure.data.tables import TableClient

        self.table = TableClient(endpoint=table_endpoint, table_name="proposals", credential=credential)
        self.max_rows = max_rows

    def list(self) -> list[dict]:
        rows = []
        for entity in self.table.list_entities():
            rows.append(from_entity(entity))
            if len(rows) >= self.max_rows:
                break
        return rows

    def get(self, proposal_id: str) -> dict | None:
        found = list(self.table.query_entities("RowKey eq @id", parameters={"id": proposal_id}))
        return from_entity(found[0]) if found else None


class PropApiClient:
    """POST /proposals/{id}/decision and POST /settings/proposals with the function key from Key Vault (04 D-47, D-86).
    Only connection errors are retried; a reply (even 5xx) is returned as it is, and the ETag protects against a double
    decision."""

    def __init__(self, base_url: str, key_provider, timeout: float = 15.0):
        self.base_url, self.key_provider, self.timeout = base_url.rstrip("/"), key_provider, timeout

    def decide(self, proposal_id: str, body: dict, if_match: str) -> tuple[int, dict]:
        return self._post(f"/proposals/{proposal_id}/decision", body, {"If-Match": if_match})

    def propose_setting(self, body: dict) -> tuple[int, dict]:
        return self._post("/settings/proposals", body, {})

    def _post(self, path: str, body: dict, headers: dict) -> tuple[int, dict]:
        request = urllib.request.Request(
            f"{self.base_url}{path}", data=json.dumps(body).encode("utf-8"), method="POST",
            headers={"Content-Type": "application/json", "x-functions-key": self.key_provider(), **headers})
        for attempt in range(2):
            try:
                with urllib.request.urlopen(request, timeout=self.timeout) as response:
                    return response.status, json.loads(response.read() or b"{}")
            except urllib.error.HTTPError as error:
                try:
                    return error.code, json.loads(error.read() or b"{}")
                except json.JSONDecodeError:
                    return error.code, {"error": f"HTTP {error.code}"}
            except (urllib.error.URLError, TimeoutError):
                if attempt == 1:
                    return 503, {"error": "proposal API unreachable"}
        return 503, {"error": "proposal API unreachable"}


class KeyVaultSecret:
    def __init__(self, vault_url: str, name: str, credential, cache_seconds: float = 600.0):
        from azure.keyvault.secrets import SecretClient

        self.client, self.name, self.cache_seconds = SecretClient(vault_url, credential), name, cache_seconds
        self._value: tuple[float, str] | None = None
        self._lock = threading.Lock()

    def __call__(self) -> str:
        with self._lock:
            if self._value is None or time.monotonic() - self._value[0] > self.cache_seconds:
                self._value = (time.monotonic(), self.client.get_secret(self.name).value)
            return self._value[1]
