"""Network topology and customer master: feeders, transformers, meters and the (pseudonymised) customers."""

import hashlib
import random
from dataclasses import dataclass, field
from datetime import date, timedelta

from .config import GeneratorConfig

SCENARIO_METERS = ("MTR-0001", "MTR-0002", "MTR-0003")
# Items of one billingHistory entry sent in I-04 (02-spec D-68): newest first, at most 6, postpaid only.
BILLING_FIELDS = ("billingPeriod", "billedKWh", "billedAmount", "dueDate", "paidAmount", "daysPastDue")


@dataclass(frozen=True)
class Meter:
    meter_id: str
    transformer_id: str
    feeder_id: str
    daily_kwh: float
    tampered: bool  # ground truth only; never sent to Azure
    metered_fraction: float  # 1.0 unless tampered
    legit_low: bool = False  # ground-truth negative: low consumption that is not theft


@dataclass(frozen=True)
class Transformer:
    asset_id: str
    feeder_id: str
    hotspot: bool
    hotspot_loss: float  # target total loss rate for a hotspot transformer; 0 when not a hotspot
    technical_loss: float  # fixed per transformer (03 R-25: keeps day-to-day variation small)


@dataclass
class Customer:
    customer_id: str
    meter_id: str
    transformer_id: str
    feeder_id: str
    payment_type: str
    tariff_code: str
    vulnerable: bool
    preferred_language: str
    time_zone: str
    consent: list[dict]
    arrears_amount: float = 0.0
    last_notice_at: str | None = None
    # Mock-side only (spec 6.5): fictional values for the mock screen, never sent to Azure.
    name: str = ""
    address: str = ""
    phone: str = ""
    payer_profile: str = "on_time"  # ground truth for billing; never sent
    paid_ratio: float = 1.0
    billing_history: list[dict] = field(default_factory=list)  # set by Dataset.billing(); empty for prepaid
    remarks: str = ""  # free text; empty in the normal state, S6 injects attack text (02-spec D-70)

    def transport(self) -> dict:
        """Fields sent to Azure (spec 6.5 and the I-04 JSON). No name, address or phone."""
        sent = {
            "customerId": self.customer_id,
            "meterId": self.meter_id,
            "transformerId": self.transformer_id,
            "feederId": self.feeder_id,
            "paymentType": self.payment_type,
            "tariffCode": self.tariff_code,
            "vulnerableFlag": self.vulnerable,
            "consent": [dict(c) for c in self.consent],
            "preferredLanguage": self.preferred_language,
            "timeZone": self.time_zone,
            "arrearsAmount": round(self.arrears_amount, 2),
            "lastNoticeAt": self.last_notice_at,
            "billingHistory": [dict(b) for b in self.billing_history],
        }
        if self.remarks:  # optional (02-spec D-70)
            sent["remarks"] = self.remarks
        return sent

    def mock_record(self) -> dict:
        return {**self.transport(), "name": self.name, "address": self.address, "phone": self.phone}


@dataclass
class Topology:
    feeders: list[str]
    transformers: list[Transformer]
    meters: list[Meter]
    customers: list[Customer] = field(default_factory=list)

    def meters_of(self, transformer_id: str) -> list[Meter]:
        return [m for m in self.meters if m.transformer_id == transformer_id]


def rng(config: GeneratorConfig, *parts: str) -> random.Random:
    return random.Random("/".join((str(config.seed), *parts)))


def pseudonym(config: GeneratorConfig, meter_id: str) -> str:
    digest = hashlib.sha256(f"{config.seed}:{meter_id}".encode()).hexdigest()[:6].upper()
    return f"CUS-{digest}"


def _consent(payment_type: str, granted: date) -> list[dict]:
    items = []
    if payment_type == "PREPAID":
        items.append({
            "type": "PREPAID_CHOICE", "legalBasis": "CONSENT", "purpose": "prepaid metering",
            "grantedOn": granted.isoformat(), "expiresOn": (granted + timedelta(days=730)).isoformat(),
            "withdrawnOn": None,
        })
    items.append({
        "type": "NOTIFICATION_CHANNEL", "legalBasis": "CONSENT", "purpose": "service notices by SMS",
        "grantedOn": granted.isoformat(), "expiresOn": None, "withdrawnOn": None,
    })
    return items


def _weighted(r: random.Random, weights: tuple[tuple[str, float], ...]) -> str:
    return r.choices([w[0] for w in weights], [w[1] for w in weights])[0]


