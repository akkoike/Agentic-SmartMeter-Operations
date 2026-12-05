# review (review screen, T-27, T-83 to T-90)

The review screen, running on App Service (`app-ama17-review-dev-ins-002`, Linux B1, Python 3.13). It corresponds to design document 7.7 and 5.4, specification 5.7 (F-701 to F-706), FR-15, FR-17, NFR-12, and NFR-13 in 02, and D-86 in 04. The screen is in English, and times are shown in both UTC and IST.

There is one URL with seven pages. Who sees and does what is decided by the Entra ID app roles (seven) and the permission table [src/shared/roles.json](../shared/roles.json). The table is shared with the proposal API and is packaged into both as `config/roles.json` (`infra/scripts/postdeploy/3b-app-code.ps1`).

## Roles (app roles)

| Letter | App role | What it approves |
|---|---|---|
| A | `ControlRoom.Approver` (control room) | Outages and dispatch (A-04) |
| B | `HeadEnd.Operator` (head-end operations) | Prepaid (A-03). The approval is the "hand-off for execution" |
| C | `Field.Dispatcher` (field office) | Nothing (follows the hand-off to dispatch) |
| D | `EnergyAudit.Approver` (energy audit) | Energy reconciliation (A-01). Change proposals for the reconciliation rules |
| E | `Vigilance.Approver` (vigilance) | Theft detection (A-02). Starts S7 (investigation of a high-loss area) |
| F | `Collections.Approver` (collections) | Collections (A-05) |
| G | `ConsumerProtection.Admin` (consumer protection) | Nothing. Change proposals for the protection and wording rules |

The pages each role may open follow the "D-86 permission table" in 04. A page a role may not open returns 403 even when its URL is opened directly.

## Pages

