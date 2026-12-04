"""Pre-filtering (design doc 7.5.2 step 2; 03 D-64, 04 D-29, D-66 (f), D-67): deterministic calculations on Gold decide
which targets an agent runs for and which proposal types it may make. The agent receives the candidates and their
facts only, never every meter, and never computes the numbers (FR-09).

  A-01  areas whose loss rate deteriorated (Gold `deteriorated`); the absolute threshold is recorded only (L4 record)
  A-02  D-29: two of three signs (tamper events, consumption drop, area loss over the threshold) with at least one
        meter-level sign; peerRatio counts as a meter-level sign only when a person starts the run (trigger=manual, S7);
        for an area (S7) only the top `areaTop` (<= 20) candidates in the get_area_candidates order, with an area summary
  A-03  the common rules (rules.py): allowed proposal types per customer, G-04 exclusions before the run
  A-04  the transformer of the outage alert (or of the alert's meter) with at least `outageMinMeters` meters out now;
        the cluster, scope and dispatch priority are computed here
  A-05  postpaid customers with arrears whose last reminder is older than the reminder interval (data time), with the
        billing history and the installment options inside the approved conditions (collection.py)
"""

from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal

from . import collection, dispatch, notices
from .config import Settings
from .ports import Catalog, GoldReader, ProposalStore
from .rules import DISCONNECT, DISCONNECT_NOTICE, RECONNECT, Policy, PrepaidState, prepaid_decision
from .tools import MAX_TOP, area_order, out_meters, outage_aggregate

OPEN = ("pending_review", "approved", "published", "received")
DELIVERED = ("published", "received", "executed")


@dataclass
class Candidate:
    target: dict[str, str]
    priority: float  # higher runs first; the limits cut from the bottom
    context: dict  # facts from Gold given to the agent
    allowed_types: frozenset[str]
    excluded: dict[str, str] = field(default_factory=dict)  # proposal type -> rule (shown with the proposal)
    untrusted: list[str] = field(default_factory=list)  # free text from the customer side, checked by Prompt Shields
    state: PrepaidState | None = None


@dataclass
class Prefiltered:
    candidates: list[Candidate]
    record: dict  # counts and, for A-01, the reconciliation result (recorded without approval, L4)


def _r(value, digits: int = 4):
    return round(value, digits) if isinstance(value, float) else value


def _in_target(row: dict, target: dict[str, str], keys: tuple[str, ...]) -> bool:
    return all(row.get(k) == v for k, v in target.items() if k in keys) if target else True


def _parse(value) -> datetime | None:
    if value is None or isinstance(value, datetime):
        return value
    return datetime.fromisoformat(str(value).replace("Z", "+00:00"))


def loss_reconciliation(reader: GoldReader, day: date, target: dict[str, str]) -> Prefiltered:
    rows = [r for r in reader.energy_balance(day) if not target.get("assetId") or r["assetId"] == target["assetId"]]
    record = {"goldDate": rows[0]["date"].isoformat() if rows else None, "assets": len(rows), "thresholdExceeded": sorted(r["assetId"] for r in rows if r.get("thresholdExceeded")),
              "deteriorated": sorted(r["assetId"] for r in rows if r.get("deteriorated")),
              "lossRates": {r["assetId"]: _r(r["lossRate"]) for r in rows if r.get("lossRate") is not None}}
    candidates = [Candidate(
        target={"assetId": r["assetId"]}, priority=float(r.get("deteriorationPoints") or 0),
        context={k: _r(r.get(k)) for k in ("assetId", "assetType", "suppliedKWh", "meteredKWh", "lossKWh", "lossRate",
                                           "baselineLossRate", "deteriorationPoints", "thresholdExceeded")} | {"date": day.isoformat()},
        allowed_types=frozenset({"LOSS_INVESTIGATION"})) for r in rows if r.get("deteriorated")]
    return Prefiltered(sorted(candidates, key=lambda c: -c.priority), record)


def theft_signs(row: dict, settings: Settings, manual: bool) -> list[str]:
    p = settings.prefilter
    signs = []
    if (row.get("tamperEvents") or 0) > 0:
        signs.append("tamperEvents")
    if row.get("consumptionRatio") is not None and row["consumptionRatio"] < p["dropRatio"]:
        signs.append("consumptionDrop")
    if manual and row.get("peerRatio") is not None and row["peerRatio"] < p["peerRatio"]:
        signs.append("lowPeerRatio")
    if row.get("zoneLossRate") is not None and row["zoneLossRate"] > p["lossThreshold"]:
        signs.append("areaLoss")
    return signs


