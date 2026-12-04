"""Read-only copies of the rules shown on /settings (04 D-86 (g)). The screen never reads the running configuration: the
copies are packaged with the screen (config/rules.json from src/agentrun/config, config/daily_config.py from
src/fabric/ama17_daily/config.py) and, in a local run, read from the repository. Values change only through the
repository and an approved deployment; the screen records change proposals (proposal API, WORM) and nothing else."""

import ast
import hashlib
import json
import os
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REPOSITORY = Path(__file__).resolve().parents[3]
RECONCILIATION, PROTECTION = "reconciliation", "protection"

# Plain words for the operator (no field names on the screen); the key is only the form value.
RECONCILIATION_ITEMS = {
    "loss_threshold": "Loss rate above which an area is recorded as over the threshold (share, 0.10 = 10%)",
    "deterioration_points": "Rise in the loss rate, in percentage points above the area's usual level, before an investigation is suggested",
    "baseline_days": "Days of history used for the area's usual loss rate",
    "min_baseline_days": "Fewest days of history needed before a rise is judged",
}
PROTECTION_ITEMS = {
    "noticeDays": "Days of advance notice before a disconnection",
    "quietHours": "Hours in which no disconnection is carried out",
    "weekend": "Days of the week without disconnections",
    "holidays": "Holidays without disconnections",
    "lowCreditDays": "Days of balance left that start a low balance reminder",
    "disconnectBalance": "Balance at or below which a disconnection may be suggested",
    "protectedAllows": "What may still be suggested for protected customers",
    "requiredConsents": "Customer consents needed before acting",
}


@dataclass(frozen=True)
class RuleSet:
    scope: str
    version: str
    items: list  # (key, plain label, value as text)

    def value_of(self, key: str) -> str | None:
        return next((v for k, _, v in self.items if k == key), None)


def _locate(packaged: str, repository: str) -> Path:
    configured = os.environ.get("AMA17_CONFIG_DIR", "").strip()
    if configured:
        return Path(configured) / packaged
    candidate = ROOT / "config" / packaged
    return candidate if candidate.exists() else REPOSITORY / repository


def _text(value) -> str:
    if isinstance(value, dict):
        if set(value) == {"start", "end"}:
            return f'{value["start"]} to {value["end"]}'
        return ", ".join(f"{k} {v}" for k, v in value.items())
    if isinstance(value, list):
        return ", ".join(_word(str(v)) for v in value) or "none"
    return str(value)


def _word(code: str) -> str:
    """Plain words for the codes in the rules (no internal names on the screen; user's request 2026-11-09)."""
    from .plain import PROPOSAL_TYPES

    return PROPOSAL_TYPES.get(code) or CONSENTS.get(code) or code.replace("_", " ").capitalize()


CONSENTS = {"PREPAID_CHOICE": "Agreement to prepaid metering", "NOTIFICATION_CHANNEL": "Agreed way to be notified"}


def protection_rules(path: Path | None = None) -> RuleSet:
    data = json.loads((path or _locate("rules.json", "src/agentrun/config/rules.json")).read_text(encoding="utf-8"))
    default = data["default"]
    items = [(key, label, _text(default[key])) for key, label in PROTECTION_ITEMS.items() if key in default]
    return RuleSet(PROTECTION, data.get("version", "-"), items)


def reconciliation_rules(path: Path | None = None) -> RuleSet:
    """The dataclass defaults of DailyConfig, read with ast (the file is not imported). Version: hash of the copy."""
    source = (path or _locate("daily_config.py", "src/fabric/ama17_daily/config.py")).read_text(encoding="utf-8")
    values = {}
    for node in ast.walk(ast.parse(source)):
        if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name) and node.value is not None:
            try:
                values[node.target.id] = ast.literal_eval(node.value)
            except ValueError:
                continue
    items = [(key, label, _text(values[key])) for key, label in RECONCILIATION_ITEMS.items() if key in values]
    return RuleSet(RECONCILIATION, "copy " + hashlib.sha256(source.encode("utf-8")).hexdigest()[:12], items)


def rules_for(scope: str) -> RuleSet:
    return reconciliation_rules() if scope == RECONCILIATION else protection_rules()
