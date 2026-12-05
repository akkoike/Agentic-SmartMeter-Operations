"""Review screen (T-27; design doc 7.7; spec 5.7 F-701 to F-706; FR-15, FR-17; NFR-12, NFR-13; 04 D-46, D-48, D-86).

One URL, seven pages; what each role sees and does comes from the permission table (src/shared/roles.json, access.py)
and is checked on the server for every request (D-86 (e)):

  GET  /inbox                                 suggestions waiting for the acting role's decision (every role)
  GET  /energy | /theft | /prepaid | /outage | /collections
                                              one assistant's suggestions (A-01 to A-05) with filters (autonomy, target,
                                              status, expiry, confidence); /theft also lists the high-loss areas and the
                                              S7 investigations (T-68)
  GET  /{page}/proposals/{id}                 detail: reason, evidence chart, customer message, checks, history, hand-off
  POST /{page}/proposals/{id}/decision        one decision (approvalMode single) by the role that approves the type
  POST /bulk-approve                          bulk approval within one assistant's group, for proposals whose approval
                                              mode allows it (L3/L4 within rules)
  POST /theft/areas/{asset}/investigate       start the S7 investigation of a transformer (Vigilance only)
  GET  /settings, POST /settings/proposals    rule values (read-only copies) and change proposals recorded in WORM
  GET  /role, POST /role                      demo role switch (only when AMA17_ROLE_SWITCH=true)
  GET  /, /proposals/{id}, /areas             forwarded to the new pages (POST /proposals/{id}/decision and
  POST /areas/{asset}/investigate             /areas/{asset}/investigate are forwarded with 307)

The operator of a decision is always the signed-in user from the Easy Auth headers (identity.py) with the acting role;
a value posted by the browser is ignored. Without the headers no decision is sent. The screen is in English with UTC
and IST times. "Hand-off" is the state of an approved suggestion that the field system collects (I-05); the screen
never operates equipment (D-86 (d))."""

import logging
import os
from collections.abc import Callable
from datetime import datetime, timedelta, timezone
from html import escape
from urllib.parse import quote

from fastapi import FastAPI, Request
from fastapi.responses import HTMLResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles

from . import plain
from .access import INBOX, SETTINGS, Access
from .areas import TRANSFORMER, correlation_id, investigations, latest_reconciliation, run_request
from .data import etag
from .identity import MANY_ROLES, NOT_SIGNED_IN, ROLE_COOKIE, Principal, principal
from .settings import rules_for

log = logging.getLogger("ama17.review")

IST = timezone(timedelta(hours=5, minutes=30), "IST")
STATIC = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "static")
AGENTS = ("A-01", "A-02", "A-03", "A-04", "A-05")
STATUSES = ("pending_review", "approved", "published", "received", "executed", "failed", "rejected", "expired",
            "rejected_by_guardrail")
SINGLE_ONLY_TYPES = {"DISCONNECT_NOTICE", "DISCONNECT"}
LANGUAGE_NAMES = {"en": "English", "hi": "Hindi", "ja": "Japanese"}
BANNER = ("Demo environment: public access is limited to allowed IP addresses with Microsoft Entra ID sign-in (Easy Auth). "
          "In production the screen is reached through a private endpoint with Conditional Access.")
NAV_TITLES = {INBOX: "Waiting for me", SETTINGS: "Rules"}
ACTIVE = ' class="active"'
HANDOFF_STEPS = (("approved", "approvedAt", "Approved"), ("published", "publishedAt", "Handed over to the field system"),
                 ("received", "receivedAt", "Received by the field system"), ("executed", "executedAt", "Carried out"),
                 ("failed", "failedAt", "Could not be carried out"))


def when(text: str | None) -> str:
    """NFR-13: UTC and IST side by side."""
    if not text:
        return "-"
    try:
        t = datetime.fromisoformat(str(text).replace("Z", "+00:00"))
    except ValueError:
        return escape(str(text))
    t = t if t.tzinfo else t.replace(tzinfo=timezone.utc)
    return f"{t.astimezone(timezone.utc):%Y-%m-%d %H:%M} UTC / {t.astimezone(IST):%Y-%m-%d %H:%M} IST"


def single_only(p: dict) -> bool:
    return p.get("approvalMode") == "single" or p.get("proposalType") in SINGLE_ONLY_TYPES or p.get("autonomyLevel") == "L2"


def target_text(p: dict) -> str:
    return ", ".join(f"{k}={v}" for k, v in sorted(p.get("target", {}).items()))


STATUS_TONE = {"pending_review": "wait", "approved": "ok", "published": "ok", "received": "ok", "executed": "ok",
               "failed": "bad", "rejected": "bad", "rejected_by_guardrail": "bad", "expired": "off", "draft": "off"}


def pill(status: str | None) -> str:
    return f'<span class="pill {STATUS_TONE.get(status or "", "off")}">{escape(plain.label(plain.STATUSES, status))}</span>'


def meter(confidence) -> str:
    value = max(0.0, min(1.0, float(confidence or 0)))
    return (f'<span class="meter"><span class="bar"><span style="width:{value * 100:.0f}%"></span></span>'
            f'{value * 100:.0f}%</span>')


def evidence_chart(evidence: list[dict]) -> str:
    """Bar chart (SVG) of the numeric evidence values, labelled with kind and ID."""
    values = [(e, float(e["value"])) for e in evidence if isinstance(e.get("value"), (int, float))]
    if not values:
        return "<p>No numeric evidence to chart.</p>"
    top = max(abs(v) for _, v in values) or 1.0
    bars, height = [], 26
    for i, (e, v) in enumerate(values):
        width = 300 * abs(v) / top
        bars.append(f'<text x="0" y="{i * height + 16}" font-size="12">{escape(plain.label(plain.EVIDENCE, e["kind"]))[:34]} '
                    f'{escape(e["id"])}</text>'
                    f'<rect x="300" y="{i * height + 4}" width="{width:.1f}" height="16" fill="#0078d4"/>'
                    f'<text x="{306 + width:.1f}" y="{i * height + 16}" font-size="12">{v:g}</text>')
    return f'<svg role="img" aria-label="Values the assistant looked at" width="700" height="{len(values) * height + 6}">{"".join(bars)}</svg>'


