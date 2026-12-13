# Results of `scripts/aa_simulation.py`

Auto-generated -- do not edit by hand.

**A/A test on REAL data: no treatment was applied, outcomes are the unchanged historical
outcomes.** Each run re-assigns customers with a different salt and applies the pre-registered
primary test (share of 1-2 reviews among delivered orders, two-proportion z-test, alpha 0.05).

## Registered salt (cross-checked against `sql/03_ab_test.sql`)

| item | value |
|---|---|
| registered salt | sql-ab-case/phase3/delivery-buffer/v1 |
| difference (treatment - control) | +0.00268 |
| 95% CI | -0.00156 to +0.00691 |
| p-value | 0.2156 |
| SRM p-value (customers) | 0.8211 |

## 1,000 salts

| item | value |
|---|---|
| runs (salts) | 1,000 |
| primary tests with p < 0.05 (false positives) | 58 (5.80%) |
| false-positive rate, 95% Wilson CI | 4.51% - 7.42% |
| SRM alarms at p < 0.001 (customers) | 0 (0.00%) |
| SRM p < 0.05 (customers), for reference | 55 (5.50%) |
| p-value uniformity: chi-square, 20 bins, 19 df | 12.76 |
| uniformity p-value (Wilson-Hilferty approx.) | 0.8511 |
| mean A/A difference (should be ~0) | +0.000070 |
| SD of A/A differences across salts | 0.002213 |
| mean standard error reported by the test | 0.002161 |
| share of 95% CIs containing 0 | 94.20% |

## p-value histogram (20 bins of width 0.05; expected 50 per bin if uniform)

| bin | count |
|---|---|
| 0.00-0.05 | 58 |
| 0.05-0.10 | 43 |
| 0.10-0.15 | 55 |
| 0.15-0.20 | 60 |
| 0.20-0.25 | 49 |
| 0.25-0.30 | 48 |
| 0.30-0.35 | 49 |
| 0.35-0.40 | 52 |
| 0.40-0.45 | 44 |
| 0.45-0.50 | 56 |
| 0.50-0.55 | 53 |
| 0.55-0.60 | 39 |
| 0.60-0.65 | 52 |
| 0.65-0.70 | 46 |
| 0.70-0.75 | 49 |
| 0.75-0.80 | 47 |
| 0.80-0.85 | 42 |
| 0.85-0.90 | 47 |
| 0.90-0.95 | 59 |
| 0.95-1.00 | 52 |