def area_top(settings: Settings) -> int:
    """N of the area investigation (S7; D-67 (c)): the setting `prefilter.areaTop`, never above the tool limit (20)."""
    return max(1, min(int(settings.prefilter.get("areaTop", MAX_TOP)), MAX_TOP))


def theft_candidates(reader: GoldReader, day: date, target: dict[str, str], settings: Settings, manual: bool,
                     store: ProposalStore | None = None) -> Prefiltered:
    """A-02. For an area target (assetId; the S7 investigation a person starts, D-67 (c)) the meters are ranked in the
    order of get_area_candidates, only the top N candidates are run, and each run gets an area summary (`facts.area`)
    besides the facts of its meter; the agent never receives every meter of the area. In an area investigation a meter
    that already has an open theft candidate is not run again (it would only be skipped as a duplicate after using a
    run slot and tokens; e.g. MTR-0181 when S7 on TR-04 is run again)."""
    scope = {"meterId": target["meterId"]} if "meterId" in target else (
        {"transformerId": target["assetId"]} if "assetId" in target else {})
    rows = [r for r in reader.theft_features(day) if _in_target(r, scope, ("meterId", "transformerId"))]
    area = "assetId" in target and "meterId" not in target
    candidates, already_open = [], []
    for r in (area_order(rows) if area else rows):
        signs = theft_signs(r, settings, manual)
        if len(signs) >= 2 and set(signs) - {"areaLoss"}:
            if area and store is not None and any(p["proposalType"] == "THEFT_CASE_CANDIDATE"
                                                  for p in store.find(r["meterId"], OPEN)):
                already_open.append(r["meterId"])
                continue
            candidates.append(Candidate(
                target={"meterId": r["meterId"]}, priority=float(r.get("score") or 0),
                context={k: _r(r.get(k)) for k in ("meterId", "transformerId", "tamperEvents", "consumptionRatio",
                                                   "peerRatio", "zoneLossRate", "score")} | {"date": day.isoformat(), "signs": signs},
                allowed_types=frozenset({"THEFT_CASE_CANDIDATE"})))
    record = {"meters": len(rows), "matched": len(candidates) + len(already_open), "openProposal": already_open}
    if not area:
        return Prefiltered(sorted(candidates, key=lambda c: -c.priority), record)
    top = area_top(settings)
    kept, cut = candidates[:top], candidates[top:]
    signs: dict[str, int] = {}
    for c in candidates:
        for s in c.context["signs"]:
            signs[s] = signs.get(s, 0) + 1
    zone = next((r["zoneLossRate"] for r in rows if r.get("zoneLossRate") is not None), None)
    summary = {"assetId": target["assetId"], "date": day.isoformat(),
               "metersInArea": len(rows), "zoneLossRate": _r(zone), "candidatesInArea": len(candidates),
               "top": top, "passedToAgent": len(kept), "signCounts": dict(sorted(signs.items()))}
    for rank, c in enumerate(kept, start=1):
        c.context["area"] = summary | {"rank": rank}
        c.priority = float(len(kept) - rank)  # the area order also decides which runs the daily limit keeps
    record |= {"area": summary, "notRunAboveTop": [c.target["meterId"] for c in cut]}
    return Prefiltered(kept, record)


def prepaid_state(row: dict, store: ProposalStore) -> PrepaidState:
    customer = row["customerId"]
    delivered = store.find(customer, DELIVERED)
    notices = [_parse(p["dataTime"]) for p in delivered if p["proposalType"] == DISCONNECT_NOTICE]
    switches = sorted((_parse(p["dataTime"]), p["proposalType"]) for p in store.find(customer, ("executed",))
                      if p["proposalType"] in (DISCONNECT, RECONNECT))
    flag = row.get("vulnerableFlag")
    return PrepaidState(customer_id=customer, meter_id=row["meterId"], vulnerable=None if flag is None else bool(flag),
                        consent=list(row.get("consent") or []), time_zone=row.get("timeZone") or None,
                        balance=row.get("balance"), days_left=row.get("daysLeft"),
                        notice_at=max(notices) if notices else None,
                        disconnected=bool(switches) and switches[-1][1] == DISCONNECT,
                        open_types=frozenset(p["proposalType"] for p in store.find(customer, OPEN)))


def _customer_rows(rows: list[dict], target: dict[str, str], catalog: Catalog) -> list[dict]:
    """Rows of the target customer or meter; an area target (assetId) means the meters of that transformer or feeder."""
    if "assetId" in target:
        meters = {m.meter_id for m in catalog.meters.values() if target["assetId"] in (m.transformer_id, m.feeder_id)}
        rows = [r for r in rows if r.get("meterId") in meters]
    return [r for r in rows if _in_target(r, target, ("meterId", "customerId"))]