def create_app(proposals, decisions, access: Access | None = None,
               now: Callable[[], datetime] = lambda: datetime.now(timezone.utc), trace_url: str = "", runs=None,
               launcher=None, launch_wait: float = 8.0, role_switch: bool = False) -> FastAPI:
    """access: the permission table (default: roles.json). runs: the runner's Table `runs` (areas.TableRuns) for the
    high-loss areas; launcher: areas.BackgroundLauncher for the S7 launch (None: the areas are shown but no launch).
    role_switch: the demo role switch (D-86 (h)); off unless AMA17_ROLE_SWITCH=true."""
    access = access or Access.load()
    app = FastAPI(title="AMA-17 review", docs_url=None, redoc_url=None, openapi_url=None)
    app.mount("/static", StaticFiles(directory=STATIC), name="static")
    agent_pages = tuple(access.pages)

    def page(title: str, body: str, user: Principal | None, status: int = 200, active: str = "") -> HTMLResponse:
        """Layout: top bar with the pages the acting role may open, the acting role, the demo banner and the content."""
        if user:
            initial = escape((user.upn or "?")[:1].upper())
            if user.switch:
                acting = (f'Acting as {escape(access.label(user.acting))} (demo role switch)' if user.acting
                          else "No role chosen (demo role switch)")
                role = f'<a class="role" href="/role">{acting}</a>'
            else:
                role = f'<span class="role">{escape(access.label(user.acting))}</span>'
            who = f'<span class="avatar">{initial}</span><span>{escape(user.upn)}</span>{role}'
            links = "".join(
                f'<a href="/{key}"{ACTIVE if key == active else ""}>'
                f'{escape(NAV_TITLES.get(key) or access.pages[key]["title"])}</a>'
                for key in access.visible_pages(user.acting))
        else:
            who, links = "not signed in", ""
        html = f"""<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>{escape(title)} - AMA-17 Review</title><link rel="stylesheet" href="/static/app.css"></head><body>
<header class="topbar"><div class="brand"><span class="logo">&#9889;</span>Smart Meter Operations</div>
<nav class="nav">{links}</nav>
<div class="user">{who}</div></header>
<div class="banner demo">{escape(BANNER)}</div>
<main class="wrap"><h1>{escape(title)}</h1>{body}</main></body></html>"""
        return HTMLResponse(html, status_code=status)

    def user_or_error(request: Request) -> tuple[Principal | None, HTMLResponse | None]:
        user, problem = principal(request.headers, request.cookies, access.roles, role_switch)
        if user is None:
            status = 401 if problem == NOT_SIGNED_IN else 403
            message = {NOT_SIGNED_IN: "Sign in with Microsoft Entra ID is required.",
                       MANY_ROLES: "Your account holds more than one role on this screen. Each person acts in one role only; "
                                   "ask the administrator to keep one."}.get(problem, "Your account has no role on this screen.")
            return None, page("Access denied", f"<p>{escape(message)}</p>", None, status)
        return user, None

    def allowed(request: Request, page_key: str) -> tuple[Principal | None, HTMLResponse | None]:
        """Signed in, a role chosen, and the acting role may open the page (403 otherwise, even with a direct URL)."""
        user, denied = user_or_error(request)
        if denied:
            return None, denied
        if user.acting is None:
            return None, page("Choose a role", '<div class="card"><p>Choose the role you act as first.</p>'
                                               '<p><a class="btn" href="/role">Choose a role</a></p></div>', user, 403)
        if not access.can_view(page_key, user.acting):
            return None, page("Not allowed", f"<p>{escape(access.label(user.acting))} cannot open this page.</p>", user, 403,
                              active=page_key)
        return user, None

    def detail_url(p: dict) -> str:
        return f'/{access.page_of(p) or "inbox"}/proposals/{quote(p["proposalId"], safe="")}'

    def render_list(user: Principal, items: list[dict], intro_note: str = "") -> str:
        """Suggestions grouped by assistant: each row opens its own decision; within a group, suggestions inside the
        rules can be approved together by the role that approves them (user's request 2026-11-10)."""
        def row(p: dict) -> str:
            pid_ = escape(p["proposalId"])
            waiting = p.get("status") == "pending_review"
            mine = access.decides(p, user.acting)
            box = (f'<input type="checkbox" name="ids" value="{pid_}" aria-label="Select {pid_}">'
                   f'<input type="hidden" name="etag_{pid_}" value="{escape(etag(p))}">'
                   ) if mine and waiting and not single_only(p) else ""
            mode = "One by one" if single_only(p) else '<span class="tag">Within rules</span> can be approved together'
            url = escape(detail_url(p))
            action = (f'<a class="btn" href="{url}">Review and decide</a>' if mine and waiting
                      else f'<a class="btn ghost" href="{url}">View</a>')
            return (f'<tr><td>{box}</td><td><a href="{url}"><b>'
                    f'{escape(plain.label(plain.PROPOSAL_TYPES, p.get("proposalType")))}</b></a>'
                    f'<br><span class="muted">{pid_}</span></td>'
                    f'<td>{escape(plain.target_words(p.get("target", {})))}</td>'
                    f'<td>{escape(plain.label(plain.AUTONOMY, p.get("autonomyLevel")))}</td>'
                    f'<td>{pill(p.get("status"))}</td>'
                    f'<td>{meter(p.get("confidence", 0))}</td><td class="muted">{when(p.get("expiresAt"))}</td>'
                    f'<td>{mode}</td><td>{action}</td></tr>')

        found = {str(p.get("agentId") or "") for p in items}
        sections = []
        for agent_id in AGENTS + tuple(sorted(found - set(AGENTS))):
            members = [p for p in items if str(p.get("agentId") or "") == agent_id]
            if not members:
                continue
            mine = [p for p in members if access.decides(p, user.acting) and p.get("status") == "pending_review"]
            together = [p for p in mine if not single_only(p)]
            waiting = sum(1 for p in members if p.get("status") == "pending_review")
            select_all = '<input type="checkbox" data-select-all aria-label="Select all in this group">' if together else ""
            table = (f'<table class="list"><tr><th>{select_all}</th><th>Suggestion</th><th>About</th><th>Who decides</th>'
                     '<th>Status</th><th>How sure</th><th>Expires</th><th>Approval</th><th></th></tr>'
                     + "".join(row(p) for p in members) + "</table>")
            if together:
                footer = ('<div class="bulkbar"><label>Reason (required) <textarea name="reason" required '
                          'placeholder="Why the selected suggestions of this group are approved together"></textarea></label>'
                          '<button>Approve selected in this group</button></div>')
            elif mine:
                footer = ('<p class="muted">Each suggestion in this group is decided one by one: open it, check what the assistant '
                          'looked at, and approve or reject it.</p>')
            else:
                footer = ""
            name = escape(plain.label(plain.AGENTS, agent_id) or "Other")
            sections.append(
                f'<section class="card group" id="group-{escape(agent_id)}"><div class="group-head"><h2>{name}</h2>'
                f'<span class="muted">{escape(plain.ROLES.get(agent_id, ""))}</span>'
                f'<span class="count">{len(members)} suggestions, {waiting} waiting for a decision</span></div>'
                f'<form method="post" action="/bulk-approve"><input type="hidden" name="group" value="{escape(agent_id)}">'
                f'{table}{footer}</form></section>')
        decides_here = any(access.decides(p, user.acting) for p in items)
        guide = ('Every suggestion can be decided on its own: press "Review and decide". Within one group, suggestions that '
                 'stay inside the company rules can also be selected and approved together. Possible meter tampering, '
                 'advance notices of disconnection and disconnections are always decided one by one.'
                 if decides_here else "You can look at these suggestions; another role decides them.")
        intro = f'<div class="card"><p class="muted">{len(items)} proposals</p><p class="muted">{guide}</p>{intro_note}</div>'
        script = ('<script>document.querySelectorAll("[data-select-all]").forEach(function (all) {'
                  'all.addEventListener("change", function () { all.form.querySelectorAll("input[name=ids]")'
                  '.forEach(function (box) { box.checked = all.checked; }); }); });</script>'
                  ) if any("data-select-all aria-label" in s for s in sections) else ""
        return intro + ("".join(sections) or '<div class="card"><p>No proposals match.</p></div>') + script

    @app.get("/healthz")
    def healthz() -> dict:
        return {"status": "ok"}

    @app.get("/")
    def root() -> RedirectResponse:
        return RedirectResponse("/inbox", status_code=303)

    # ---- demo role switch (D-86 (h)) ----------------------------------------------------------------------------------
    if role_switch:
        @app.get("/role", response_class=HTMLResponse)
        def choose_role(request: Request):
            user, denied = user_or_error(request)
            if denied:
                return denied
            buttons = "".join(
                f'<button name="role" value="{escape(r)}"{" disabled" if r == user.acting else ""}>{escape(access.label(r))}</button> '
                for r in sorted(user.roles, key=lambda r: access.roles[r]["letter"]))
            body = ('<div class="card"><p>Demo only: one account holds every role and acts as one role at a time. The record '
                    'of every decision keeps both you and the role you acted as. In production each person holds one role and '
                    'this switch does not exist.</p>'
                    f'<form method="post" action="/role" class="actions">{buttons}</form></div>')
            return page("Choose the role you act as", body, user)

        @app.post("/role", response_class=HTMLResponse)
        async def set_role(request: Request):
            user, denied = user_or_error(request)
            if denied:
                return denied
            chosen = str((await request.form()).get("role", ""))
            if chosen not in user.roles:
                return page("Not allowed", "<p>You do not hold that role.</p>", user, 403)
            log.info("role switch by object %s to %s", user.object_id, chosen)  # object ID and role only (D-48)
            response = RedirectResponse("/inbox", status_code=303)
            response.set_cookie(ROLE_COOKIE, chosen, httponly=True, samesite="lax", secure=request.url.scheme == "https")
            return response

    # ---- lists -----------------------------------------------------------------------------------------------------------
    @app.get("/inbox", response_class=HTMLResponse)
    def inbox(request: Request):
        user, denied = user_or_error(request)
        if denied:
            return denied
        if user.acting is None:  # role switch: nothing is listed and nothing can be decided before a role is chosen
            return page("Waiting for me", '<div class="card"><p>Choose the role you act as to see what waits for you.</p>'
                                         '<p><a class="btn" href="/role">Choose a role</a></p></div>', user, active=INBOX)
        items = [p for p in proposals.list() if p.get("status") == "pending_review" and access.decides(p, user.acting)]
        items.sort(key=lambda p: (p.get("expiresAt", ""), p["proposalId"]))
        if not items:
            note = ("Nothing waits for your decision." if any(access.can_approve_page(k, user.acting) for k in agent_pages)
                    else f"{escape(access.label(user.acting))} does not approve suggestions; open the pages above to follow them.")
            return page("Waiting for me", f'<div class="card"><p>{note}</p></div>', user, active=INBOX)
        return page("Waiting for me", render_list(user, items), user, active=INBOX)

    def agent_page(page_key: str):
        agent_id = access.pages[page_key]["agent"]
        title = access.pages[page_key]["title"]

        def view(request: Request, autonomy: str = "", status: str = "pending_review", target: str = "",
                 expiresWithinHours: str = "", minConfidence: str = "", correlationId: str = "", message: str = ""):
            user, denied = allowed(request, page_key)
            if denied:
                return denied
            items = [p for p in proposals.list() if p.get("agentId") == agent_id]
            if correlationId:  # the proposals of one launch, e.g. an S7 investigation (T-68)
                items = [p for p in items if p.get("correlationId") == correlationId]
            if autonomy:
                items = [p for p in items if p.get("autonomyLevel") == autonomy]
            if status and status != "all":
                items = [p for p in items if p.get("status") == status]
            if target:
                items = [p for p in items if target.lower() in target_text(p).lower()]
            try:
                if expiresWithinHours:
                    limit = now() + timedelta(hours=float(expiresWithinHours))
                    items = [p for p in items if datetime.fromisoformat(p["expiresAt"].replace("Z", "+00:00")) <= limit]
                if minConfidence:
                    items = [p for p in items if float(p.get("confidence", 0)) >= float(minConfidence)]
            except ValueError:
                return page(title, "<p>Invalid filter value.</p>", user, 400, active=page_key)
            items.sort(key=lambda p: (p.get("expiresAt", ""), p["proposalId"]))

            def option(name: str, values, chosen: str, blank: str | None = "Any", labels: dict | None = None) -> str:
                opts = ([f'<option value="">{blank}</option>'] if blank else []) + [
                    f'<option value="{escape(v)}"{" selected" if v == chosen else ""}>{escape((labels or {}).get(v, v))}</option>'
                    for v in values]
                return f'<label>{name} <select name="{name.lower() if name != "Status" else "status"}">{"".join(opts)}</select></label> '

            statuses = dict(plain.STATUSES) | {"all": "All"}
            filters = (f'<div class="card"><form method="get" class="filters">'
                       f'{option("Autonomy", ("L2", "L3", "L4"), autonomy, labels=plain.AUTONOMY)}'
                       f'{option("Status", STATUSES + ("all",), status, None, labels=statuses)}'
                       f'<label>Target <input name="target" value="{escape(target)}" size="12" placeholder="MTR-, CUS- or TR-"></label> '
                       f'<label>Expires within (hours) <input name="expiresWithinHours" value="{escape(expiresWithinHours)}" size="4"></label> '
                       f'<label>Min confidence <input name="minConfidence" value="{escape(minConfidence)}" size="4" placeholder="0-1"></label> '
                       + (f'<input type="hidden" name="correlationId" value="{escape(correlationId)}">' if correlationId else "")
                       + '<button>Filter</button></form>'
                       + (f'<p class="muted">Launch {escape(correlationId)} only. <a href="/{page_key}">Show all</a></p>'
                          if correlationId else "")
                       + '</div>')
            handoff = access.pages[page_key].get("handoff")
            note = (f'<p class="muted"><b>{escape(handoff)}:</b> an approved suggestion is handed over to the field system, '
                    'which collects it; set the status filter to "All" to follow it. This screen never operates '
                    'equipment.</p>' if handoff else "")
            notice = f'<p class="banner">{escape(message)}</p>' if message else ""
            body = notice + filters + render_list(user, items, note)
            if page_key == "theft":
                body += area_section(user)
            return page(title, body, user, active=page_key)

        return view

    for key in agent_pages:
        app.add_api_route(f"/{key}", agent_page(key), methods=["GET"], response_class=HTMLResponse)

    # ---- detail and decisions -----------------------------------------------------------------------------------------
    def find(page_key: str, proposal_id: str) -> dict | None:
        p = proposals.get(proposal_id)
        return p if p is not None and access.page_of(p) == page_key else None

    @app.get("/proposals/{proposal_id}")
    def old_detail(proposal_id: str):
        p = proposals.get(proposal_id)
        return RedirectResponse(detail_url(p) if p else "/inbox", status_code=303)

    @app.post("/proposals/{proposal_id}/decision")
    def old_decision(proposal_id: str):
        p = proposals.get(proposal_id)
        target = f"{detail_url(p)}/decision" if p else f"/inbox/proposals/{quote(proposal_id, safe='')}/decision"
        return RedirectResponse(target, status_code=307)

    @app.get("/{page_key}/proposals/{proposal_id}", response_class=HTMLResponse)
    def detail(request: Request, page_key: str, proposal_id: str, message: str = ""):
        user, denied = allowed(request, page_key)
        if denied:
            return denied
        p = find(page_key, proposal_id)
        if p is None:
            return page("Not found", "<p>No such proposal.</p>", user, 404, active=page_key)
        decides = "One by one" if single_only(p) else "Bulk approval allowed (within the rules)"
        facts = (f'<div class="card"><h2>At a glance</h2><table class="facts">'
                 f'<tr><th>Suggestion</th><td>{escape(plain.label(plain.PROPOSAL_TYPES, p.get("proposalType")))}</td></tr>'
                 f'<tr><th>About</th><td>{escape(plain.target_words(p.get("target", {})))}</td></tr>'
                 f'<tr><th>Prepared by</th><td>{escape(plain.label(plain.AGENTS, p.get("agentId")))}</td></tr>'
                 f'<tr><th>Who decides</th><td>{escape(plain.label(plain.AUTONOMY, p.get("autonomyLevel")))} ({decides})</td></tr>'
                 f'<tr><th>Decided by the role</th><td>{escape(access.label(access.approver_by_type.get(p.get("proposalType") or "")))}</td></tr>'
                 f'<tr><th>Status</th><td>{pill(p.get("status"))}</td></tr>'
                 f'<tr><th>How sure the assistant is</th><td>{meter(p.get("confidence", 0))}</td></tr>'
                 f'<tr><th>Data as of</th><td>{when(p.get("dataTime"))}</td></tr>'
                 f'<tr><th>Expires</th><td>{when(p.get("expiresAt"))}</td></tr></table></div>')
        reason = (f'<div class="card"><h2>Why this was suggested</h2><p class="headline">{escape(p.get("summary", {}).get("en", ""))}</p>'
                  f'<p>{escape(p.get("rationale", {}).get("en", ""))}</p>'
                  f'<p class="subtitle"><b>Recommended action:</b> {escape(p.get("recommendedAction", ""))}</p></div>')
        messages = ""
        tabs = ""
        for i, m in enumerate(p.get("messages", [])):
            lang = m.get("language", "")
            name = escape(LANGUAGE_NAMES.get(lang, lang))
            sent = ' <span class="tab-sent">Sent</span>' if m.get("preferred") else ""
            tabs += (f'<button type="button" role="tab" id="mail-tab-{i}" aria-controls="mail-{i}" '
                     f'aria-selected="{"true" if i == 0 else "false"}" tabindex="{0 if i == 0 else -1}">{name}{sent}</button>')
            mark = ('<span class="pill ok">Sent: the customer\'s language</span>' if m.get("preferred")
                    else '<span class="pill off">Same e-mail in another language</span>' if "preferred" in m else "")
            subject = f'<p class="subject"><b>Subject:</b> <span lang="{escape(lang)}">{escape(m["subject"])}</span></p>' if m.get("subject") else ""
            translation = (f'<p class="muted"><b>English translation (for you only, not sent):</b> {escape(m["translationEn"])}</p>'
                           if m.get("translationEn") else "")
            messages += (f'<div class="email" role="tabpanel" id="mail-{i}" aria-labelledby="mail-tab-{i}">'
                         f'<div class="email-head"><span class="tag">{name}</span>'
                         f'{mark}</div>{subject}<div class="email-body" lang="{escape(lang)}">{escape(m.get("text", ""))}</div>'
                         f'{translation}</div>')
        # Every version is rendered; the script turns them into language tabs (without it all versions stay visible).
        mail_script = ('<script>document.querySelectorAll("[data-mail-tabs]").forEach(function (box) {'
                       'var tabs = Array.from(box.querySelectorAll("[role=tab]"));'
                       'function show(tab) { tabs.forEach(function (t) { var on = t === tab;'
                       't.setAttribute("aria-selected", on); t.tabIndex = on ? 0 : -1;'
                       'document.getElementById(t.getAttribute("aria-controls")).hidden = !on; }); }'
                       'tabs.forEach(function (t, i) { t.addEventListener("click", function () { show(t); });'
                       't.addEventListener("keydown", function (e) { var d = e.key === "ArrowRight" ? 1 : e.key === "ArrowLeft" ? -1 : 0;'
                       'if (d) { var n = tabs[(i + d + tabs.length) % tabs.length]; show(n); n.focus(); } }); });'
                       'box.querySelector("[role=tablist]").hidden = false; box.classList.add("tabbed"); show(tabs[0]); });</script>')
        if len(p.get("messages", [])) < 2:
            tabs, mail_script = "", ""
        messages = ((f'<div class="card"{" data-mail-tabs" if tabs else ""}><h2>E-mail to the customer</h2>'
                     '<p class="muted">The customer receives the version in their own language (marked "Sent"). Switch the '
                     'tabs to read the same e-mail in another language.</p>'
                     + (f'<div class="mail-tabs" role="tablist" aria-label="E-mail language" hidden>{tabs}</div>' if tabs else "")
                     + f'{messages}</div>{mail_script}') if messages else "")
        evidence_rows = "".join(
            f'<tr><td>{escape(plain.label(plain.EVIDENCE, e.get("kind")))}</td><td>{escape(e.get("id", ""))}</td>'
            f'<td>{when(e.get("from"))}</td><td>{when(e.get("to"))}</td><td>{escape(str(e.get("value", "")))}</td>'
            f'<td>{escape(e.get("note", "") or "")}</td></tr>' for e in p.get("evidence", []))
        evidence = (f'<div class="card"><h2>What the assistant looked at</h2>{evidence_chart(p.get("evidence", []))}<table><tr><th>What</th>'
                    f'<th>Customer, meter or area</th><th>From</th><th>To</th><th>Value</th><th>Note</th></tr>{evidence_rows}</table></div>')
        checked = "".join(
            f'<tr><td>{escape(plain.label(plain.CHECKS, c.get("id")))}</td><td class="{escape(c.get("result", ""))}">'
            f'{escape(plain.label(plain.RESULTS, c.get("result")))}</td>'
            f'<td>{escape(plain.rule_text(c.get("detail", ""))) if c.get("id") in ("RULE", "G-04") else ""}</td></tr>'
            for c in p.get("guardrailsApplied", []))
        safety = p.get("safety", {})
        attack = safety.get("attackDetected")
        wording = ("No harmful wording was found, and the customer's notes did not try to manipulate the assistant."
                   if not attack and all(v < (safety.get("threshold") or 99) for v in safety.get("categories", {}).values())
                   else "The automatic wording check raised a concern; see the technical detail.")
        checks = (f'<div class="card"><h2>Checks done before this reached you</h2><table><tr><th>Check</th><th>Result</th><th>Note</th></tr>'
                  f'{checked}</table><p>{wording}</p></div>')
        guard_rows = "".join(f'<tr><td>{escape(c.get("id", ""))}</td><td class="{escape(c.get("result", ""))}">'
                             f'{escape(c.get("result", ""))}</td><td>{escape(c.get("detail", ""))}</td></tr>'
                             for c in p.get("guardrailsApplied", []))
        categories = ", ".join(f"{escape(k)} {v}" for k, v in sorted(safety.get("categories", {}).items())) or "-"
        audit = (f'<p>Agent {escape(p.get("agentId", ""))} {escape(p.get("agent", ""))}, autonomy {escape(p.get("autonomyLevel", ""))}, '
                 f'type {escape(p.get("proposalType", ""))}, target {escape(target_text(p))}, status {escape(p.get("status", ""))}</p>'
                 f'<table><tr><th>Check</th><th>Result</th><th>Detail</th></tr>{guard_rows}</table>'
                 f'<p>Content Safety severity by category: {categories}. Prompt attack detected: '
                 f'{escape(str(safety.get("attackDetected", "-")))}. Threshold: {escape(str(safety.get("threshold", "-")))}.</p>'
                 f'<table><tr><th>Evidence kind</th><th>ID</th></tr>'
                 + "".join(f'<tr><td>{escape(e.get("kind", ""))}</td><td>{escape(e.get("id", ""))}</td></tr>' for e in p.get("evidence", []))
                 + '</table>')
        model = p.get("model", {})
        trace = escape(p.get("traceId", ""))
        trace_link = f'<a href="{escape(trace_url.format(traceId=trace))}">{trace}</a>' if trace_url and trace else trace or "-"
        run = (f'<h2>Run</h2><p>Agent {escape(model.get("agentName", ""))} version {escape(str(model.get("agentVersion", "")))}, '
               f'prompt {escape(model.get("promptVersion", ""))}, model {escape(model.get("model", ""))}, '
               f'run {escape(p.get("runId", ""))}, trace {trace_link}</p>')
        history_rows = []
        for h in p.get("history", []):
            by = h.get("by")
            role = access.label(by.get("actingRole")) if isinstance(by, dict) and by.get("actingRole") else ""
            by = by.get("upn") or by.get("system") or by.get("objectId") if isinstance(by, dict) else by
            history_rows.append(f'<tr><td>{escape(plain.label(plain.STATUSES, h.get("status")))}</td><td>{when(h.get("at"))}</td>'
                                f'<td>{escape(str(by or ""))}{f"<br><span class=muted>as {escape(role)}</span>" if role else ""}</td>'
                                f'<td>{escape(h.get("reason", "") or "")}</td></tr>')
        history = ('<div class="card"><h2>Record of decisions (kept and cannot be altered)</h2><table><tr><th>Step</th><th>When</th><th>By</th>'
                   '<th>Reason</th></tr>' + "".join(history_rows) + "</table></div>")
        handoff = access.pages[page_key].get("handoff")
        handoff_card = ""
        if handoff:
            steps = "".join(f'<tr><td>{escape(label)}</td><td>{when(p.get(field))}</td></tr>'
                            for status, field, label in HANDOFF_STEPS if p.get(field))
            handoff_card = (f'<div class="card"><h2>{escape(handoff)}</h2><p class="muted">After approval the field system '
                            'collects the suggestion and reports back. This screen shows the hand-off only and never operates '
                            'equipment.</p>'
                            + (f'<table class="facts">{steps}</table>' if steps else "<p>Not approved yet.</p>") + '</div>')
        decision = ""
        if access.decides(p, user.acting) and p.get("status") == "pending_review":
            decision = (f'<div class="card decision"><h2>Your decision</h2>'
                        f'<form method="post" action="{escape(detail_url(p))}/decision">'
                        f'<input type="hidden" name="etag" value="{escape(etag(p))}">'
                        '<label>Reason (required) <textarea name="reason" required '
                        'placeholder="What you checked and why you decided"></textarea></label>'
                        '<div class="actions"><button name="decision" value="approve">Approve</button> '
                        '<button name="decision" value="reject">Reject</button></div></form></div>')
        technical = ('<details><summary>Technical detail (for IT and audit)</summary>'
                     + audit + run.replace("<h2>", "<h3>").replace("</h2>", "</h3>") + "</details>")
        notice = f'<p class="banner">{escape(message)}</p>' if message else ""
        main = reason + messages + evidence + checks + history
        return page(f"Proposal {proposal_id}",
                    f'{notice}<div class="layout"><div>{main}</div><aside class="side">{facts}{decision}{handoff_card}</aside></div>'
                    f'{technical}', user, active=page_key)

    @app.post("/{page_key}/proposals/{proposal_id}/decision", response_class=HTMLResponse)
    async def decide(request: Request, page_key: str, proposal_id: str):
        user, denied = allowed(request, page_key)
        if denied:
            return denied
        p = find(page_key, proposal_id)
        if p is None:
            return page("Not found", "<p>No such proposal.</p>", user, 404, active=page_key)
        if not access.decides(p, user.acting):
            return page("Not allowed", f"<p>{escape(access.label(user.acting))} does not decide this suggestion.</p>", user, 403,
                        active=page_key)
        form = await request.form()
        decision, reason, tag = form.get("decision", ""), (form.get("reason") or "").strip(), form.get("etag", "")
        if decision not in ("approve", "reject") or not reason:
            return page("Reason required", "<p>Choose approve or reject and enter a reason.</p>", user, 400, active=page_key)
        status, reply = decisions.decide(proposal_id, {"decision": decision, "reason": reason,
                                                       "operator": user.operator(page_key), "approvalMode": "single"}, tag)
        if status != 200:
            return page("Decision not recorded", f"<p>The proposal API answered {status}: {escape(str(reply.get('error', '')))}</p>",
                        user, status if status in (400, 403, 404, 409, 412, 428) else 502, active=page_key)
        done = "Approved and handed over." if decision == "approve" else "Rejected."
        return RedirectResponse(f"{detail_url(p)}?message={quote(done)}", status_code=303)

    @app.post("/bulk-approve", response_class=HTMLResponse)
    async def bulk(request: Request):
        user, denied = user_or_error(request)
        if denied:
            return denied
        form = await request.form()
        reason, ids, group = (form.get("reason") or "").strip(), form.getlist("ids"), form.get("group", "")
        page_key = access.page_of_agent(group)
        if user.acting is None or not access.can_approve_page(page_key, user.acting):
            return page("Not allowed", "<p>This role does not approve the suggestions of this group.</p>", user, 403)
        if not reason or not ids:
            return page("Reason required", "<p>Select proposals and enter a reason.</p>", user, 400, active=page_key)
        results = []
        for proposal_id in ids:
            p = proposals.get(proposal_id)
            if p is None:
                results.append((proposal_id, "not found"))
            elif p.get("agentId") != group:
                results.append((proposal_id, "refused: not in the group that was approved"))
            elif not access.decides(p, user.acting):
                results.append((proposal_id, "refused: this role does not decide it"))
            elif single_only(p):
                results.append((proposal_id, "refused: approve this proposal one by one"))
            else:
                status, reply = decisions.decide(proposal_id, {"decision": "approve", "reason": reason,
                                                               "operator": user.operator(page_key), "approvalMode": "bulk"},
                                                 form.get(f"etag_{proposal_id}", etag(p)))
                results.append((proposal_id, "approved" if status == 200 else f"HTTP {status}: {reply.get('error', '')}"))
        rows = "".join(f'<tr><td>{escape(i)}</td><td>{escape(r)}</td></tr>' for i, r in results)
        refused = all(r.startswith("refused") for _, r in results)
        # Nothing selected may be approved in bulk (L2 such as the S7 theft candidates, disconnect notices, disconnections):
        # the whole request is refused, as the proposal API does (403).
        return page("Bulk approval", f'<div class="card"><table class="list"><tr><th>Proposal</th><th>Result</th></tr>{rows}</table>'
                    f'<p><a href="{escape(f"/{quote(page_key)}#group-{quote(group)}")}">Back to the suggestions</a></p></div>', user,
                    403 if refused else 200, active=page_key)

    # ---- high-loss areas and the S7 investigation on /theft (T-68; D-86 (a)(c)) ----------------------------------------
    def area_section(user: Principal) -> str:
        if runs is None:
            return '<div class="card"><h2>High-loss areas</h2><p>The run records are not configured.</p></div>'
        launches = runs.launches()
        recon = latest_reconciliation(launches)
        found = investigations(launches, runs.running())
        last = {}
        for i in found:
            last.setdefault(i.asset_id, i)
        can_launch = user.acting in access.s7_launch
        intro = ('<div class="card"><h2>High-loss areas</h2><p>High-loss areas are the areas whose loss rate is over the absolute '
                 'threshold in the latest reconciliation record of A-01 (recorded only, no proposal). Vigilance can start an '
                 'investigation of a transformer (S7): the runner ranks its meters by the Gold theft score, passes the top '
                 'candidates (at most 20) and an area summary to A-02, and every enforcement candidate is approved one by one '
                 '(L2), whatever its confidence.</p>'
                 '<p><b>All numbers are synthetic demo data. A loss reduction from acting on the candidates is an estimate, '
                 'not a result.</b></p></div>')
        if recon is None:
            return intro + '<div class="card"><p>No reconciliation record of A-01 yet. Run the daily processing first.</p></div>'
        rates = recon.loss_rates
        rows = []
        for asset in sorted(recon.exceeded, key=lambda a: (-rates.get(a, 0.0), a)):
            kind = "Transformer" if asset.startswith("TR-") else "Feeder" if asset.startswith("FD-") else "Area"
            i = last.get(asset)
            latest = "-"
            if i is not None:
                counts = ", ".join(f"{k} {v}" for k, v in i.counts.items())
                link = (f' <a href="/theft?status=all&amp;correlationId={quote(i.correlation_id, safe="")}">proposals</a>'
                        if i.status != "running" else "")
                latest = f"{escape(i.status)} {when(i.started_at.isoformat() if i.started_at else None)}<br>{escape(counts)}{link}"
            action = "-"
            if not TRANSFORMER.match(asset):
                action = "Investigate its transformers"
            elif can_launch and launcher is not None:
                action = (f'<form method="post" action="/theft/areas/{escape(asset)}/investigate" class="inline">'
                          f'<button>Start investigation (S7)</button></form>')
            elif can_launch:
                action = "Launch not configured"
            rows.append(f'<tr><td><b>{escape(asset)}</b></td><td>{kind}</td><td>{rates.get(asset, 0.0) * 100:.1f}%</td>'
                        f'<td>{"yes" if asset in recon.deteriorated else "no"}</td><td>{latest}</td><td>{action}</td></tr>')
        head = (f'<p class="muted">Gold day {escape(recon.gold_date)} (reconciliation launch {escape(recon.launch_id)}, data time '
                f'{when(recon.data_time.isoformat())}). {len(recon.exceeded)} areas over the threshold.</p>')
        table = ('<table class="list"><tr><th>Area</th><th>Kind</th><th>Loss rate</th><th>Deteriorated</th><th>Latest investigation</th>'
                 '<th>Action</th></tr>' + "".join(rows) + "</table>")
        history = "".join(
            f'<tr><td>{when(i.started_at.isoformat() if i.started_at else None)}</td><td>{escape(i.asset_id)}</td>'
            f'<td>{escape(i.status)}</td><td>{escape(", ".join(f"{k} {v}" for k, v in i.counts.items()))}</td>'
            f'<td>{escape(", ".join(i.record.get("notRunAboveTop", [])) or "-")}</td><td>{escape(i.correlation_id)}</td></tr>'
            for i in found[:20])
        history = ('<div class="card"><h2>Investigations (S7)</h2><table class="list"><tr><th>Started</th><th>Area</th><th>Status</th><th>Counts</th>'
                   '<th>Candidates not run (over the top N)</th><th>Correlation ID</th></tr>' + history + "</table></div>") if found else ""
        return intro + f'<div class="card">{head}{table}</div>' + history

    @app.get("/areas")
    def old_areas():
        return RedirectResponse("/theft", status_code=303)

    @app.post("/areas/{asset_id}/investigate")
    def old_investigate(asset_id: str):
        return RedirectResponse(f"/theft/areas/{quote(asset_id, safe='')}/investigate", status_code=307)

    @app.post("/theft/areas/{asset_id}/investigate", response_class=HTMLResponse)
    def investigate(request: Request, asset_id: str):
        user, denied = allowed(request, "theft")
        if denied:
            return denied
        if user.acting not in access.s7_launch:
            return page("Not allowed", "<p>Only Vigilance can start an investigation.</p>", user, 403, active="theft")
        if launcher is None or runs is None:
            return page("Not available", "<p>The launch of investigations is not configured.</p>", user, 503, active="theft")
        if not TRANSFORMER.match(asset_id):
            return page("Not a transformer", "<p>Investigations are started per transformer (TR-nn).</p>", user, 400, active="theft")
        launches = runs.launches()
        recon = latest_reconciliation(launches)
        if recon is None or asset_id not in recon.exceeded:
            return page("Not a high-loss area", "<p>This transformer is not over the threshold in the latest record.</p>", user, 404,
                        active="theft")
        if launcher.busy(asset_id) or any(i.asset_id == asset_id and i.status == "running"
                                          for i in investigations(launches, runs.running())):
            return page("Already running", f"<p>An investigation of {escape(asset_id)} is still running.</p>", user, 409, active="theft")
        started = now()
        data_time = max(started, recon.data_time)  # the data clock may run ahead of the wall clock (accelerated mode)
        correlation = correlation_id(asset_id, started, user.object_id)
        body = run_request(asset_id, data_time, correlation)
        log.info("S7 launch %s for %s by object %s as %s", correlation, asset_id, user.object_id, user.acting)  # D-48
        future = launcher.start(asset_id, body)
        if future is None:
            return page("Already running", f"<p>An investigation of {escape(asset_id)} is still running.</p>", user, 409, active="theft")
        try:
            status, reply = future.result(timeout=launch_wait)
        except TimeoutError:
            message = (f"Investigation of {asset_id} started ({correlation}). It runs for a few minutes; "
                       "reload this page to see the result.")
        else:
            counts = reply.get("counts", {})
            message = (f"Investigation of {asset_id}: {reply.get('status', '')}, {counts.get('candidates', 0)} candidates, "
                       f"{counts.get('registered', 0)} proposals waiting for one-by-one approval." if status == 200 else
                       f"Investigation of {asset_id} was not run: HTTP {status} {reply.get('error', '')}".strip())
        return RedirectResponse(f"/theft?message={quote(message)}", status_code=303)

    # ---- rules and change proposals (D-86 (g)) ----------------------------------------------------------------------
    @app.get("/settings", response_class=HTMLResponse)
    def settings_page(request: Request, message: str = ""):
        user, denied = allowed(request, SETTINGS)
        if denied:
            return denied
        rules = rules_for(access.settings_scope[user.acting])
        what = ("the rules that decide when an area's losses are looked into" if rules.scope == "reconciliation"
                else "the rules that protect customers and limit what is sent to them")
        rows = "".join(f'<tr><td>{escape(label)}</td><td><b>{escape(value)}</b></td></tr>' for _, label, value in rules.items)
        options = "".join(f'<option value="{escape(key)}">{escape(label)}</option>' for key, label, _ in rules.items)
        notice = f'<p class="banner">{escape(message)}</p>' if message else ""
        body = (notice + f'<div class="card"><p>These are {what} (version {escape(rules.version)}). They cannot be changed '
                'here: a proposal is recorded and kept, and the value changes only after the change is reviewed and an '
                'approved deployment is made.</p><table class="facts">' + rows + '</table></div>'
                '<div class="card decision"><h2>Propose a change</h2><form method="post" action="/settings/proposals" class="filters">'
                f'<label>Rule <select name="item">{options}</select></label>'
                '<label>Proposed value <input name="proposedValue" required maxlength="200"></label>'
                '<label>Reason (required) <textarea name="reason" required placeholder="Why the value should change"></textarea></label>'
                '<div class="actions"><button>Record the proposal</button></div></form></div>')
        return page("Rules", body, user, active=SETTINGS)

    @app.post("/settings/proposals", response_class=HTMLResponse)
    async def propose(request: Request):
        user, denied = allowed(request, SETTINGS)
        if denied:
            return denied
        rules = rules_for(access.settings_scope[user.acting])
        form = await request.form()
        item, value, reason = form.get("item", ""), (form.get("proposedValue") or "").strip(), (form.get("reason") or "").strip()
        current = rules.value_of(item)
        if current is None:
            return page("Not allowed", "<p>This rule is outside your role's scope.</p>", user, 403, active=SETTINGS)
        if not value or not reason:
            return page("Reason required", "<p>Enter the proposed value and a reason.</p>", user, 400, active=SETTINGS)
        status, reply = decisions.propose_setting({"scope": rules.scope, "item": item, "currentValue": current,
                                                   "proposedValue": value, "reason": reason, "rulesVersion": rules.version,
                                                   "operator": user.operator(SETTINGS)})
        if status != 201:
            return page("Proposal not recorded", f"<p>The proposal API answered {status}: {escape(str(reply.get('error', '')))}</p>",
                        user, status if status in (400, 403) else 502, active=SETTINGS)
        message = f"Proposal {reply.get('settingProposalId', '')} recorded. Nothing changes until it is deployed."
        return RedirectResponse(f"/settings?message={quote(message)}", status_code=303)

    return app
