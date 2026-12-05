"""Azure implementations of the ports (managed identity everywhere; no keys). Imported only by function_app.py, so the
unit tests do not need the Azure SDKs.

  StorageRunStore        Table `runs`
  StorageProposalStore   Blob `audit` (WORM), Table `proposals` (PK = status), Queue `q-proposals-new`
  ContentSafety          text:analyze and text:shieldPrompt (REST, api-version 2024-09-01)
  FoundryAgents          Foundry Agent Service: a conversation per run, Responses API with the agent reference
The Lakehouse reader (GoldReader on the SQL analytics endpoint) is shared with the read-only tools and comes with T-23.
"""

import json
import time
import urllib.error
import urllib.request
from collections.abc import Callable

from .agents import tool_name
from .config import AgentSettings
from .ports import AgentResult, ShieldResult, ToolCall
from .resilience import CircuitBreaker, Throttle, retry

JSON_CHUNK = 30_000  # Table string properties hold up to 32K characters (64 KB)


def _escape(value: str) -> str:
    return value.replace("'", "''")


def _split_json(document: dict) -> dict:
    text = json.dumps(document, ensure_ascii=False)
    parts = [text[i:i + JSON_CHUNK] for i in range(0, len(text), JSON_CHUNK)] or [""]
    return {("json" if i == 0 else f"json{i}"): p for i, p in enumerate(parts)}


def audit_path(proposal: dict, seq: int) -> str:
    """WORM path, the same in the proposal API (ama17_propapi.ledger.audit_path)."""
    created = proposal["createdAt"]
    return f"proposals/{created[0:4]}/{created[5:7]}/{created[8:10]}/{proposal['proposalId']}/{seq:03d}-{proposal['status']}.json"


def _join_json(entity: dict) -> dict:
    keys = ["json"] + sorted((k for k in entity if k.startswith("json") and k[4:].isdigit()), key=lambda k: int(k[4:]))
    return json.loads("".join(entity[k] for k in keys))


class StorageRunStore:
    def __init__(self, table_endpoint: str, credential):
        from azure.core.exceptions import ResourceExistsError
        from azure.data.tables import TableClient

        self.table = TableClient(endpoint=table_endpoint, table_name="runs", credential=credential)
        # A taken slot (the row exists) is an answer, not a failure of the Table: a daily A-02 launch with more
        # candidates than its slots tried every taken slot, five conflicts opened the breaker and the launch failed
        # with HTTP 500 instead of skipping the rest by quota (T-39, 2026-11-08).
        self.breaker = CircuitBreaker("table-runs", counts=lambda error: not isinstance(error, ResourceExistsError))

    def insert(self, pk: str, rk: str, entity: dict) -> bool:
        from azure.core.exceptions import ResourceExistsError

        try:
            retry(lambda: self.table.create_entity({"PartitionKey": pk, "RowKey": rk, **entity}), breaker=self.breaker,
                  retry_on=(OSError,))
            return True
        except ResourceExistsError:
            return False

    def upsert(self, pk: str, rk: str, entity: dict) -> None:
        retry(lambda: self.table.upsert_entity({"PartitionKey": pk, "RowKey": rk, **entity}), breaker=self.breaker)

    def count(self, pk: str) -> int:
        rows = self.table.query_entities(f"PartitionKey eq '{_escape(pk)}'", select=["RowKey"])
        return sum(1 for _ in rows)

    def get(self, pk: str, rk: str) -> dict | None:
        from azure.core.exceptions import ResourceNotFoundError

        try:
            entity = self.table.get_entity(pk, rk)
        except ResourceNotFoundError:
            return None
        return dict(entity, _etag=entity.metadata["etag"])

    def replace_if(self, pk: str, rk: str, entity: dict, etag: str) -> bool:
        from azure.core import MatchConditions
        from azure.core.exceptions import ResourceModifiedError, ResourceNotFoundError
        from azure.data.tables import UpdateMode

        try:
            self.table.update_entity({"PartitionKey": pk, "RowKey": rk, **entity}, mode=UpdateMode.REPLACE, etag=etag,
                                     match_condition=MatchConditions.IfNotModified)
            return True
        except (ResourceModifiedError, ResourceNotFoundError):
            return False

    def delete_if(self, pk: str, rk: str, etag: str) -> bool:
        from azure.core import MatchConditions
        from azure.core.exceptions import ResourceModifiedError, ResourceNotFoundError

        try:
            self.table.delete_entity(pk, rk, etag=etag, match_condition=MatchConditions.IfNotModified)
            return True
        except (ResourceModifiedError, ResourceNotFoundError):
            return False


