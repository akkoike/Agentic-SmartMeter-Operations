"""Mock HES/MDMS screen (ca-ama17-mockhes, design doc 6.1): scenario injection and data clock (F-103, F-104), send
history and received proposals (F-209, T-16). English UI; times in UTC and IST (NFR-12, NFR-13)."""

from datetime import datetime, timezone
from html import escape
from typing import Callable

from fastapi import FastAPI, Form
from fastapi.responses import HTMLResponse, RedirectResponse

from .clock import utc_and_ist
from .pull import received_proposals
from .simulate import Simulator
from .store import get_json


def _when(text: str | None) -> str:
    if not text:
        return "-"
    return utc_and_ist(datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc))


def _history(simulator: Simulator) -> str:
    push = get_json(simulator.store, "push", "last")
    customers = get_json(simulator.store, "push", "customers")
    rows = []
    if push:
        status = escape(push["failure"]) if push["failure"] else "OK"
        rows.append(f"<tr><td>{_when(push['at'])}</td><td>Readings, events, grid (I-01 to I-03)</td>"
                    f"<td>{push['intervals']} intervals, {push['batchesSent']} batches, {push['rowsSent']} rows; "
                    f"next interval {_when(push['cursor'])}</td><td>{status}</td></tr>")
        for b in reversed(push.get("batches", [])[-10:]):
            rows.append(f"<tr><td></td><td>{escape(b['dataType'])}</td><td>{escape(b['batchId'])} "
                        f"({b['rows']} rows, {b['bytes']:,} bytes, {b['attempts']} attempt(s))</td>"
                        f"<td>HTTP {escape(str(b['status']))}</td></tr>")
    if customers:
        status = escape(customers["failure"]) if customers["failure"] else "OK"
        rows.append(f"<tr><td>{_when(customers['at'])}</td><td>Customers (I-04)</td>"
                    f"<td>{escape(customers['snapshotId'])}: {customers['partsSent']}/{customers['partCount']} parts</td>"
                    f"<td>{status}</td></tr>")
    if not rows:
        return "<p>Nothing sent yet.</p>"
    return "<table><tr><th>Time</th><th>Data</th><th>Detail</th><th>Result</th></tr>" + "".join(rows) + "</table>"


def _proposals(simulator: Simulator) -> str:
    records = received_proposals(simulator.store)
    if not records:
        return "<p>No proposals received yet.</p>"
    rows = []
    for r in records:
        p = r["proposal"]
        target = p.get("target") or {}
        acks = "; ".join(f"{escape(a['status'])} (HTTP {a['httpStatus']})" for a in r["acks"])
        rows.append(f"<tr><td>{_when(r['pulledAt'])}</td><td>{escape(r['proposalId'])}</td>"
                    f"<td>{escape(str(p.get('proposalType', '')))}</td><td>{escape(str(target.get('meterId', '')))}</td>"
                    f"<td>{escape(str(p.get('approvedBy', '')))}</td><td>{acks}</td>"
                    f"<td>{escape(r['acks'][-1]['note']) if r['acks'] else ''}</td></tr>")
    return ("<table><tr><th>Pulled</th><th>Proposal</th><th>Type</th><th>Meter</th><th>Approved by</th>"
            "<th>Answers</th><th>Note</th></tr>" + "".join(rows) + "</table>")


def create_app(simulator: Simulator, now: Callable[[], datetime] = lambda: datetime.now(timezone.utc)) -> FastAPI:
    app = FastAPI(title="AMA-17 Mock HES/MDMS", docs_url=None, redoc_url=None, openapi_url=None)

    @app.get("/", response_class=HTMLResponse)
    def index() -> str:
        real = now()
        clock = simulator.clock(real)
        state = simulator.state()
        active = simulator.active_scenario()
        rows = []
        for info in simulator.library.items.values():
            is_active = active is not None and active.name == info.name
            rows.append(
                f"<tr><td>{escape(info.title)}</td><td>{escape(info.description)}</td><td>"
                + ("<strong>Active</strong>" if is_active else
                   f"<form method='post' action='/scenarios/{escape(info.name)}/activate'><button>Inject</button></form>")
                + "</td></tr>")
        active_text = (f"{escape(active.name)} (since {utc_and_ist(active.activated_at)})" if active else "None (normal)")
        other = "accelerated" if clock.mode == "normal" else "normal"
        return f"""<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Mock HES/MDMS</title>
<style>body{{font-family:Segoe UI,Arial,sans-serif;margin:24px}}table{{border-collapse:collapse}}td,th{{border:1px solid #ccc;padding:6px}}</style>
</head><body>
<h1>Mock HES/MDMS (synthetic data)</h1>
<p>Real time: {utc_and_ist(real)}</p>
<p>Data time: {utc_and_ist(clock.now(real))} &middot; Mode: <strong>{escape(clock.mode)}</strong>
<form method="post" action="/mode" style="display:inline"><input type="hidden" name="mode" value="{other}">
<button>Switch to {other}</button></form></p>
<p>Next interval to generate: {utc_and_ist(state.next_interval)}</p>
<p>Active scenario: {active_text}
<form method="post" action="/scenarios/clear" style="display:inline"><button>Clear</button></form></p>
<h2>Scenarios</h2>
<table><tr><th>Scenario</th><th>Injection</th><th></th></tr>{''.join(rows)}</table>
<h2>Send history</h2>
{_history(simulator)}
<h2>Received proposals</h2>
{_proposals(simulator)}
</body></html>"""

    @app.post("/scenarios/{name}/activate")
    def activate(name: str):
        simulator.activate(name)
        return RedirectResponse("/", status_code=303)

    @app.post("/scenarios/clear")
    def clear():
        simulator.clear()
        return RedirectResponse("/", status_code=303)

    @app.post("/mode")
    def mode(mode: str = Form(...)):
        simulator.set_mode(mode, now())
        return RedirectResponse("/", status_code=303)

    @app.get("/healthz")
    def healthz() -> dict:
        return {"status": "ok"}

    return app
