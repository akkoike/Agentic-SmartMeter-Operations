"""Customer e-mails (user's request 2026-11-10; 06-tasks.md T-73). The agent writes only the body of the message, in
English, Hindi and Japanese; the runner adds the subject, the salutation, the opening, the closing and the signature
from the fixed templates below, so the model never invents a name, a company or a sender. The version in the
customer's preferred language comes first and is marked `preferred` (the one the field system sends); the English
version is what the approver reads.

The sender is a fictitious demo company (assumption of the user, 2026-11-10). The synthetic data has no customer names,
so the salutation uses the customer number."""

import re

LANGUAGE_ORDER = ("en", "hi", "ja")

SENDER = {
    "en": "Customer Service, Demo Power Distribution Company",
    "hi": "ग्राहक सेवा, डेमो पावर डिस्ट्रीब्यूशन कंपनी",
    "ja": "デモ配電株式会社 カスタマーサービス",
}
SUBJECTS = {
    "LOW_CREDIT_NOTICE": {
        "en": "Your prepaid electricity balance is running low",
        "hi": "आपका प्रीपेड बिजली बैलेंस कम हो रहा है",
        "ja": "プリペイド電気の残高が少なくなっています",
    },
    "DISCONNECT_NOTICE": {
        "en": "Advance notice: possible disconnection of your electricity supply",
        "hi": "अग्रिम सूचना: आपकी बिजली आपूर्ति बंद हो सकती है",
        "ja": "【事前のお知らせ】電気の供給停止の可能性について",
    },
    "RECONNECT": {
        "en": "Your electricity supply is being reconnected",
        "hi": "आपकी बिजली आपूर्ति फिर से जोड़ी जा रही है",
        "ja": "電気の供給再開のお知らせ",
    },
    "COLLECTION_MESSAGE": {
        "en": "Reminder: outstanding electricity bill",
        "hi": "अनुस्मारक: बिजली बिल का बकाया भुगतान",
        "ja": "【お支払いのお願い】電気料金のお支払いについて",
    },
}
SALUTATION = {
    "en": "Dear Customer (Account {customerId}),",
    "hi": "प्रिय ग्राहक (खाता संख्या {customerId}),",
    "ja": "お客様（お客様番号：{customerId}）",
}
SALUTATION_NO_ID = {"en": "Dear Customer,", "hi": "प्रिय ग्राहक,", "ja": "お客様へ"}
OPENING = {
    "en": "Thank you for choosing us as your electricity supplier.",
    "hi": "हमें अपना बिजली आपूर्तिकर्ता चुनने के लिए धन्यवाद।",
    "ja": "平素より電気をご利用いただき、誠にありがとうございます。",
}
CLOSING = {
    "en": "Thank you for your attention to this matter.\n\nYours sincerely,",
    "hi": "आपके सहयोग के लिए धन्यवाद।\n\nभवदीय,",
    "ja": "何卒よろしくお願い申し上げます。",
}
# A salutation line the model added despite the instructions (a short "Dear ...," / "प्रिय ...," line, or a Japanese
# "お客様..." line without a full stop); the templates add their own. A sentence that only starts with these words stays.
_LEADING = re.compile(r"^\s*(?:(?:dear\b|प्रिय)[^\n]{0,60},|お客(?:さま|様)[^\n。]{0,30})[ \t]*\n+", re.I)
_TRAILING = re.compile(r"\n+[ \t]*(?:yours (?:sincerely|faithfully)|(?:best |kind )?regards|sincerely|भवदीय|धन्यवाद सहित|敬具)"
                       r"[ \t]*[,，]?[ \t]*(?:\n[^\n]{0,80}){0,3}\s*$", re.I)


def body_of(text: str) -> str:
    return _TRAILING.sub("", _LEADING.sub("", text or "")).strip()


def compose(messages: list[dict], proposal_type: str, customer_id: str | None, preferred: str | None) -> list[dict]:
    """The registered messages: one e-mail per language, the customer's language first."""
    preferred = preferred if preferred in LANGUAGE_ORDER else "en"
    rank = {lang: i + 1 for i, lang in enumerate(LANGUAGE_ORDER)} | {preferred: 0}
    out = []
    for m in sorted(messages, key=lambda m: rank.get(m["language"], 99)):
        lang = m["language"]
        salutation = SALUTATION[lang].format(customerId=customer_id) if customer_id else SALUTATION_NO_ID[lang]
        text = "\n\n".join((salutation, OPENING[lang], body_of(m["text"]), CLOSING[lang])) + "\n" + SENDER[lang]
        email = {"language": lang, "preferred": lang == preferred, "subject": SUBJECTS[proposal_type][lang], "text": text}
        if m.get("translationEn"):
            email["translationEn"] = m["translationEn"]
        out.append(email)
    return out