class StorageProposalStore:
    INDEX = ("proposalType", "agentId", "dataTime", "expiresAt", "createdAt")

    def __init__(self, blob_endpoint: str, queue_endpoint: str, table_endpoint: str, credential):
        from azure.data.tables import TableClient
        from azure.storage.blob import BlobServiceClient
        from azure.storage.queue import QueueClient, TextBase64EncodePolicy

        self.audit = BlobServiceClient(blob_endpoint, credential=credential).get_container_client("audit")
        self.queue = QueueClient(queue_endpoint, "q-proposals-new", credential=credential,
                                 message_encode_policy=TextBase64EncodePolicy())
        self.ledger = TableClient(endpoint=table_endpoint, table_name="proposals", credential=credential)
        self.breaker = CircuitBreaker("proposal-store")

    def append_audit(self, proposal: dict, seq: int) -> None:
        path = audit_path(proposal, seq)
        data = json.dumps(proposal, ensure_ascii=False, indent=2).encode("utf-8")
        retry(lambda: self.audit.upload_blob(path, data, overwrite=False), breaker=self.breaker)

    def put(self, proposal: dict) -> None:
        entity = {"PartitionKey": proposal["status"], "RowKey": proposal["proposalId"],
                  **{k: proposal[k] for k in self.INDEX}, **{k: v for k, v in proposal["target"].items()},
                  **_split_json(proposal)}
        retry(lambda: self.ledger.upsert_entity(entity), breaker=self.breaker)

    def notify(self, proposal_id: str) -> None:
        retry(lambda: self.queue.send_message(json.dumps({"proposalId": proposal_id})), breaker=self.breaker)

    def find(self, customer_or_meter: str, statuses: tuple[str, ...]) -> list[dict]:
        who = _escape(customer_or_meter)
        states = " or ".join(f"PartitionKey eq '{_escape(s)}'" for s in statuses)
        query = f"({states}) and (customerId eq '{who}' or meterId eq '{who}' or assetId eq '{who}')"
        return [_join_json(e) for e in self.ledger.query_entities(query)]


class ContentSafety:
    API = "2024-09-01"
    SCOPE = "https://cognitiveservices.azure.com/.default"
    SHIELD_PROMPT = "Check the documents for prompt attacks before they are used to prepare a proposal."

    def __init__(self, endpoint: str, credential, timeout: float = 10.0):
        self.endpoint, self.credential, self.timeout = endpoint.rstrip("/"), credential, timeout
        self.breaker = CircuitBreaker("content-safety")

    def _post(self, operation: str, body: dict) -> dict:
        token = self.credential.get_token(self.SCOPE).token
        request = urllib.request.Request(f"{self.endpoint}/contentsafety/text:{operation}?api-version={self.API}",
                                         data=json.dumps(body).encode("utf-8"), method="POST",
                                         headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})

        def call() -> dict:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                return json.loads(response.read())

        return retry(call, breaker=self.breaker, retry_on=(urllib.error.URLError, TimeoutError))

    def analyze(self, text: str) -> dict[str, int]:
        severities: dict[str, int] = {}
        for i in range(0, max(len(text), 1), 10_000):
            result = self._post("analyze", {"text": text[i:i + 10_000], "outputType": "FourSeverityLevels"})
            for item in result.get("categoriesAnalysis", []):
                severities[item["category"]] = max(severities.get(item["category"], 0), int(item.get("severity") or 0))
        return severities

    def shield(self, documents: list[str]) -> ShieldResult:
        """Up to five documents and 10K characters per call; longer input is checked in several calls."""
        pieces = [d[i:i + 2_000] for d in documents for i in range(0, max(len(d), 1), 2_000)]
        flagged = []
        for start in range(0, len(pieces), 5):
            result = self._post("shieldPrompt", {"userPrompt": self.SHIELD_PROMPT, "documents": pieces[start:start + 5]})
            flagged += [start + i for i, a in enumerate(result.get("documentsAnalysis", [])) if a.get("attackDetected")]
        return ShieldResult(bool(flagged), f"(document parts {flagged})" if flagged else "")


def retry_after(error: BaseException, default: float = 10.0) -> float:
    """Seconds a 429 asks to wait (retry-after-ms, then retry-after), 1 to 60 seconds; `default` when absent."""
    headers = getattr(getattr(error, "response", None), "headers", None) or {}
    for name, scale in (("retry-after-ms", 0.001), ("retry-after", 1.0)):
        value = headers.get(name)
        if value:
            try:
                return min(60.0, max(1.0, float(value) * scale))
            except ValueError:
                continue
    return default


