"""Generator parameters. Every number here is an assumption for synthetic data (06-tasks.md, T-13) unless the spec
(docs: spec 6.6) fixes it; the spec-fixed ones are marked."""

from dataclasses import dataclass
from datetime import datetime, timezone


@dataclass(frozen=True)
class GeneratorConfig:
    seed: int = 42
    end: datetime = datetime(2026, 11, 2, 0, 0, tzinfo=timezone.utc)  # exclusive; aligned to 15 minutes
    days: int = 30
    interval_minutes: int = 15  # spec D-01

    # Topology: feeders x transformers x meters. MTR-0001..0003 (TR-01) are the scenario meters (spec 8).
    feeders: int = 4
    transformers_per_feeder: int = 10
    meters_per_transformer: int = 50

    # Consumption (spec 6.6 gives the shape only).
    daily_kwh_min: float = 6.0
    daily_kwh_max: float = 10.0
    noise_sd: float = 0.08
    weekend_factor: float = 1.10
    season_amplitude: float = 0.10
    local_utc_offset_minutes: int = 330  # IST; peaks are in local time

    # Losses. Technical 6-8 % is fixed by spec 6.6.
    technical_loss_min: float = 0.06
    technical_loss_max: float = 0.08
    feeder_line_loss_min: float = 0.005
    feeder_line_loss_max: float = 0.010
    hotspot_transformer_ratio: float = 0.5  # share of transformers with commercial loss (never TR-01)
    hotspot_loss_min: float = 0.32  # total loss rate of a hotspot transformer, seen from the meters
    hotspot_loss_max: float = 0.36
    theft_meter_ratio: float = 0.24  # tampered meters inside a hotspot transformer
    theft_metered_min: float = 0.25  # share of true consumption a tampered meter still records
    theft_metered_max: float = 0.45
    # Legitimate low consumption (vacant or small homes): look like theft by peer ratio but are negatives.
    legit_low_ratio: float = 0.03
    legit_low_daily_kwh_min: float = 2.0
    legit_low_daily_kwh_max: float = 3.5
    technical_loss_jitter: float = 0.002  # per-interval variation around each transformer's fixed technical loss

    # Data quality (spec 6.6).
    missing_probability: float = 0.005

    # Customers.
    prepaid_ratio: float = 0.60
    vulnerable_ratio: float = 0.03
    language_weights: tuple[tuple[str, float], ...] = (("hi", 0.60), ("en", 0.35), ("ja", 0.05))
    time_zone: str = "Asia/Kolkata"

    # Prepaid balance (INR). Low-credit threshold 100 is spec AQ-03; top-up keeps the normal state above it.
    tariff_inr_per_kwh: float = 7.0
    balance_min: float = 800.0
    balance_max: float = 1500.0
    top_up_below: float = 300.0
    top_up_amount: float = 1000.0

    # Postpaid billing: share of billed amount collected (base collection efficiency about 80 %).
    on_time_payer_ratio: float = 0.70
    partial_payer_paid_min: float = 0.10
    partial_payer_paid_max: float = 0.60
    billing_periods: int = 6  # monthly bills (02-spec D-68, user decision 2026-11-05)
    billing_due_days: int = 15
    # Unpaid customers in the normal state were already reminded; the reminder interval (14 days) must not expire
    # during the demo window right after `end` (03 D-60, R-26).
    reminder_interval_days: int = 14
    last_notice_max_days_before_end: int = 3

    @property
    def intervals_per_day(self) -> int:
        return 24 * 60 // self.interval_minutes

    @property
    def meter_count(self) -> int:
        return self.feeders * self.transformers_per_feeder * self.meters_per_transformer

    def validate(self) -> None:
        if self.end.tzinfo is None or self.end.utcoffset().total_seconds() != 0:
            raise ValueError("end must be timezone-aware UTC")
        if self.end.minute % self.interval_minutes or self.end.second or self.end.microsecond:
            raise ValueError("end must be aligned to the interval")
        if self.days < 1 or self.meter_count < 3:
            raise ValueError("need at least one day and the three scenario meters")
        if not 0 <= self.hotspot_transformer_ratio < 1:
            raise ValueError("hotspot_transformer_ratio must be in [0, 1)")
