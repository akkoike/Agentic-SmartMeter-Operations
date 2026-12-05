"""Role matrix of the review screen (T-89; 04 D-86 and its permission table). The expected table below is written from
D-86, not read from roles.json, so a change of the file that departs from the decision fails here."""

from datetime import datetime, timezone

import pytest
from fastapi.testclient import TestClient
from test_review import InProcessApi, LedgerView, proposal, signed_in

from ama17_propapi.clock import FixedClock
from ama17_propapi.ledger import MemoryLedger
from ama17_propapi.service import ProposalService
from ama17_review.app import create_app
from ama17_review.areas import MemoryRuns
from ama17_review.identity import ROLE_COOKIE

A, B, C, D, E, F, G = ("ControlRoom.Approver", "HeadEnd.Operator", "Field.Dispatcher", "EnergyAudit.Approver",
                       "Vigilance.Approver", "Collections.Approver", "ConsumerProtection.Admin")
ROLES = (A, B, C, D, E, F, G)
# D-86 permission table: page -> (roles that may look, the role that approves)
TABLE = {
    "energy": ({A, B, D, E}, D),
    "theft": ({B, C, D, E, G}, E),
    "prepaid": ({A, B, C, F, G}, B),
    "outage": ({A, B, C}, A),
    "collections": ({F, G}, F),
}
SETTINGS = {D: "reconciliation", G: "protection"}
AGENT = {"energy": ("A-01", "LOSS_INVESTIGATION", "L4"), "theft": ("A-02", "THEFT_CASE_CANDIDATE", "L2"),
         "prepaid": ("A-03", "LOW_CREDIT_NOTICE", "L3"), "outage": ("A-04", "OUTAGE_DISPATCH", "L3"),
         "collections": ("A-05", "COLLECTION_MESSAGE", "L3")}
NOW = datetime(2026, 11, 3, 7, 0, tzinfo=timezone.utc)


def pid(page):
    return f"PRP-20261103-{list(AGENT).index(page) + 1:012X}"


def item(page):
    agent, kind, autonomy = AGENT[page]
    p = proposal(list(AGENT).index(page) + 1, kind, autonomy, "single")
    p.update(agentId=agent)
    return p


def build(role_switch=False):
    ledger = MemoryLedger()
    for page in AGENT:
        ledger.add(item(page))
    api = InProcessApi(ProposalService(ledger, FixedClock(datetime(2026, 11, 3, 8, 0, tzinfo=timezone.utc))))
    app = create_app(LedgerView(ledger), api, now=lambda: NOW, runs=MemoryRuns([]), role_switch=role_switch)
    return TestClient(app), ledger, api


def headers(role):
    return signed_in(role, oid="0a0b0c0d-1111-4222-8333-44445555%04d" % ROLES.index(role), upn=f"{role.lower()}@contoso.example")


@pytest.fixture
def env():
    return build()


# ---- the matrix: 7 roles x 7 pages x look / decide ------------------------------------------------------------------

@pytest.mark.parametrize("role", ROLES)
@pytest.mark.parametrize("page", [*TABLE, "inbox", "settings"])
def test_who_may_open_each_page(env, role, page):
    client, _, _ = env
    if page == "inbox":
        expected = 200
    elif page == "settings":
        expected = 200 if role in SETTINGS else 403
    else:
        expected = 200 if role in TABLE[page][0] else 403
    assert client.get(f"/{page}", headers=headers(role)).status_code == expected


@pytest.mark.parametrize("role", ROLES)
@pytest.mark.parametrize("page", TABLE)
def test_who_may_open_a_detail_even_with_its_direct_url(env, role, page):
    client, _, _ = env
    response = client.get(f"/{page}/proposals/{pid(page)}", headers=headers(role))
    assert response.status_code == (200 if role in TABLE[page][0] else 403)
    if response.status_code == 200:
        assert ("Your decision" in response.text) == (role == TABLE[page][1])


