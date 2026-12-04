"""Agent settings (config/agents.json): autonomy level, approval mode, triggers, proposal types and the limits the runner
enforces (FR-14, FR-15, G-06, 04 D-66 (f)). Settings are code-side values; prompts never decide them."""

import json
from dataclasses import dataclass, field
from pathlib import Path

CONFIG_DIR = Path(__file__).resolve().parents[1] / "config"
AGENT_IDS = ("A-01", "A-02", "A-03", "A-04", "A-05")
TRIGGERS = ("alert", "daily", "manual")
AUTONOMY = ("L2", "L3", "L4")


@dataclass(frozen=True)
class AgentSettings:
    agent_id: str
    name: str
    foundry_agent: str
    autonomy: str
    triggers: tuple[str, ...]
    proposal_types: tuple[str, ...]
    max_runs_per_data_day: int
    max_proposals_per_data_day: int
    max_launches_per_hour: int
    max_tool_calls: int
    max_output_tokens: int
    max_proposals_per_run: int
    timeout_seconds: float
    ttl_hours: float
    model: str = ""
    temperature: float = 0.2
    tools: tuple[str, ...] = ()
    prompt: str = ""  # path under src/agentrun (agents/<id>.md)
    parallelism: int = 0  # runs of one launch at a time for this agent; 0: the global setting


@dataclass(frozen=True)
class Settings:
    version: str
    parallelism: int
    agents: dict[str, AgentSettings]
    single_only_autonomy: frozenset[str]
    single_only_types: frozenset[str]
    harm_severity_threshold: int
    prefilter: dict = field(default_factory=dict)
    collection: dict = field(default_factory=dict)  # A-05 approved installment conditions (02 D-05)

    def agent(self, agent_id: str) -> AgentSettings:
        return self.agents[agent_id]

    def approval_mode(self, agent_id: str, proposal_type: str) -> str:
        """single: one by one only (L2, disconnect notice and disconnect; D-04); bulk: may also be approved in bulk."""
        if self.agents[agent_id].autonomy in self.single_only_autonomy or proposal_type in self.single_only_types:
            return "single"
        return "bulk"


def load_settings(path: Path | None = None) -> Settings:
    raw = json.loads((path or CONFIG_DIR / "agents.json").read_text(encoding="utf-8"))
    defaults = raw["defaults"]
    agents = {}
    for agent_id, a in raw["agents"].items():
        if agent_id not in AGENT_IDS or a["autonomy"] not in AUTONOMY or not set(a["triggers"]) <= set(TRIGGERS):
            raise ValueError(f"invalid settings for {agent_id}")
        merged = {**defaults, **a}
        agents[agent_id] = AgentSettings(
            agent_id=agent_id, name=a["name"], foundry_agent=a["foundryAgent"], autonomy=a["autonomy"],
            triggers=tuple(a["triggers"]), proposal_types=tuple(a["proposalTypes"]),
            max_runs_per_data_day=int(merged["maxRunsPerDataDay"]),
            max_proposals_per_data_day=int(merged["maxProposalsPerDataDay"]),
            max_launches_per_hour=int(merged["maxLaunchesPerHour"]), max_tool_calls=int(merged["maxToolCalls"]),
            max_output_tokens=int(merged["maxOutputTokens"]), max_proposals_per_run=int(merged["maxProposalsPerRun"]),
            timeout_seconds=float(merged["timeoutSeconds"]), ttl_hours=float(merged["ttlHours"]),
            model=merged.get("model", ""), temperature=float(merged.get("temperature", 0.2)),
            tools=tuple(a.get("tools", ())), prompt=a.get("prompt", ""), parallelism=int(a.get("parallelism", 0)))
    if int(raw["parallelism"]) < 1:
        raise ValueError("parallelism must be at least 1")
    return Settings(version=raw["version"], parallelism=int(raw["parallelism"]), agents=agents,
                    single_only_autonomy=frozenset(raw["approval"]["singleOnlyAutonomy"]),
                    single_only_types=frozenset(raw["approval"]["singleOnlyProposalTypes"]),
                    harm_severity_threshold=int(raw["safety"]["harmSeverityThreshold"]), prefilter=dict(raw["prefilter"]),
                    collection=dict(raw.get("collection", {})))