def prepaid_candidates(reader: GoldReader, store: ProposalStore, data_time: datetime, target: dict[str, str],
                       policy: Policy) -> Prefiltered:
    rows = _customer_rows(reader.prepaid_status(), target, reader.catalog())
    candidates, excluded = [], {}
    for r in rows:
        state = prepaid_state(r, store)
        decision = prepaid_decision(state, data_time, policy)
        if decision.excluded:
            excluded[r["customerId"]] = decision.rules_applied()
        if not decision.allowed:
            continue
        customer = reader.customer(r["customerId"]) or {}
        candidates.append(Candidate(
            target={"customerId": r["customerId"], "meterId": r["meterId"]},
            priority=-(r["daysLeft"] if r.get("daysLeft") is not None else 0.0),
            context={"customerId": r["customerId"], "meterId": r["meterId"], "balance": _r(r.get("balance")),
                     "daysLeft": _r(r.get("daysLeft")), "vulnerableFlag": state.vulnerable, "timeZone": state.time_zone,
                     "preferredLanguage": r.get("preferredLanguage"), "disconnected": state.disconnected,
                     "noticeAt": state.notice_at.isoformat() if state.notice_at else None,
                     "allowedProposalTypes": sorted(decision.allowed), "excludedByRules": decision.excluded,
                     "policy": policy.summary(), "placeholders": list(notices.FIELDS)},
            allowed_types=frozenset(decision.allowed), excluded=decision.excluded,
            untrusted=[customer["remarks"]] if customer.get("remarks") else [], state=state))
    return Prefiltered(sorted(candidates, key=lambda c: -c.priority),
                       {"customers": len(rows), "matched": len(candidates), "excludedByRules": excluded})


def _aware(value) -> datetime | None:
    """Times from the SQL endpoint come without a zone; they are UTC."""
    value = _parse(value)
    return value.replace(tzinfo=timezone.utc) if value is not None and value.tzinfo is None else value


def _outage_transformers(target: dict[str, str], catalog: Catalog) -> list[str]:
    if "meterId" in target:
        return [catalog.meters[target["meterId"]].transformer_id] if target["meterId"] in catalog.meters else []
    asset = target.get("assetId")
    return sorted({m.transformer_id for m in catalog.meters.values() if asset in (m.transformer_id, m.feeder_id)})


def outage_candidates(reader: GoldReader, data_time: datetime, target: dict[str, str], settings: Settings) -> Prefiltered:
    """A-04 (FR-12): the runner computes the outage cluster of the alert's transformer and of its feeder (the same
    calculation as get_outage_cluster), the scope and the dispatch priority; the agent explains and proposes."""
    p, catalog = settings.prefilter, reader.catalog()
    since = data_time - timedelta(minutes=int(p.get("outageLookbackMinutes", 60)))
    candidates, record = [], {"since": since.isoformat(), "transformers": {}}
    for transformer in _outage_transformers(target, catalog):
        meters = [m for m in catalog.meters.values() if m.transformer_id == transformer]
        feeder = meters[0].feeder_id
        feeder_meters = [m for m in catalog.meters.values() if m.feeder_id == feeder]
        events = reader.outage_events(sorted(m.meter_id for m in feeder_meters), since)
        by_transformer = {m.meter_id: m.transformer_id for m in feeder_meters}
        out = out_meters(events)
        per_transformer: dict[str, int] = {}
        for meter in out:
            per_transformer[by_transformer[meter]] = per_transformer.get(by_transformer[meter], 0) + 1
        mine = {m.meter_id for m in meters}
        cluster = outage_aggregate(transformer, since, sorted(mine), [e for e in events if e["meterId"] in mine])
        record["transformers"][transformer] = cluster["metersOutNow"]
        if cluster["metersOutNow"] < int(p.get("outageMinMeters", 2)):
            continue
        share = cluster["metersOutNow"] / cluster["metersInArea"]
        transformers_out = sorted(t for t, n in per_transformer.items() if n > 0)
        scope = ("FEEDER" if len(transformers_out) >= 2 else
                 "TRANSFORMER" if share >= float(p.get("outageTransformerShare", 0.5)) else "PARTIAL")
        candidates.append(Candidate(
            target={"assetId": transformer}, priority=float(sum(per_transformer.values())),
            context={"transformerId": transformer, "feederId": feeder, "dataTime": data_time.isoformat()}
            | {k: cluster[k] for k in ("since", "metersInArea", "metersOutNow", "metersOutSample", "outageEvents",
                                       "restoreEvents", "firstOutageAt", "lastEventAt")}
            | {"shareOut": round(share, 4), "feederMetersOut": sum(per_transformer.values()),
               "feederTransformersOut": [{"transformerId": t, "metersOutNow": per_transformer[t]} for t in transformers_out],
               "scope": scope, "priority": {"FEEDER": "HIGH", "TRANSFORMER": "MEDIUM"}.get(scope, "LOW"),
               "placeholders": list(dispatch.FIELDS)},
            allowed_types=frozenset({"OUTAGE_DISPATCH"})))
    record["matched"] = len(candidates)
    return Prefiltered(sorted(candidates, key=lambda c: -c.priority), record)