@pytest.mark.parametrize("role", ROLES)
@pytest.mark.parametrize("page", TABLE)
def test_only_the_approving_role_can_decide(env, role, page):
    client, ledger, api = env
    response = client.post(f"/{page}/proposals/{pid(page)}/decision", headers=headers(role), follow_redirects=False,
                           data={"decision": "reject", "reason": "Checked.", "etag": '"1"'})
    if role == TABLE[page][1]:
        assert response.status_code == 303 and ledger.get(pid(page)).proposal["status"] == "rejected"
        (call,) = api.calls
        assert call[1]["operator"]["actingRole"] == role and call[1]["operator"]["page"] == page
    else:
        assert response.status_code == 403 and api.calls == [] and ledger.get(pid(page)).proposal["status"] == "pending_review"


@pytest.mark.parametrize("role", ROLES)
def test_the_inbox_lists_what_the_role_approves(env, role):
    client, _, _ = env
    page = client.get("/inbox", headers=headers(role)).text
    for key, (_, approver) in TABLE.items():
        assert (pid(key) in page) == (role == approver), key
    if role in (C, G):
        assert "does not approve suggestions" in page


@pytest.mark.parametrize("role", ROLES)
def test_the_navigation_shows_only_the_pages_the_role_may_open(env, role):
    client, _, _ = env
    nav = client.get("/inbox", headers=headers(role)).text.split('<nav class="nav">', 1)[1].split("</nav>", 1)[0]
    assert 'href="/inbox"' in nav and ('href="/settings"' in nav) == (role in SETTINGS)
    for key, (viewers, _) in TABLE.items():
        assert (f'href="/{key}"' in nav) == (role in viewers), key


@pytest.mark.parametrize("role", ROLES)
def test_only_vigilance_may_start_s7(env, role):
    client, _, _ = env
    status = client.post("/theft/areas/TR-04/investigate", headers=headers(role), follow_redirects=False).status_code
    # Vigilance passes the role check and stops at the missing launcher (503); everyone else is refused (403).
    assert status == (503 if role == E else 403)


# ---- rules and change proposals -------------------------------------------------------------------------------------

def test_energy_audit_sees_the_reconciliation_rules_and_records_a_proposal(env):
    client, _, api = env
    page = client.get("/settings", headers=headers(D)).text
    assert "Loss rate above which an area is recorded" in page and "0.1" in page and "Days of advance notice" not in page
    assert "loss_threshold" not in page.split("<form", 1)[0]  # plain words only; the key is the form value
    response = client.post("/settings/proposals", headers=headers(D), follow_redirects=False,
                           data={"item": "loss_threshold", "proposedValue": "0.12", "reason": "Fewer false alarms."})
    assert response.status_code == 303 and "recorded" in response.headers["location"]
    (body,) = api.settings
    assert body["scope"] == "reconciliation" and body["currentValue"] == "0.1" and body["operator"]["actingRole"] == D
    path, doc = api.service.ledger.audit[-1]
    assert path.startswith("settings/") and doc["proposedValue"] == "0.12"


def test_consumer_protection_sees_the_protection_rules_only(env):
    client, _, api = env
    page = client.get("/settings", headers=headers(G)).text
    assert "Days of advance notice before a disconnection" in page and "Loss rate above which" not in page
    for code in ("LOW_CREDIT_NOTICE", "PREPAID_CHOICE", "SATURDAY", "noticeDays"):
        assert code not in page.split("<form", 1)[0], code  # plain words for the officer (user's request 2026-11-09)
    assert "Low balance reminder to the customer" in page and "18:00 to 08:00" in page
    response = client.post("/settings/proposals", headers=headers(G),
                           data={"item": "loss_threshold", "proposedValue": "0.2", "reason": "x"})
    assert response.status_code == 403 and api.settings == []  # outside G's scope
    response = client.post("/settings/proposals", headers=headers(D),
                           data={"item": "noticeDays", "proposedValue": "10", "reason": "x"})
    assert response.status_code == 403 and api.settings == []  # outside D's scope


@pytest.mark.parametrize("role", [A, B, C, E, F])
def test_other_roles_cannot_propose_rule_changes(env, role):
    client, _, api = env
    response = client.post("/settings/proposals", headers=headers(role),
                           data={"item": "noticeDays", "proposedValue": "10", "reason": "x"})
    assert response.status_code == 403 and api.settings == []