| Path | Contents |
|---|---|
| `GET /inbox` | Waiting for me (every role's entry). Lists, grouped by agent, only the `pending_review` proposals of the types the acting role approves. Empty for roles that approve nothing (C, G) |
| `GET /energy`, `/theft`, `/prepaid`, `/outage`, `/collections` | One agent's list (A-01 to A-05). Can be filtered by autonomy level, status, target, expiry, and confidence. Every row has "Review and decide" ("View" for roles that do not approve it). Checkboxes appear only for proposals that can be bulk-approved (L3/L4 and "Within rules") and only for the approving role. `/prepaid` and `/outage` explain the hand-off. `/theft` also lists the high-loss areas and the S7 investigations (the former `/areas` of T-68) |
| `GET /{page}/proposals/{id}` | Detail. Reason, e-mails to the customer (subject and full text, with the version to send marked; T-73), evidence charts and tables, guardrail checks, Content Safety results, run and trace, history (who decided and the role they acted as), and the role that approves. For `/prepaid` and `/outage` proposals it also shows the hand-off (times of approval, hand-over, receipt and outcome). If awaiting review and the acting role approves it, the operator enters a reason and approves or rejects |
| `POST /{page}/proposals/{id}/decision` | Sends a single decision (`approvalMode=single`) to the proposal API. Only the role that approves the proposal type (others 403) |
| `POST /bulk-approve` | Bulk approval. Approves only the proposals within the group (`group` = agent ID) that the acting role approves, and refuses the rest. L2, advance notice of disconnection, and disconnection are also refused on the screen side and are not sent to the proposal API. If every selected proposal is refused (such as S7 enforcement candidates), 403 |
| `POST /theft/areas/{assetId}/investigate` | E (vigilance) only. Triggers S7 "Investigate high-loss area": `POST /runs` (`agent=A-02`, `trigger=manual`, `target={"assetId"}`, `correlationId=S7:<area>:<UTC time>:<object ID>`, `dataTime` is the later of the current time and the data time of the A-01 record). Targets are only transformers (`TR-nn`) above the threshold in the latest record. If it does not finish within a few seconds, the page shows "started" and returns. 409 if the same area is already running |
| `GET /settings`, `POST /settings/proposals` | D sees the reconciliation rules and G the protection and wording rules (read-only copies packaged at deployment, with their version). Values cannot be changed on the screen; a change proposal (rule, proposed value, reason) is only recorded in WORM through the proposal API. Values change through the repository and an approved deployment |
| `GET /role`, `POST /role` | Demo-only role switch (exists only when `AMA17_ROLE_SWITCH=true`; see below) |
| `GET /`, `GET /proposals/{id}`, `GET /areas`, `POST /proposals/{id}/decision`, `POST /areas/{assetId}/investigate` | Former URLs. Forwarded to the new pages (POST with 307) |

## Approvers and roles (D-48 and D-86 in 04)

- The decision's `operator` is always filled from the Easy Auth headers `X-MS-CLIENT-PRINCIPAL-ID` (object ID) and `X-MS-CLIENT-PRINCIPAL-NAME` (UPN), with the acting role (`actingRole`), the page (`page`) and whether the role switch was on (`roleSwitch`) added. Values sent from the browser are not used. Without the headers, the decision is not sent and the response is 401.
- Roles are read from the claims of type `role_typ` in `X-MS-CLIENT-PRINCIPAL` (Base64 JSON); only the seven app roles count. App Service authentication does not check `roles`, so the screen's server checks every GET and POST against the permission table. A user with none of the seven gets 403.
- When the role switch is off (the default), a user holding two or more of the seven roles gets 403 (no union of permissions).
- Approvals and rejections without a reason are not sent (400). The proposal API also checks `actingRole` against the approver role of the proposal type and returns 403 on a mismatch (checks on both sides).
- The agent runner is called directly from VNet integration through a private endpoint (D-33 in 04). The function key is read from `agentrun-review-key` in Key Vault (`AMA17_AGENTRUN_KEY_SECRET`) (D-47). Without `AMA17_AGENTRUN_URL`, only the list is shown and triggering is not possible (503).

## Demo-only role switch (D-86 (h) in 04; a known deviation of the demo)

Because the operator has only one account, all seven roles are assigned to that account, and the role to act as is chosen at `/role`. In production each role belongs to its own account (one person, one role).

- `/role` exists only when the app setting `AMA17_ROLE_SWITCH=true`. It is not set in production.
- Only roles in the token can be chosen, and the chosen role (a cookie) is checked against the token on every request. Editing the cookie adds no permission.
- Until a role is chosen, the list is empty and nothing can be decided. The acting role is shown in the header of every page as "Acting as … (demo role switch)".
- The audit record (WORM) keeps both the real person and the role they acted as.

## Settings and startup

The app settings are at the top of `ama17_review/main.py` (no secrets are held; the proposal API's function key is read from Key Vault). The startup command is:

```
gunicorn -k uvicorn.workers.UvicornWorker -w 2 -b 0.0.0.0:8000 ama17_review.main:app
```

## Deployment to Azure (stage 3 of D-86 in 04; T-91 to T-93)

Roles come from the app roles in the token; the app settings hold no list of object IDs (the former `AMA17_VIEWER_IDS`, `AMA17_APPROVER_IDS` and `AMA17_ADMIN_IDS`). Every step is run only after its `-Plan` or `what-if` has been shown to and approved by the user.

| Step | Command | What it does |
|---|---|---|
| 1 | `infra/scripts/postdeploy/3c-easyauth-app.ps1 -Plan`, then without `-Plan` after approval | Adds the seven app roles (the values of `src/shared/roles.json`; assignable to users) to the review screen's app registration `ama17-review-<env>` and assigns all seven to the signed-in operator. It first checks that the operator owns both the app registration and the service principal, and stops without changing anything otherwise (ask a tenant administrator in that case). Idempotent (existing role IDs are kept; other roles are left in place and reported) |
| 2 | `infra/scripts/3a-deploy.ps1 -Plan` (what-if), then `3a-deploy.ps1` after approval | Sets the app setting `AMA17_ROLE_SWITCH` and removes the former `AMA17_APPROVER_IDS` and `AMA17_ADMIN_IDS`. The value comes from the Bicep parameter `reviewRoleSwitch` (default `false` in `infra/main.bicep`; `true` only in the demo environment's `infra/main.bicepparam`; never set in production parameters) |
| 3 | `infra/scripts/postdeploy/3b-app-code.ps1 -App review,propapi -Plan`, then without `-Plan` after approval | Deploys the code and the permission table (`config/roles.json`) |
| 4 | `3c-easyauth-app.ps1 -Verify`, `3a-deploy.ps1 -Verify`, `3b-app-code.ps1 -Verify` | 3c: the seven roles (users, enabled, no other roles), the seven assignments to the operator, ownership, and unchanged redirect URIs and credentials. 3a: the Easy Auth token store is enabled (so that `roles` reaches `X-MS-CLIENT-PRINCIPAL`), no former `AMA17_*_IDS`, and the value of `AMA17_ROLE_SWITCH` is shown |

- A change of role assignments reaches the token only after signing in again (remaining risk ④ of D-86 in 04).
- Only `Vigilance.Approver` can launch S7. `infra/scripts/postdeploy/3h-s7.ps1 -Verify` checks that this role exists on the app registration and is assigned to at least one user.

## Tests and local checks

```powershell
.venv\Scripts\python -m pytest tests\unit\review -q
.venv\Scripts\python tests\unit\review\preview.py   # http://127.0.0.1:8765/role (simulated sign-in holding all seven roles, with the role switch)
.venv\Scripts\python tests\unit\review\preview_s7.py vigilance   # http://127.0.0.1:8766/theft (high-loss areas and S7 trigger; vigilance|headend|field)
```

`preview.py` injects the Easy Auth headers and therefore bypasses authentication. It is kept in the test folder and is not deployed. The full matrix of the permission table (seven roles x pages x actions, and the role switch) is in `tests/unit/review/test_access.py`.

The styling is in `static/app.css` (the look was changed on 2026-11-10; on the same day the list was split into per-agent groups and bulk approval was limited to within a group).
