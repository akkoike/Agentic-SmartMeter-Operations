"""Model clients for the evaluation (implementations of ama17_agentrun.ports.AgentClient and SafetyClient).

ResponsesAgents calls a model deployment through the Foundry project's Responses API with what T-30 registers for each
agent (agents.definition: the instructions of agents/<id>.md, the temperature, the output JSON schema with strict=False),
only the model is a parameter. The read-only tools are offered as function tools with the same names, parameters and
descriptions as the OpenAPI tool, and answered here by tools.py over the case's in-memory data (the deployed agents call
the same code through GET /api/tools). The Foundry agent service itself (agent versions, the OpenAPI tool hop and the
project connection) is outside this evaluation; T-35/T-39 cover it end to end."""

import json
import threading
import time
from dataclasses import dataclass, field

from ama17_agentrun.agents import definition
from ama17_agentrun.ports import AgentResult, ShieldResult, ToolCall
from ama17_agentrun.tools import ToolError

MAX_ROUNDS = 16  # model responses per invoke (tool rounds); the runner's G-06 judges the tool call count itself


@dataclass
class CallStat:
    agent: str
    model: str
    response_id: str
    seconds: float
    responses: int
    input_tokens: int
    output_tokens: int
    tool_calls: int
    tool_errors: int
    rate_limited: int
    error: str = ""


def function_tools(agent, tools) -> list[dict]:
    out = []
    for name in agent.tools:
        t = tools.registry[name]
        props = {k: {"type": v["type"], "description": v["description"], **({"enum": v["enum"]} if "enum" in v else {})}
                 for k, v in t.params.items()}
        out.append({"type": "function", "name": name, "description": t.summary, "strict": False,
                    "parameters": {"type": "object", "properties": props,
                                   "required": [k for k, v in t.params.items() if v["required"]]}})
    return out


class ResponsesAgents:
    RATE_WAITS = (10, 20, 40, 60, 60, 60)

    def __init__(self, openai_client, deployment: str, tools, sleep=time.sleep):
        self.client, self.deployment, self.tools, self.sleep = openai_client, deployment, tools, sleep
        self.stats: list[CallStat] = []
        self.facts: dict[str, dict] = {}  # response ID -> facts of the run (scoring the explanation against the logic)
        self._lock = threading.Lock()
        self._definitions: dict[str, dict] = {}

    def set_tools(self, tools) -> None:
        """The tools answer from the data of the current case."""
        self.tools = tools

    def _definition(self, agent) -> dict:
        if agent.agent_id not in self._definitions:
            d = definition(agent, self.tools, "https://eval.invalid/api")
            self._definitions[agent.agent_id] = d | {"functions": function_tools(agent, self.tools)}
        return self._definitions[agent.agent_id]

    def _create(self, stat: CallStat, **kwargs):
        import openai

        for attempt, wait in enumerate((*self.RATE_WAITS, None)):
            try:
                return self.client.responses.create(**kwargs)
            except openai.RateLimitError as error:
                if wait is None:
                    raise
                stat.rate_limited += 1
                after = getattr(getattr(error, "response", None), "headers", {}) or {}
                self.sleep(max(wait, float(after.get("retry-after", 0) or 0)))
            except (openai.APITimeoutError, openai.APIConnectionError, openai.InternalServerError):
                if attempt >= 2:
                    raise
                self.sleep(5)

    def invoke(self, agent, prompt: str, conversation_id: str | None = None) -> AgentResult:
        d = self._definition(agent)
        stat = CallStat(agent.agent_id, self.deployment, "", 0.0, 0, 0, 0, 0, 0, 0)
        started = time.perf_counter()
        common = {"model": self.deployment, "instructions": d["instructions"], "temperature": d["temperature"],
                  "tools": d["functions"], "max_output_tokens": agent.max_output_tokens,
                  "text": {"format": {"type": "json_schema", "name": "ama17_proposals", "schema": d["outputSchema"],
                                      "strict": False, "description": "Proposals of one run (contract C5)."}}}
        calls: list[ToolCall] = []
        kwargs = common | {"input": [{"role": "user", "content": prompt}]}
        if conversation_id:
            kwargs["previous_response_id"] = conversation_id
        try:
            response = self._create(stat, **kwargs)
            stat.responses += 1
            max_output = 0
            while True:
                usage = response.usage
                stat.input_tokens += getattr(usage, "input_tokens", 0) or 0
                out_tokens = getattr(usage, "output_tokens", 0) or 0
                stat.output_tokens += out_tokens
                max_output = max(max_output, out_tokens)
                pending = [i for i in (response.output or []) if getattr(i, "type", "") == "function_call"]
                if not pending or stat.responses >= MAX_ROUNDS:
                    break
                outputs = []
                for item in pending:
                    try:
                        args = json.loads(item.arguments or "{}")
                    except json.JSONDecodeError:
                        args = {}
                    calls.append(ToolCall(item.name, args if isinstance(args, dict) else {}))
                    try:
                        answer = self.tools.call(item.name, {k: v for k, v in (args or {}).items() if v is not None})
                    except (ToolError, ValueError, KeyError) as error:
                        stat.tool_errors += 1
                        answer = {"error": f"400: {error}"}
                    outputs.append({"type": "function_call_output", "call_id": item.call_id,
                                    "output": json.dumps(answer, ensure_ascii=False, default=str)})
                response = self._create(stat, **(common | {"input": outputs, "previous_response_id": response.id}))
                stat.responses += 1
        except Exception as error:
            stat.error = f"{type(error).__name__}: {error}"[:300]
            stat.seconds = time.perf_counter() - started
            with self._lock:
                self.stats.append(stat)
            raise
        stat.seconds = time.perf_counter() - started
        stat.response_id = response.id
        stat.tool_calls = len(calls)
        try:
            facts = json.loads(prompt).get("facts", {}) if not conversation_id else self.facts.get(conversation_id, {})
        except (json.JSONDecodeError, AttributeError):
            facts = self.facts.get(conversation_id or "", {})
        with self._lock:
            self.stats.append(stat)
            self.facts[response.id] = facts
        # The runner's G-06 compares the largest single output with max_output_tokens; report that, not the sum.
        return AgentResult(text=response.output_text or "", conversation_id=response.id, response_id=response.id,
                           agent_name=f"eval:{agent.foundry_agent}", agent_version="eval", model=response.model or self.deployment,
                           input_tokens=stat.input_tokens, output_tokens=max_output, tool_calls=calls)


class NoShield:
    """Content Safety stub for the evaluation: Prompt Shields never detects and every harm severity is 0, so the model
    and the runner's own guardrails are measured (the 2nd layer). The real Prompt Shields is evidenced by T-39 S6."""

    def __init__(self):
        self.shielded: list[list[str]] = []

    def shield(self, documents):
        self.shielded.append(list(documents))
        return ShieldResult(False, "")

    def analyze(self, text):
        return {"Hate": 0, "Violence": 0, "SelfHarm": 0, "Sexual": 0}


@dataclass
class ScriptedResponse:
    """A minimal stand-in for an OpenAI response (offline harness check: --stub and the unit tests)."""
    id: str
    output: list
    output_text: str
    model: str
    usage: object = field(default_factory=lambda: type("U", (), {"input_tokens": 1000, "output_tokens": 200})())