# ---- one role per person without the switch; the demo switch ---------------------------------------------------------

def test_without_the_switch_two_roles_are_refused_and_there_is_no_role_page(env):
    client, _, _ = env
    both = signed_in(B, E)
    for path in ("/inbox", "/prepaid", "/theft", "/settings"):
        response = client.get(path, headers=both)
        assert response.status_code == 403 and "more than one role" in response.text
    assert client.get("/role", headers=headers(B)).status_code == 404
    assert client.post("/role", headers=headers(B), data={"role": B}).status_code == 404


def test_roles_outside_the_seven_or_a_broken_header_give_no_access(env):
    client, _, _ = env
    assert client.get("/inbox", headers=signed_in("Admin", "Reader")).status_code == 403
    broken = headers(B) | {"x-ms-client-principal": "not-base64!"}
    assert client.get("/inbox", headers=broken).status_code == 403
    no_claims = headers(B) | {"x-ms-client-principal": "eyJjbGFpbXMiOiAxfQ=="}  # {"claims": 1}
    assert client.get("/inbox", headers=no_claims).status_code == 403
    assert client.get("/inbox", headers=signed_in(B, "Admin")).status_code == 200  # unknown values are ignored


def test_the_role_comes_from_the_token_not_from_a_cookie_without_the_switch(env):
    client, _, _ = env
    client.cookies.set(ROLE_COOKIE, E)
    assert client.get("/theft", headers=headers(A)).status_code == 403  # the cookie is not read at all


def test_with_the_switch_nothing_is_shown_before_a_role_is_chosen():
    client, _, api = build(role_switch=True)
    every = signed_in(*ROLES)
    page = client.get("/inbox", headers=every).text
    assert "Choose the role you act as" in page and pid("prepaid") not in page and "No role chosen (demo role switch)" in page
    assert client.get("/prepaid", headers=every).status_code == 403
    response = client.post(f"/prepaid/proposals/{pid('prepaid')}/decision", headers=every,
                           data={"decision": "approve", "reason": "x", "etag": '"1"'})
    assert response.status_code == 403 and api.calls == []


def test_with_the_switch_the_user_acts_as_one_role_from_the_token_and_the_record_says_so():
    client, ledger, api = build(role_switch=True)
    every = signed_in(*ROLES)
    page = client.get("/role", headers=every).text
    assert page.count('name="role"') == 7 and "Demo only" in page
    response = client.post("/role", headers=every, data={"role": B}, follow_redirects=False)
    assert response.status_code == 303 and f"{ROLE_COOKIE}={B}" in response.headers["set-cookie"]
    assert "httponly" in response.headers["set-cookie"].lower()
    client.cookies.set(ROLE_COOKIE, B)
    inbox = client.get("/inbox", headers=every).text
    assert "Acting as B Head-end operations (demo role switch)" in inbox and pid("prepaid") in inbox and pid("theft") not in inbox
    assert client.get("/collections", headers=every).status_code == 403  # B may not look at collections
    response = client.post(f"/prepaid/proposals/{pid('prepaid')}/decision", headers=every, follow_redirects=False,
                           data={"decision": "approve", "reason": "Balance checked.", "etag": '"1"'})
    assert response.status_code == 303
    by = ledger.get(pid("prepaid")).proposal["approvedBy"]
    assert by["actingRole"] == B and by["roleSwitch"] is True and by["page"] == "prepaid"
    assert by["objectId"] == every["x-ms-client-principal-id"]  # the real person stays in the record


def test_with_the_switch_a_role_not_in_the_token_cannot_be_chosen_or_forged():
    client, _, api = build(role_switch=True)
    only_b = headers(B)
    assert client.post("/role", headers=only_b, data={"role": E}).status_code == 403
    client.cookies.set(ROLE_COOKIE, E)  # edited cookie: E is not in the token
    assert "No role chosen" in client.get("/inbox", headers=only_b).text
    assert client.get("/theft", headers=only_b).status_code == 403
    response = client.post(f"/theft/proposals/{pid('theft')}/decision", headers=only_b,
                           data={"decision": "approve", "reason": "x", "etag": '"1"'})
    assert response.status_code == 403 and api.calls == []