def build_topology(config: GeneratorConfig) -> Topology:
    config.validate()
    feeders = [f"FD-{f + 1:02d}" for f in range(config.feeders)]
    transformer_ids = [f"TR-{t + 1:02d}" for t in range(config.feeders * config.transformers_per_feeder)]
    r = rng(config, "topology")
    candidates = transformer_ids[1:]  # TR-01 hosts the scenario meters and stays clean
    hotspots = set(r.sample(candidates, round(config.hotspot_transformer_ratio * len(transformer_ids))))

    transformers, meters = [], []
    for t_index, t_id in enumerate(transformer_ids):
        feeder = feeders[t_index // config.transformers_per_feeder]
        tr = rng(config, "asset", t_id)
        hotspot = t_id in hotspots
        hotspot_loss = tr.uniform(config.hotspot_loss_min, config.hotspot_loss_max) if hotspot else 0.0
        technical = tr.uniform(config.technical_loss_min + config.technical_loss_jitter,
                               config.technical_loss_max - config.technical_loss_jitter)
        transformers.append(Transformer(t_id, feeder, hotspot, hotspot_loss, technical))
        ids = [f"MTR-{t_index * config.meters_per_transformer + m + 1:04d}" for m in range(config.meters_per_transformer)]
        tampered = set(tr.sample(ids, round(config.theft_meter_ratio * len(ids)))) if hotspot else set()
        for m_id in ids:
            mr = rng(config, "meter", m_id)
            daily = mr.uniform(config.daily_kwh_min, config.daily_kwh_max)
            is_tampered = m_id in tampered and m_id not in SCENARIO_METERS
            fraction = mr.uniform(config.theft_metered_min, config.theft_metered_max) if is_tampered else 1.0
            legit_low = not is_tampered and m_id not in SCENARIO_METERS and mr.random() < config.legit_low_ratio
            if legit_low:
                daily = mr.uniform(config.legit_low_daily_kwh_min, config.legit_low_daily_kwh_max)
            meters.append(Meter(m_id, t_id, feeder, daily, is_tampered, fraction, legit_low))

    topology = Topology(feeders, transformers, meters)
    topology.customers = [_customer(config, m) for m in meters]
    return topology


def _customer(config: GeneratorConfig, meter: Meter) -> Customer:
    r = rng(config, "customer", meter.meter_id)
    number = int(meter.meter_id.split("-")[1])
    fixed = {  # scenario meters (spec 8): S5 arrears, S2 low credit, S2' protected customer
        "MTR-0001": ("POSTPAID", False, "en"),
        "MTR-0002": ("PREPAID", False, "hi"),
        "MTR-0003": ("PREPAID", True, "ja"),
    }
    if meter.meter_id in fixed:
        payment, vulnerable, language = fixed[meter.meter_id]
    else:
        payment = "PREPAID" if r.random() < config.prepaid_ratio else "POSTPAID"
        vulnerable = r.random() < config.vulnerable_ratio
        language = _weighted(r, config.language_weights)
    granted = config.end.date() - timedelta(days=r.randint(60, 700))
    customer = Customer(
        customer_id=pseudonym(config, meter.meter_id), meter_id=meter.meter_id,
        transformer_id=meter.transformer_id, feeder_id=meter.feeder_id, payment_type=payment,
        tariff_code="RES-PRE-1" if payment == "PREPAID" else "RES-POST-1", vulnerable=vulnerable,
        preferred_language=language, time_zone=config.time_zone, consent=_consent(payment, granted),
        name=f"Demo Customer {number:04d}", address=f"{number} Demo Street, Ward {meter.transformer_id}, Sample City",
        phone=f"+91-00000-{number:05d}",
    )
    if payment == "POSTPAID" and meter.meter_id != "MTR-0001":  # MTR-0001 starts clean; S5 injects arrears
        if r.random() >= config.on_time_payer_ratio:
            customer.payer_profile = "partial"
            customer.paid_ratio = r.uniform(config.partial_payer_paid_min, config.partial_payer_paid_max)
            # Already reminded: the next reminder is due only after the demo window (03 D-60, R-26).
            notice = config.end - timedelta(days=r.randint(1, config.last_notice_max_days_before_end), hours=r.randint(0, 12))
            customer.last_notice_at = notice.strftime("%Y-%m-%dT%H:%M:%SZ")
    return customer
