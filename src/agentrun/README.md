# agentrun (agent runner, T-22)

The agent runner, running on Azure Functions (`func-ama17-agentrun-dev-ins-002`, Flex Consumption, Python 3.13). It accepts triggers (contract C3) from Fabric (Activator, daily processing) and the review screen, runs the agents, and registers only proposals that pass the guardrails, as `pending_review`. It corresponds to design document 7.5 and C3, C5, C8, and D-66 (f) in 04.

## Endpoints (protected by function keys, accepted only through a private endpoint)

| Method and path | Contents | Responses |
|---|---|---|
| `POST /api/runs` | One C3 trigger (`agent`, `trigger`, `target`, `correlationId`, `dataTime`) | 200 (executed, duplicate), 400 (C3 violation), 429 (hourly limit), 500 |
| `POST /api/runs/daily` | Daily trigger (from `pl_daily`). Triggers A-01, A-02, A-03, and A-05 one at a time in order, with `correlationId` set to `<id>:<agent>` | 200, 400, 500 |
| `GET /api/tools/{name}` | Read tools (C4, T-23). Called from the Foundry OpenAPI tool with the function key (`x-functions-key`) stored in the project connection | 200, 400 (format violation), 500 |

## Processing flow (`ama17_agentrun/runner.py`)

1. Each `correlationId` is executed only once. If the same value arrives again, the previous trigger ID is returned and nothing is executed. However, a failed trigger, or one refused because of the hourly limit, can be resent with the same value (it is re-acquired conditioned on the ETag, so with concurrent resends only one runs).
2. If the number of triggers per hour for an agent exceeds the limit, it returns 429 without executing and records this in `runs`.
3. Pre-filtering (`prefilter.py`) evaluates Gold values with fixed calculations and decides the targets and the proposal types allowed.
   - A-01: only areas with a worsening decision. Exceeding the absolute threshold is only recorded in the reconciliation record (`record` in `runs`) and needs no approval (L4).
   - A-02: the candidate conditions of D-29. `peerRatio` counts as a sign only when a person triggers the run (`trigger=manual`). For a trigger that targets an area (`assetId`) (S7, T-68), meters are sorted in the same order as `get_area_candidates` (highest score first, then lowest `peerRatio`), only the top `prefilter.areaTop` (default 15, at most 20) are run, and each run is given an area summary (`facts.area`: number of meters in the area, number of candidates, number passed, count per sign, rank). Meters outside the top N are recorded in the trigger record (`record.notRunAboveTop`).
   - A-03: common rules (`rules.py`).
   - A-04: the transformer of the outage alert (if the target is a meter, its transformer). Only when, from the outage and restoration events within `outageLookbackMinutes` (60 minutes, assumption), the meters still without power number at least `outageMinMeters` (2; aligned with AQ-01). The agent runner computes and passes the outage aggregation (the same calculation as `get_outage_cluster`), the scope (2 or more transformers on the same feeder → `FEEDER`, half or more of the transformer's meters → `TRANSFORMER`, fewer → `PARTIAL`; assumption), and the dispatch priority (HIGH, MEDIUM, LOW).
   - A-05: customers with arrears whose payment reminder interval (14 days, assumption) has passed. The most recent reminder is the later of Gold's `lastNoticeAt` and the data time of a delivered (`published` or later) payment reminder proposal. Customers with a payment reminder proposal under review or approved are excluded. The billing and payment history (6 periods) and the instalment options within the approved conditions (`installmentOptions`) are passed.
4. Slots are reserved in priority order up to the limit of runs per agent per data day. Runs beyond the limit are not executed, and their count is recorded in `runs`. The reserved runs execute concurrently within the parallelism (default 4).
5. Customers' free text (`remarks` in member records) is checked with Prompt Shields before being passed to the agent. If an attack is detected, the run ends with `blocked_input` without calling the agent (S6). Otherwise, it is passed explicitly marked as "untrusted data".
6. The agent's output goes through schema validation (G-02). On a violation, it is retried once in the same conversation; if it still violates, nothing is registered.
7. Each proposal is checked for the following. The results remain in the proposal's `guardrailsApplied[]`.
   - Whether only read tools were used (G-01)
   - Whether the count, tokens, and tool calls in one run are within the limits (G-06)
   - Whether the proposal type and target are ones allowed by pre-filtering
   - Evidence (G-03): whether the IDs belong to the target, whether they are within the data period (31 days before the data time; only for A-05's `arrears`, back to the start of the oldest period of the billing history passed in the input), and whether evidence of a type not passed in was read by a tool call in this run
   - Whether the proposal passes a recheck of the common rules (G-04)
   - Whether Content Safety finds no harmful expressions or attacks (G-05)

   If some proposals were rejected only by G-03 and NUM, the run is retried once in the same conversation with the rejection reasons attached (reflection), and the retry's output goes through the same checks. `REFLECT` remains in the proposal's `guardrailsApplied`. Failures in the common rules, type, target, text, instalments, or Content Safety are not retried (finding 5 of iteration 1 in 07).
8. Proposals that do not pass are kept as `rejected_by_guardrail` and not published. For proposals that pass, after reserving the slot ensuring there is no unprocessed proposal for the same target and type (the `open` slot in `runs`; it can be re-acquired once the earlier proposal closes) and the slot for the per-data-day proposal limit, they are written in the order WORM (`audit`) → ledger (`proposals`) → queue (`q-proposals-new`). If WORM cannot be written, the proposal is not registered (C8).

The autonomy level and approval method are configuration values and are set in the proposal as `autonomyLevel` and `approvalMode`. L2, advance notice of disconnection, and disconnection are `single` (one at a time). The proposal API and the review screen enforce this value (T-26, T-27).

## Configuration

- `config/agents.json`: autonomy levels, trigger types, proposal types, count limits, parallelism, Content Safety thresholds, pre-filter thresholds. The values are demo settings (assumptions).
- `config/rules.json`: common rules (R-01 to R-05). Values can be overridden per country code, but the demo uses only the global defaults.

Handling of time (D-09, D-10 in 02): the periods with no disconnection (nights, weekends and holidays, and the day before) are decided in the customer's local time (`timeZone`). Customers whose protected status (`vulnerableFlag`) is unknown are treated as protected customers, and no advance notice of disconnection or disconnection is proposed for customers whose `timeZone` is unknown. Periods (7 days from the advance notice of disconnection, expiry) are counted in data time (`dataTime`).

## Telemetry

OpenTelemetry spans (`ama17.launch`, `ama17.run`, agent calls, guardrails) are sent to Application Insights with a managed identity. Attributes are only IDs, counts, token counts, and decisions; customers' free text and generated text are not emitted. From each proposal's `traceId`, the trace of that run can be followed. Because spans are thinned by the distro's default (sampling up to 5 traces per second), one log line per trigger and per run (`ama17.launch {json}`, `ama17.run {json}`; IDs, counts, status, and proposal IDs only) is also emitted (T-68; read by `infra/scripts/postdeploy/3h-s7.ps1 -Verify`).

## Tests

```powershell
.venv\Scripts\python -m pytest tests\unit\agentrun -q
```

The agent and Content Safety are stubs, and Gold, `runs`, and the proposal store use in-memory implementations (`memory.py`).

## Read tools (`ama17_agentrun/tools.py`, T-23)

| Tool | Contents | Source |
|---|---|---|
| `get_energy_balance(assetId, from, to)` | Daily loss rate, baseline, and worsening for an area (aggregated) | `gold_energy_balance` |
| `get_meter_series(meterId, from, to, granularity)` | 15-minute values for up to 2 days (at most 192 rows), daily values for longer periods | `silver_readings`, `gold_daily_meter` |
| `get_meter_events(meterId, from, to, types)` | Events | `silver_events` |
| `get_prepaid_status(customerId)` | Balance, days remaining, protection flag, consent (type, legal basis, period) | `gold_prepaid_status` |
| `get_arrears(customerId)` | Arrears, days past due, collection efficiency, bills and payments for the last 6 periods | `gold_arrears`, `silver_billing` |
| `get_theft_features(meterId, from, to)` | Theft features | `gold_theft_features` |
| `get_area_candidates(assetId, top)` | Top N within a transformer (at most 20; highest Gold score first, then lowest `peerRatio`) | `gold_theft_features` |
| `get_outage_cluster(assetId, since)` | Aggregation of outages and restorations in an area (up to 20 meters without power) | Eventhouse `MeterEvents` |
| `get_policy(topic)` | Common rules | `config/rules.json` |

- All are GET. Input is only IDs and periods, and output is at most 200 rows and 32 KB. Anything beyond is truncated and indicated with `truncated` and `notes`. Periods are up to 31 days.
- The columns are fixed per tool. Names, addresses, phone numbers, and free text (`remarks`) are not returned.
- IDs in the wrong format return 400. IDs or periods not in the data return an empty result.
- `tools.openapi(base_url, tools)` builds the OpenAPI definition registered in Foundry (T-30).

The Lakehouse is read through the SQL analytics endpoint (TDS 1433, managed identity token) (`lakehouse.py`). The driver is `mssql-python`; if it cannot be loaded, it switches to `pyodbc` (ODBC Driver 18). Connections are reused per thread for 45 minutes. Tested from this PC with real data, one call took 0.5–1.0 seconds (6–9 seconds when the connection was recreated).

Pre-filtering uses only Gold for finished days (the latest day on or before the day before `dataTime`). Using Gold for a day whose data is not yet complete makes consumption look far below the baseline, producing a large number of candidates even under normal conditions (1,000 for A-02 with real data on 2026-11-05).

## Agent definitions (`agents/`, `ama17_agentrun/agents.py`)

- Instructions (prompts) are in `agents/<ID>.md`, with `promptVersion` at the top. It is recorded in the proposal's `model.promptVersion`.
- The model (`gpt-54-mini`), temperature (0.2), and allowed tools are in `config/agents.json`. `agents.definition()` bundles the instructions, an OpenAPI definition with only that agent's tools, and the output JSON schema, and `infra/scripts/postdeploy/3d-foundry-agents.ps1` (T-30) registers them in Foundry. A new version is created only when the definition changes (check with `-Plan`). Foundry is on the private network, so the D-54 window in 04 is opened for the run and closed on the same day.
- Foundry returns tool calls as `openapi_call` (named `ama17_tools_<operationId>`). `azure_clients.FoundryAgents` strips the prefix and passes them to the guardrails.
- A-01: runs once per worsened area and produces a loss-cause hypothesis and an investigation proposal. All numbers are Gold calculation results, and the guardrail `NUM` checks that the `energy_balance` value in the evidence matches the computed loss rate, that "%" in the text is the computed loss rate or baseline (1 decimal place), and that "points" is the computed worsening.
- A-02: runs once per candidate meter and produces an enforcement candidate and evidence. The decision is made by the officer (L2, R-06). The evidence must include the meter's `theft_features` (the computed score). Only when a person triggers an area (S7) does a `peerRatio` below 0.7 count as a sign.
- A-03: proposes only the types the common rules allow (`allowedProposalTypes`); the types excluded by rules and their reasons (`excludedByRules`) remain as "applied" in the proposal's `guardrailsApplied`. It checks that the evidence balance matches the computed value (`NUM`), and that the notice text (e-mail body) exists once each in English, Hindi, and Japanese, uses the same placeholders, and has no English translation for the approver (`MSG`; D-44 changed on 2026-11-10; T-73). After the checks, the agent runner adds the subject, addressee, greeting, closing, and signature from a fixed template per language (`mail.py`; the sender is the fictitious "Demo Power Distribution Company" and the addressee is the customer number), places the version in the customer's preferred language first, and marks it `preferred` (this is the version HES/MDMS sends). As with A-05, numbers in the text are written as placeholders (`{{balance}}`, `{{daysLeft}}`, `{{noticeDays}}`); after `NUM` confirms that the text (including the English translation) contains no digits and no unknown placeholders, the agent runner inserts the computed values (`notices.py`; balance as `INR 79.56`, days remaining as whole days rounded down with the unit, less than 1 day as "less than 1 day" / "1 दिन से कम" / "1日未満", and 0 or below as 0 days; 2026-11-07). Evidence for the applied rules (type `policy`, ID such as `GLOBAL` for the rules in force) is accepted by G-03. Advance notice of disconnection and disconnection are approved one at a time.
- A-04: runs once per transformer with an outage and produces a dispatch proposal (`OUTAGE_DISPATCH`, L3, bulk approval allowed, 2-hour expiry). The scope, priority, and number of meters without power are written in the summary as placeholders (`{{scope}}`, `{{priority}}`, `{{metersOutNow}}`; also `{{metersInArea}}`, `{{shareOut}}`), and after the checks the agent runner inserts the computed values (`dispatch.py`, 2026-11-09). `NUM` checks that the 3 placeholders are in the summary, that there are no unknown placeholders, that the `outage_cluster` value in the evidence matches the number of meters without power, that meter counts and the like written as digits in the text are the computed counts, and that "%" is the outage share (1 decimal place). It has no customer-facing text.
- A-05: runs once per customer and produces the payment reminder text (`COLLECTION_MESSAGE`) and, if needed, an instalment plan. The agent decides only the number of instalments (`installmentPlan.installments`); the agent runner computes the amounts (equal shares rounded down to 1 paisa, with the remainder in the last instalment; the total matches the arrears). `PLAN` does not register an instalment plan outside the approved conditions (`collection` in `config/agents.json`: at most 6 instalments, each at least 1/6 of the arrears; D-05). All numbers in the text are written as placeholders (`{{arrearsAmount}}`, `{{installmentCount}}`, `{{installmentAmount}}`, `{{finalInstallmentAmount}}`, `{{maxDaysPastDue}}`), and `NUM` checks that the text contains no digits, that the arrears placeholder is present, that the approver-facing text contains no amounts, and that the `arrears` value in the evidence matches the computed value. After the checks pass, the computed values are inserted and the proposal keeps `installmentPlan` (count, amount per instalment, conditions). Language and e-mail format use the same `MSG` and `mail.py` as A-03. The input contains the same rules in force as A-03 (`facts.policy`), and for rule evidence G-03 accepts only `id` = `facts.policy.country` (`GLOBAL`) (2026-11-07).

## Not yet done

- Registration of A-04 and A-05 in Foundry, and the reset for S4 and S5 (T-37).
