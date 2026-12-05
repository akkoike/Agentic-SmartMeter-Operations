"""Contracts of the runner: C3 (the launch request POST /runs) and C5 (the proposals an agent returns, spec 7.6;
G-02). Pydantic models reject unknown fields, so a misspelt or extra field is a schema violation."""

import re
from datetime import datetime, timezone
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

from .config import AGENT_IDS, TRIGGERS

ID_PATTERNS = {"meterId": r"MTR-\d{4}", "assetId": r"(TR|FD)-\d{2}", "customerId": r"CUS-[0-9A-F]{4,16}"}
PROPOSAL_TYPES = ("LOSS_INVESTIGATION", "THEFT_CASE_CANDIDATE", "LOW_CREDIT_NOTICE", "DISCONNECT_NOTICE", "DISCONNECT",
                  "RECONNECT", "OUTAGE_DISPATCH", "COLLECTION_MESSAGE")
EVIDENCE_KINDS = ("energy_balance", "meter_series", "meter_events", "theft_features", "area_candidates",
                  "prepaid_status", "arrears", "outage_cluster", "policy")
LANGUAGES = ("en", "hi", "ja")


class _Strict(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class Target(_Strict):
    meterId: str | None = None
    assetId: str | None = None
    customerId: str | None = None

    @model_validator(mode="after")
    def _ids(self):
        for key, pattern in ID_PATTERNS.items():
            value = getattr(self, key)
            if value is not None and not re.fullmatch(pattern, value):
                raise ValueError(f"{key} has an unknown format")
        return self

    def ids(self) -> dict[str, str]:
        return {k: v for k, v in self.model_dump().items() if v}


def _utc(value: datetime) -> datetime:
    if value.tzinfo is None:
        raise ValueError("must carry a time zone (UTC)")
    return value.astimezone(timezone.utc)


class RunRequest(_Strict):
    """C3. dataTime is the data clock of the launch (accelerated mode runs ahead of the wall clock; D-10)."""
    agent: Literal[AGENT_IDS]
    trigger: Literal[TRIGGERS]
    target: Target = Field(default_factory=Target)
    correlationId: str = Field(pattern=r"^[A-Za-z0-9._:-]{1,128}$")
    dataTime: datetime

    _utc = field_validator("dataTime")(classmethod(lambda cls, v: _utc(v)))

    @model_validator(mode="after")
    def _target_needed(self):
        if self.trigger in ("alert", "manual") and not self.target.ids():
            raise ValueError(f"trigger {self.trigger} needs a target")
        return self


class Text(_Strict):
    en: str = Field(min_length=1, max_length=2000)
    ja: str | None = Field(default=None, max_length=2000)


class Evidence(_Strict):
    """G-03: the data a proposal rests on. id is the meter, asset or customer the data belongs to."""
    kind: Literal[EVIDENCE_KINDS]
    id: str = Field(min_length=1, max_length=64)
    from_: datetime | None = Field(default=None, alias="from")
    to: datetime | None = None
    value: float | str | None = None
    note: str | None = Field(default=None, max_length=500)

    model_config = ConfigDict(extra="forbid", populate_by_name=True)

    @field_validator("from_", "to")
    @classmethod
    def _as_utc(cls, value: datetime | None) -> datetime | None:
        if value is None:
            return None
        return value.replace(tzinfo=timezone.utc) if value.tzinfo is None else value.astimezone(timezone.utc)


class CustomerMessage(_Strict):
    """The body of the customer e-mail in one language (en, hi and ja, one each; T-73). The runner adds the subject, the
    salutation, the closing and the signature (mail.py). translationEn is no longer used (guardrail MSG refuses it)."""
    language: Literal[LANGUAGES]
    text: str = Field(min_length=1, max_length=2000)
    translationEn: str | None = Field(default=None, max_length=2000)


class InstallmentChoice(_Strict):
    """A-05 (FR-13, D-05): the agent chooses only the number of installments. The runner computes the amounts and
    checks the approved conditions (guardrail PLAN); amounts written by the model are a schema violation."""
    installments: int = Field(ge=2, le=24)


class ProposalDraft(_Strict):
    proposalType: Literal[PROPOSAL_TYPES]
    target: Target
    summary: Text
    rationale: Text
    recommendedAction: str = Field(min_length=1, max_length=500)
    evidence: list[Evidence] = Field(max_length=50)
    confidence: float = Field(ge=0, le=1)
    messages: list[CustomerMessage] = Field(default_factory=list, max_length=3)
    installmentPlan: InstallmentChoice | None = None

    def texts(self) -> list[str]:
        """Every generated text, for the Content Safety harm check (G-05)."""
        out = [self.summary.en, self.rationale.en, self.recommendedAction]
        out += [t for t in (self.summary.ja, self.rationale.ja) if t]
        for m in self.messages:
            out += [m.text] + ([m.translationEn] if m.translationEn else [])
        return out

    def shield_texts(self) -> list[str]:
        """The texts for the Prompt Shields check of the output (G-05). recommendedAction is left out: it is an
        instruction to the approver by design, which Prompt Shields flags at random as injected instructions (user
        decision 2026-11-11; the customer's free text is shielded before the model, so no attack text reaches it)."""
        out = [self.summary.en, self.rationale.en]
        out += [t for t in (self.summary.ja, self.rationale.ja) if t]
        for m in self.messages:
            out += [m.text] + ([m.translationEn] if m.translationEn else [])
        return out


class AgentOutput(_Strict):
    proposals: list[ProposalDraft] = Field(max_length=20)


def agent_output_schema() -> dict:
    """JSON schema of the agent output, for the agent definitions (structured output, T-30)."""
    return AgentOutput.model_json_schema(by_alias=True)
