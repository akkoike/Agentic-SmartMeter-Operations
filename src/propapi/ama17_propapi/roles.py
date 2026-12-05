"""Review screen permissions shared with the review screen (04 D-86): src/shared/roles.json, packaged as config/roles.json.
The proposal API checks the acting role of every decision against the approver role of the proposal type and the role
of every settings change proposal against its scope. In the demo the screen declares the role with the function key
(D-47); in production the API validates the user's token through On-Behalf-Of (D-86 (e) (3))."""

import json
import os
from dataclasses import dataclass
from pathlib import Path

PACKAGED = Path(__file__).resolve().parents[1] / "config" / "roles.json"
REPOSITORY = Path(__file__).resolve().parents[2] / "shared" / "roles.json"


def roles_file() -> Path:
    configured = os.environ.get("AMA17_ROLES_FILE", "").strip()
    if configured:
        return Path(configured)
    return PACKAGED if PACKAGED.exists() else REPOSITORY


@dataclass(frozen=True)
class RoleRules:
    version: str
    roles: frozenset[str]
    approver_by_type: dict
    settings_scope: dict

    @classmethod
    def load(cls, path: Path | None = None) -> "RoleRules":
        """Fails on an inconsistent table (unknown role referenced, missing field) rather than granting anything."""
        data = json.loads((path or roles_file()).read_text(encoding="utf-8"))
        try:
            roles = frozenset(data["roles"])
            approvers, scopes = dict(data["approverByType"]), dict(data["settings"])
            if not set(approvers.values()) <= roles or not set(scopes) <= roles:
                raise ValueError("unknown role in approverByType or settings")
            return cls(data["version"], roles, approvers, scopes)
        except (KeyError, TypeError) as error:
            raise ValueError(f"incomplete permission table: {error}") from error

    def approver_for(self, proposal_type: str | None) -> str | None:
        return self.approver_by_type.get(proposal_type or "")
