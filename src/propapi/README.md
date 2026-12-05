# propapi (proposal API, T-26)

The proposal API, running on Azure Functions (`func-ama17-propapi-dev-ins-002`, Flex Consumption, Python 3.13). It corresponds to design document 7.6 and C6, C7, and C8 in 04. It is protected by function keys and accepts traffic only through a private endpoint (retrieval and receipt go through APIM; decisions come from the review screen).

## Endpoints

| Method and path | Contents | Main responses |
|---|---|---|
| `GET /api/proposals?status=published&limit=&after=` | I-05. Returns `published` proposals oldest first (`limit` default 20, maximum 50; `after` is the `nextCursor` of the previous response). Proposals past their expiry by data time are not returned | 200, 400 |
| `POST /api/proposals/{id}/ack` | I-06. `published` → `received` → `executed` / `failed`. `If-Match` carries the `etag` from retrieval | 200 (returns the new `ETag` in the header and body), 400, 404, 409, 412, 428 |
| `POST /api/proposals/{id}/decision` | C6. On approval, `pending_review` → `approved` → `published`; on rejection, `rejected`. `reason` and `operator` (`objectId`, `upn`, `actingRole`, `page`, `roleSwitch`) are required. If `actingRole` is missing or differs from the approver role of the proposal type (`approverByType` in `src/shared/roles.json`; D-86 in 04), 403. The role, the page and whether the role switch was on are kept in WORM together with the person | 200, 400, 403 (approver role mismatch, bulk approval of a one-at-a-time proposal), 404, 409, 412, 428 |
| `POST /api/settings/proposals` | D-86 (g). Only appends a rule change proposal from the review screen (`scope` = `reconciliation` / `protection`, `item`, `currentValue`, `proposedValue`, `reason`, `rulesVersion`, `operator`) to WORM (`audit/settings/<year>/<month>/<day>/<ID>.json`). It has no state and changes no value (values change through the repository and an approved deployment). 403 if `actingRole` does not own the scope (D = reconciliation, G = protection and wording) | 201, 400, 403, 503 |
| Timer (every 5 minutes) | Sets to `expired` any `pending_review`, `approved`, or `published` proposal whose `expiresAt` has passed by data time | — |
| `POST /api/demo/reset` | Demo reset (T-33, from `nb_reset` via a managed PE). Moves unprocessed proposals to `expired` (`received` ones to `failed`) (writing the reason and operator to WORM), and deletes the `open` and `quota-*` rows of the agent runner's `runs`. It never moves anything towards approval, publication, or execution. `dryRun: true` only lists. It exists only when the app setting `AMA17_DEMO_RESET_ENABLED=true`, and the body must contain `confirm: "DEMO-RESET"`, `reason`, and `operator` | 200, 400, 404, 503 |

## Rules

- State transitions follow specification 5.6. Any other update returns 409.
- `etag` is the proposal version (`"1"`, `"2"`, ...) and increases by 1 on every transition. Without `If-Match` the response is 428; if it does not match, 412.
- Approval method: L2, advance notice of disconnection (`DISCONNECT_NOTICE`), and disconnection (`DISCONNECT`) are approved one at a time. The proposal API enforces this regardless of `approvalMode` in the proposal record. An attempt to approve with `approvalMode=bulk` returns 403 (rejection can be done in bulk).
- On every status change, the record is first appended to WORM (`audit` at `proposals/{yyyy}/{mm}/{dd}/{proposalId}/{seq}-{status}.json`), and only after that write succeeds is the row moved in the ledger (Table `proposals`, PK = status). If WORM cannot be written, nothing changes and the response is 503 (C8). Row moves are conditioned on the Table ETag, so with concurrent updates one of them gets 412.
- Approver: WORM and `approvedBy` in I-05 carry the UPN; logs and traces carry only the object ID (D-48 in 04).
- The I-05 text (`messages`) is one e-mail per language (`language`, `preferred` (the version in the customer's preferred language; the one HES/MDMS sends), `subject`, `text`) (T-73, 2026-11-10). The English translation for the approver (`translationEn`) is not included (D-44 in 02). Evidence and guardrail results are not returned either.
- Data time: the end of the interval of the latest meter reading received by the receiving side (Eventhouse `Readings`) is taken as the "current" data time (D-10 in 02). If it cannot be read, nothing is expired in that run.

## Tests

```powershell
.venv\Scripts\python -m pytest tests\unit\propapi -q
```