def test_the_switch_is_off_unless_the_setting_says_true():
    from ama17_review.identity import role_switch_enabled

    assert role_switch_enabled({}) is False and role_switch_enabled({"AMA17_ROLE_SWITCH": "TRUE"}) is True
    assert role_switch_enabled({"AMA17_ROLE_SWITCH": "1"}) is False and role_switch_enabled({"AMA17_ROLE_SWITCH": "yes"}) is False


# ---- the permission file: one file for the screen and the API, failing closed; the rule copies ----------------------

def test_the_screen_and_the_api_read_the_same_file():
    import hashlib

    from ama17_propapi.roles import roles_file as api_file
    from ama17_review.access import roles_file as screen_file

    assert hashlib.sha256(screen_file().read_bytes()).digest() == hashlib.sha256(api_file().read_bytes()).digest()


@pytest.mark.parametrize("damage", ["unknown approver", "unknown viewer", "approver cannot look", "missing pages",
                                    "unknown s7 role", "missing settings"])
def test_an_inconsistent_permission_file_does_not_load(tmp_path, damage):
    import json

    from ama17_propapi.roles import RoleRules, roles_file
    from ama17_review.access import Access

    data = json.loads(roles_file().read_text(encoding="utf-8"))
    if damage == "unknown approver":
        data["approverByType"]["DISCONNECT"] = "Everyone"
    elif damage == "unknown viewer":
        data["pages"]["outage"]["view"].append("Guest")
    elif damage == "approver cannot look":
        data["pages"]["outage"]["approve"] = [F]
    elif damage == "missing pages":
        del data["pages"]
    elif damage == "unknown s7 role":
        data["s7Launch"] = ["Admin"]
    else:
        del data["settings"]
    path = tmp_path / "roles.json"
    path.write_text(json.dumps(data), encoding="utf-8")
    with pytest.raises(ValueError):
        Access.load(path)
    if damage in ("unknown approver", "missing settings"):
        with pytest.raises(ValueError):
            RoleRules.load(path)


def test_the_rule_copies_match_their_sources():
    import json
    import sys
    from pathlib import Path

    from ama17_review.settings import protection_rules, reconciliation_rules

    repo = Path(__file__).resolve().parents[3]
    sys.path.insert(0, str(repo / "src" / "fabric"))
    from ama17_daily.config import DailyConfig

    daily = DailyConfig()
    shown = {key: value for key, _, value in reconciliation_rules().items}
    assert shown == {k: str(getattr(daily, k)) for k in ("loss_threshold", "deterioration_points", "baseline_days",
                                                         "min_baseline_days")}
    rules = json.loads((repo / "src" / "agentrun" / "config" / "rules.json").read_text(encoding="utf-8"))
    protection = protection_rules()
    assert protection.version == rules["version"] and [k for k, _, _ in protection.items] == list(rules["default"])
    assert protection.value_of("noticeDays") == str(rules["default"]["noticeDays"])


# ---- the old URLs and the hand-off -------------------------------------------------------------------------------------

def test_the_old_urls_are_forwarded(env):
    client, _, _ = env
    assert client.get("/", follow_redirects=False).headers["location"] == "/inbox"
    old = client.get(f"/proposals/{pid('outage')}", follow_redirects=False)
    assert old.headers["location"] == f"/outage/proposals/{pid('outage')}"
    response = client.post(f"/proposals/{pid('outage')}/decision", follow_redirects=False)
    assert response.status_code == 307 and response.headers["location"] == f"/outage/proposals/{pid('outage')}/decision"


def test_the_field_office_follows_the_hand_off_to_dispatch_but_cannot_decide(env):
    client, ledger, _ = env
    client.post(f"/outage/proposals/{pid('outage')}/decision", headers=headers(A),
                data={"decision": "approve", "reason": "Crew available.", "etag": '"1"'})
    assert ledger.get(pid("outage")).proposal["status"] == "published"
    page = client.get(f"/outage/proposals/{pid('outage')}", headers=headers(C)).text
    assert "Hand-off to dispatch" in page and "Handed over to the field system" in page and "Your decision" not in page
    assert "never operates" in page and "as A Control room" in page
