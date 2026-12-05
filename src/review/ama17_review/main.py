"""App Service entry point of the review screen (app-ama17-review-dev-ins-002). Startup command:
  gunicorn -k uvicorn.workers.UvicornWorker -w 2 -b 0.0.0.0:8000 ama17_review.main:app

App settings (set at deployment, T-28; no secrets):
  AMA17_STORAGE_TABLE                    Table endpoint of the proposal store stama17devins002 (ledger, read only)
  AMA17_PROPAPI_URL                      base URL of the proposal API, e.g. https://func-ama17-propapi-dev-ins-002.azurewebsites.net/api
  AMA17_KEYVAULT_URL                     Key Vault with the function key of the proposal API
  AMA17_PROPAPI_KEY_SECRET               its secret name (default propapi-review-key)
  AMA17_ROLE_SWITCH                      "true": demo role switch (04 D-86 (h)); unset or anything else: off. Never set in
                                         production. Roles come from the token's app roles (identity.py), not from settings
  AMA17_AGENTRUN_URL                     base URL of the runner (S7 launch by Vigilance, T-68), e.g.
                                         https://func-ama17-agentrun-dev-ins-002.azurewebsites.net/api; unset: no launch
  AMA17_AGENTRUN_KEY_SECRET              Key Vault secret name of the runner's function key (default agentrun-review-key)
  AMA17_TRACE_URL                        link to a trace, with {traceId} (optional)
  APPLICATIONINSIGHTS_CONNECTION_STRING  telemetry, sent with the managed identity
"""

import os

from azure.identity import ManagedIdentityCredential

from .app import create_app
from .areas import BackgroundLauncher, RunnerClient, TableRuns
from .data import KeyVaultSecret, PropApiClient, TableProposals
from .identity import role_switch_enabled
from .telemetry import configure_telemetry

_credential = ManagedIdentityCredential()
configure_telemetry(_credential)

_launcher = None
if os.environ.get("AMA17_AGENTRUN_URL"):
    _launcher = BackgroundLauncher(RunnerClient(
        os.environ["AMA17_AGENTRUN_URL"],
        KeyVaultSecret(os.environ["AMA17_KEYVAULT_URL"], os.environ.get("AMA17_AGENTRUN_KEY_SECRET", "agentrun-review-key"),
                       _credential)))

app = create_app(
    TableProposals(os.environ["AMA17_STORAGE_TABLE"], _credential),
    PropApiClient(os.environ["AMA17_PROPAPI_URL"],
                  KeyVaultSecret(os.environ["AMA17_KEYVAULT_URL"], os.environ.get("AMA17_PROPAPI_KEY_SECRET", "propapi-review-key"),
                                 _credential)),
    trace_url=os.environ.get("AMA17_TRACE_URL", ""),
    runs=TableRuns(os.environ["AMA17_STORAGE_TABLE"], _credential), launcher=_launcher, role_switch=role_switch_enabled())