BILLING_COLUMNS = ("billingPeriod", "billedKWh", "billedAmount", "dueDate", "paidAmount", "daysPastDue")


def _plain(value):
    if isinstance(value, Decimal):
        return float(value)
    if isinstance(value, (date, datetime)):
        return value.isoformat()
    return _r(value)


def collection_candidates(reader: GoldReader, store: ProposalStore, data_time: datetime, target: dict[str, str],
                          settings: Settings, policy: Policy) -> Prefiltered:
    """A-05 (FR-13; 03 D-60): arrears > 0 and the last reminder older than the interval. The last reminder is the later
    of Gold `lastNoticeAt` and the data time of a delivered COLLECTION_MESSAGE; an open one skips the customer.
    The facts carry the rules in force (`policy`, as for A-03) so that policy evidence cites `facts.policy.country`
    (G-03 accepts no other policy ID; 2026-11-07)."""
    interval = timedelta(days=settings.prefilter["reminderDays"])
    t = collection.terms(settings)
    rows = _customer_rows(reader.arrears(), target, reader.catalog())
    candidates, reminded, open_ = [], 0, 0
    for r in rows:
        arrears = float(r.get("arrearsAmount") or 0)
        if arrears <= 0:
            continue
        mine = store.find(r["customerId"], OPEN + DELIVERED)
        if any(p["proposalType"] == "COLLECTION_MESSAGE" and p["status"] in OPEN for p in mine):
            open_ += 1
            continue
        sent = [_aware(p["dataTime"]) for p in mine if p["proposalType"] == "COLLECTION_MESSAGE" and p["status"] in DELIVERED]
        last = max([x for x in [_aware(r.get("lastNoticeAt"))] + sent if x is not None], default=None)
        if last is not None and data_time - last < interval:
            reminded += 1
            continue
        customer = reader.customer(r["customerId"]) or {}
        bills = sorted(reader.billing(r["customerId"]), key=lambda b: str(b.get("billingPeriod")), reverse=True)[:6]
        candidates.append(Candidate(
            target={"customerId": r["customerId"], "meterId": r["meterId"]}, priority=arrears,
            context={k: _plain(r.get(k)) for k in ("customerId", "meterId", "maxDaysPastDue", "collectionEfficiency",
                                                   "preferredLanguage", "vulnerableFlag")}
            | {"arrearsAmount": float(collection.money(arrears)), "lastReminderAt": last.isoformat() if last else None,
               "reminderIntervalDays": interval.days,
               "billingHistory": [{k: _plain(b.get(k)) for k in BILLING_COLUMNS} for b in bills],
               "installmentTerms": t.summary(), "installmentOptions": collection.options(arrears, t),
               "placeholders": list(collection.FIELDS), "policy": policy.summary()},
            allowed_types=frozenset({"COLLECTION_MESSAGE"}),
            untrusted=[customer["remarks"]] if customer.get("remarks") else []))
    return Prefiltered(sorted(candidates, key=lambda c: -c.priority),
                       {"customers": len(rows), "matched": len(candidates), "remindedWithinInterval": reminded,
                        "openReminder": open_})


def prefilter(agent_id: str, trigger: str, target: dict[str, str], data_time: datetime, reader: GoldReader,
              store: ProposalStore, settings: Settings, policy: Policy) -> Prefiltered:
    day = data_time.date() - timedelta(days=1)  # complete days only: the readers return the latest Gold day up to it
    if agent_id == "A-01":
        return loss_reconciliation(reader, day, target)
    if agent_id == "A-02":
        return theft_candidates(reader, day, target, settings, manual=trigger == "manual", store=store)
    if agent_id == "A-03":
        return prepaid_candidates(reader, store, data_time, target, policy)
    if agent_id == "A-04":
        return outage_candidates(reader, data_time, target, settings)
    return collection_candidates(reader, store, data_time, target, settings, policy)


def evidence_ids(candidate: Candidate, catalog: Catalog) -> set[str]:
    """IDs a proposal of this candidate may cite as evidence (G-03): the target and what it belongs to or contains."""
    return catalog.related(candidate.target)
