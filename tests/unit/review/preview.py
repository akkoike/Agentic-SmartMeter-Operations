"""Local preview of the review screen with sample proposals and a simulated Easy Auth sign-in (T-27, T-84; visual check).
Never deployed: it injects the Easy Auth headers, which App Service sets only after a real Entra ID sign-in. The simulated
user holds all seven app roles and the demo role switch is on (04 D-86 (h)): choose a role at /role.

  .venv\\Scripts\\python tests\\unit\\review\\preview.py   then open http://127.0.0.1:8765/role
"""

import sys
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import uvicorn  # noqa: E402
from test_access import ROLES  # noqa: E402
from test_review import InProcessApi, LedgerView, proposal, signed_in  # noqa: E402

from ama17_propapi.clock import FixedClock  # noqa: E402
from ama17_propapi.ledger import MemoryLedger  # noqa: E402
from ama17_propapi.service import ProposalService  # noqa: E402
from ama17_review.app import create_app  # noqa: E402

sys.path.insert(0, str(HERE.parents[2] / "src" / "agentrun"))
from ama17_agentrun import mail  # noqa: E402

DEMO_USER = signed_in(*ROLES, upn="demo.presenter@contoso.example")

BODIES = [  # what the agent writes (T-73): only the bodies, the runner adds the rest
    {"language": "en", "text": "Our records show an outstanding balance of INR 3,667.87 on your electricity account, with the "
                               "oldest bill now 52 days past due.\n\nWe kindly ask you to settle the amount through your usual "
                               "payment channel. If paying in full at once is difficult, you may pay in 4 instalments of "
                               "INR 916.96 (last instalment INR 916.99).\n\nIf you need any help, please contact our customer "
                               "support team."},
    {"language": "hi", "text": "हमारे रिकॉर्ड के अनुसार आपके बिजली खाते पर INR 3,667.87 की राशि बकाया है, और सबसे पुराना बिल "
                               "52 दिन से लंबित है।\n\nकृपया अपने सामान्य भुगतान माध्यम से यह राशि जमा करें। यदि एक साथ पूरा "
                               "भुगतान करना कठिन हो, तो आप 4 किस्तों में INR 916.96 (अंतिम किस्त INR 916.99) का भुगतान कर "
                               "सकते हैं।\n\nकिसी भी सहायता के लिए कृपया हमारी ग्राहक सहायता टीम से संपर्क करें।"},
    {"language": "ja", "text": "お客様の電気料金について、INR 3,667.87 のお支払いが確認できておりません。最も古いご請求は、"
                               "お支払い期日から 52 日が経過しております。\n\n恐れ入りますが、通常のお支払い方法にてお手続きを"
                               "お願いいたします。一括でのお支払いが難しい場合は、4 回の分割払い（毎回 INR 916.96、最終回 "
                               "INR 916.99）もご利用いただけます。\n\nご不明な点がございましたら、カスタマーサポートまでお問い"
                               "合わせください。"},
]

ledger = MemoryLedger()
for p in (proposal(1), proposal(2, "DISCONNECT_NOTICE", mode="single"), proposal(3, "THEFT_CASE_CANDIDATE", "L2", "single"),
          proposal(4, expires="2026-11-03T09:00:00Z", status="published"),
          proposal(5, "COLLECTION_MESSAGE", agentId="A-05",
                   messages=mail.compose(BODIES, "COLLECTION_MESSAGE", "CUS-B1EB9F", "hi")),
          proposal(6, "COLLECTION_MESSAGE", agentId="A-05"),
          proposal(7, "LOSS_INVESTIGATION", "L4", agentId="A-01", target={"assetId": "TR-04"}, messages=[]),
          proposal(8, "OUTAGE_DISPATCH", agentId="A-04", target={"assetId": "FD-02"}, messages=[])):
    ledger.add(p)
app = create_app(LedgerView(ledger), InProcessApi(ProposalService(ledger, FixedClock(datetime(2026, 11, 3, 8, 0, tzinfo=timezone.utc)))),
                 trace_url="https://portal.azure.com/#trace/{traceId}", role_switch=True)


@app.middleware("http")
async def simulated_easy_auth(request, call_next):
    request.scope["headers"] = [h for h in request.scope["headers"] if not h[0].startswith(b"x-ms-client-principal")] + [
        (k.encode(), v.encode()) for k, v in DEMO_USER.items()]
    return await call_next(request)


if __name__ == "__main__":
    uvicorn.run(app, host="127.0.0.1", port=8765)