def _dependency_failure(error: BaseException) -> bool:
    """Foundry failures that open the breaker: timeouts, connection errors and 5xx. A 429 is throttling (handled by
    waiting) and a 4xx is a fault of the request; neither says that Foundry is down."""
    import openai

    return isinstance(error, (openai.APITimeoutError, openai.APIConnectionError, openai.InternalServerError))


class FoundryAgents:
    RATE_ATTEMPTS = 6  # attempts after 429 (waits 10, 20, 40, 60, 60 s, or a longer Retry-After)
    RATE_MIN_WAIT = 10.0  # first wait after a 429, doubled per attempt
    TRANSIENT_ATTEMPTS = 2  # attempts after a timeout, connection error or 5xx

    def __init__(self, project_endpoint: str, credential):
        from azure.ai.projects import AIProjectClient

        self.project = AIProjectClient(endpoint=project_endpoint, credential=credential)
        self.openai = self.project.get_openai_client()
        self.setup_resilience()

    def setup_resilience(self, sleep: Callable[[float], None] = time.sleep) -> None:
        """One breaker and one throttle per process, shared by the parallel runs (runner parallelism)."""
        self.sleep = sleep
        self.breaker = CircuitBreaker("foundry", counts=_dependency_failure)
        self.throttle = Throttle(sleep=sleep, jitter=3.0)

    def invoke(self, agent: AgentSettings, prompt: str, conversation_id: str | None = None) -> AgentResult:
        import openai

        client = self.openai.with_options(timeout=agent.timeout_seconds, max_retries=0)
        transient = (openai.APITimeoutError, openai.APIConnectionError, openai.InternalServerError)
        breaker, throttle = getattr(self, "breaker", None), getattr(self, "throttle", None)

        def attempt():
            if throttle is not None:
                throttle.wait()  # another run hit the token limit: wait with it
            # A new run starts each attempt in a fresh conversation, so a rate-limited attempt leaves nothing behind;
            # the schema retry (conversation_id given) continues its conversation.
            conversation = conversation_id or client.conversations.create().id
            # The rate limit counts max_output_tokens in full when the request arrives: without it the model's default
            # reserves most of the deployment's tokens per minute and the parallel runs get 429 (T-68, 2026-11-08).
            return conversation, client.responses.create(
                conversation=conversation, input=prompt, max_output_tokens=agent.max_output_tokens,
                extra_body={"agent_reference": {"name": agent.foundry_agent, "type": "agent_reference"}})

        def rate_delay(error: BaseException, n: int) -> float | None:
            # At least RATE_MIN_WAIT, doubling per attempt (at most 60 s): the deployment's Retry-After is often 1 to 2
            # seconds, and retrying that soon kept its per-minute request window full of rejected calls, which count
            # too (T-68 2026-11-08: 46 of 48 calls answered 429, two seconds apart).
            seconds = min(60.0, max(retry_after(error), self.RATE_MIN_WAIT * 2 ** (n - 1)))
            if throttle is not None:
                throttle.hold(seconds)
            return seconds

        sleep = getattr(self, "sleep", time.sleep)
        conversation_id, response = retry(
            lambda: retry(attempt, attempts=self.RATE_ATTEMPTS, retry_on=(openai.RateLimitError,), breaker=breaker,
                          delay=rate_delay, sleep=sleep),
            attempts=self.TRANSIENT_ATTEMPTS, retry_on=transient, sleep=sleep)
        calls = []
        for item in response.output or []:
            kind = getattr(item, "type", "") or ""
            if kind.endswith("_call"):  # openapi_call; its result is a separate openapi_call_output item
                arguments = getattr(item, "arguments", None) or {}
                if isinstance(arguments, str):
                    try:
                        arguments = json.loads(arguments)
                    except json.JSONDecodeError:
                        arguments = {"raw": arguments}
                calls.append(ToolCall(tool_name(getattr(item, "name", None) or kind),
                                      arguments if isinstance(arguments, dict) else {}))
        usage = response.usage
        extra = getattr(response, "model_extra", None) or {}
        reference = extra.get("agent_reference") or extra.get("agent") or {}
        return AgentResult(text=response.output_text or "", conversation_id=conversation_id, response_id=response.id,
                           agent_name=agent.foundry_agent, agent_version=str(reference.get("version", "")),
                           model=response.model or "", input_tokens=getattr(usage, "input_tokens", 0) or 0,
                           output_tokens=getattr(usage, "output_tokens", 0) or 0, tool_calls=calls)
