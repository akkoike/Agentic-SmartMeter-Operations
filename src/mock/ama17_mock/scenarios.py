"""Scenario library: YAML files in src/mock/scenarios (F-103). The active scenario is kept in the state table."""

from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

import yaml

from ama17_data.scenario import Scenario

DEFAULT_DIR = Path(__file__).resolve().parents[1] / "scenarios"


@dataclass(frozen=True)
class ScenarioInfo:
    name: str
    title: str
    description: str
    spec: dict


class ScenarioLibrary:
    def __init__(self, directory: Path = DEFAULT_DIR):
        self.items: dict[str, ScenarioInfo] = {}
        for path in sorted(directory.glob("*.yaml")):
            spec = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
            name = spec.get("scenario") or path.stem
            self.items[name] = ScenarioInfo(name, spec.get("title", name), spec.get("description", ""), spec)

    def build(self, name: str, activated_at: datetime, seed: int) -> Scenario:
        if name not in self.items:
            raise KeyError(f"unknown scenario {name!r}")
        return Scenario.from_dict(self.items[name].spec, activated_at, seed)
