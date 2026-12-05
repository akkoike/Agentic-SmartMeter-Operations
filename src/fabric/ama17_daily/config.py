"""Settings of the daily processing. Every number is a demo setting (assumption) unless the spec fixes it."""

from dataclasses import dataclass


@dataclass(frozen=True)
class DailyConfig:
    loss_threshold: float = 0.10  # absolute loss rate recorded as "threshold exceeded" only (spec 6.6, D-67 (a))
    deterioration_points: float = 2.0  # A-01 proposes only when the loss rate rises this much above its baseline
    baseline_days: int = 28  # baseline = mean loss rate of the previous 28 days, the day itself excluded
    min_baseline_days: int = 7  # fewer days of history: no baseline, no deterioration judgement
    tariff_inr_per_kwh: float = 7.0  # prepaid spending estimate (spec 6.6)
    spending_days: int = 7  # days of consumption used for the prepaid "days left" estimate
    peer_days: int = 7  # window of the peer ratio (consumption against the other meters of the transformer)
