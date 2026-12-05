"""Permissions of the review screen (04 D-86): src/shared/roles.json, packaged as config/roles.json and shared with the
proposal API. Every page and every action of the screen is checked here on the server; hiding a button is not a check."""

import json
import os
from dataclasses import dataclass
from pathlib import Path

PACKAGED = Path(__file__).resolve().parents[1] / "config" / "roles.json"
REPOSITORY = Path(__file__).resolve().parents[2] / "shared" / "roles.json"
INBOX, SETTINGS = "inbox", "settings"


def roles_file() -> Path:
    configured = os.environ.get("AMA17_ROLES_FILE", "").strip()
    if configured:
        return Path(configured)
    return PACKAGED if PACKAGED.exists() else REPOSITORY


@dataclass(frozen=True)
class Access:
    version: str
    roles: dict  # role -> {"letter", "label"}
    pages: dict  # page key -> {"agent", "title", "view", "approve", "handoff"?}
    approver_by_type: dict
    s7_launch: frozenset[str]
    settings_scope: dict  # role -> "reconciliation" | "protection"

    @classmethod
    def load(cls, path: Path | None = None) -> "Access":
        """Fails on an inconsistent table (unknown role referenced, missing field) rather than granting anything."""
        data = json.loads((path or roles_file()).read_text(encoding="utf-8"))
        try:
            roles, pages = data["roles"], data["pages"]
            known = set(roles)
            for key, page in pages.items():
                view, approve = set(page["view"]), set(page["approve"])
                if not page["agent"] or not page["title"] or not view <= known or not approve <= view:
                    raise ValueError(f"page {key}: unknown role, or an approver that cannot look")
            if not set(data["approverByType"].values()) <= known or not set(data["s7Launch"]) <= known \
                    or not set(data["settings"]) <= known:
                raise ValueError("unknown role in approverByType, s7Launch or settings")
            return cls(data["version"], roles, pages, data["approverByType"], frozenset(data["s7Launch"]), data["settings"])
        except (KeyError, TypeError) as error:
            raise ValueError(f"incomplete permission table: {error}") from error

    def label(self, role: str | None) -> str:
        if role not in self.roles:
            return "-"
        return f'{self.roles[role]["letter"]} {self.roles[role]["label"]}'

    def page_of_agent(self, agent_id: str | None) -> str | None:
        return next((key for key, page in self.pages.items() if page["agent"] == agent_id), None)

    def page_of(self, proposal: dict) -> str | None:
        return self.page_of_agent(proposal.get("agentId"))

    def can_view(self, page: str | None, role: str | None) -> bool:
        if role is None:
            return False
        if page == INBOX:
            return True
        if page == SETTINGS:
            return role in self.settings_scope
        return page in self.pages and role in self.pages[page]["view"]

    def can_approve_page(self, page: str | None, role: str | None) -> bool:
        return role is not None and page in self.pages and role in self.pages[page]["approve"]

    def decides(self, proposal: dict, role: str | None) -> bool:
        """The acting role approves this proposal type, on the page the proposal belongs to (same table as the API)."""
        return (role is not None and self.approver_by_type.get(proposal.get("proposalType") or "") == role
                and self.can_approve_page(self.page_of(proposal), role))

    def visible_pages(self, role: str | None) -> list[str]:
        return [key for key in (INBOX, *self.pages, SETTINGS) if self.can_view(key, role)]
