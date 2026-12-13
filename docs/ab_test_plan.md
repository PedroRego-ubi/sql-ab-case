# Pre-registered plan: delivery-promise buffer experiment

| | |
|---|---|
| Status | **Pre-registered.** Committed on its own, before any analysis code (`sql/03_ab_test.sql`, `scripts/aa_simulation.py`, `scripts/power_simulation.py`) exists. |
| Registered | 2026-12-13 |
| Design inputs | [`sql/03a_design_inputs.sql`](../sql/03a_design_inputs.sql) -> [`results/03a_design_inputs.md`](../results/03a_design_inputs.md). Every number below comes from that file; the query name is given in brackets. |
| Deviations | Any change after registration is logged in section 10 with its reason. |

## 0. What this experiment can and cannot be (honesty statement)

The Olist data is historical: **no customer ever saw a different promise**. Nothing in this
repository can measure the real effect of the intervention. Phase 3 therefore delivers:

1. this **design**, written exactly as it would be for a live test;
2. the **analysis pipeline**, validated on the real data with **no treatment** (an A/A test),
   including 1,000 re-randomisations to check the false-positive rate;
3. a **simulation with an injected effect** to measure empirical power, bias and CI coverage.

Every effect reported from (3) is **SIMULATED** and must be labelled as such wherever it appears.

## 1. Problem and hypothesis

Late delivery is the largest loss in the post-purchase funnel (6,531 orders, Phase 2) and costs
about one review star from the first late day (4.29 on time vs 3.29 at 1-3 days late). Part of that
damage may come from **missing the promise**, not from the delivery time itself.

- **H0:** the share of 1-2 reviews among delivered orders is the same in treatment and control.
- **H1 (two-sided):** it differs. The expected direction is lower in treatment.

## 2. Intervention

Treatment customers are shown a promised delivery date of **`estimated_delivery_date + 7` days**
(B = 7). Control customers see the current estimate. Logistics are unchanged: only the promise
moves, so an order delivered 1-7 days after the current estimate counts as on time in treatment.

**Why B = 7.** The expected effect grows faster than linearly with B, because each additional
day recovers orders whose reviews are worse (`counterfactual_by_buffer`), and the required
sample size falls accordingly (`sample_size_by_buffer`):

| B (days) | Late orders recovered | Expected change in 1-2 share | n per group | Enrolment weeks | Median promise |
|---:|---:|---:|---:|---:|---|
| 3 | 28.61% | -0.44 pp | 89,894 | 114 | 24 -> 27 days |
| 5 | 42.39% | -0.91 pp | 21,073 | 27 | 24 -> 29 days |
| 6 | 48.81% | -1.20 pp | 12,047 | 16 | 24 -> 30 days |
| **7** | **56.20%** | **-1.51 pp** | **7,448** | **10** | **24 -> 31 days** |

Selection rule: **the smallest B whose enrolment fits in 12 weeks** at the current volume.
B <= 4 needs a year or more (`sample_size_by_buffer`), and B = 6 needs 16 weeks. B = 7 is the
only buffer in the range that can be tested in about a quarter.

The cost is real: the median promise grows from 24 to 31 days (+29.17%,
`promise_cost_by_buffer`), while the median actual delivery takes 10 days
(`promised_lead_time`). A longer promise can reduce checkout conversion. That is the main risk of
this test (section 5).

## 3. Randomisation

- **Unit:** customer, `customers.customer_unique_id` (never `customer_id`, which is per order).
  All orders of a customer get the same arm.
- **Assignment:** deterministic hash with a fixed salt, 50/50:
  `bucket = int(first 8 hex digits of md5('sql-ab-case/phase3/delivery-buffer/v1' || ':' || customer_unique_id), 16) mod 2`;
  `bucket = 0` -> control, `bucket = 1` -> treatment.
- **Clustering:** the metric is per order but randomisation is per customer. In the metric's
  population there are 1.0331 orders per customer and the cluster-robust (delta-method) variance
  is 1.0247x the naive binomial variance (`design_effect`). The sample size is inflated by that
  factor; an order-level z-test is the pre-registered primary test, and the cluster-robust SE is
  reported as a sensitivity check.

## 4. Metrics

**Primary**
- **Share of 1-2 reviews** = delivered orders whose latest answered review has score 1 or 2 /
  delivered orders with a review. Orders placed during enrolment; reviews counted until the end
  of follow-up. Baseline **12.80%** (12,228 / 95,561), per-order SD 0.3341
  (`primary_metric_baseline`).

**Secondary** (reported, not used to decide)
- Average review score among delivered reviewed orders. Baseline 4.1563, SD 1.2844.
- On-time share of delivered orders, **measured against the promise each customer saw**.
  Baseline 93.21%; expected 97.03% with B = 7 (`counterfactual_by_buffer`).

**Exploratory** (reported, never decisive)
- 90-day repeat purchase per customer (Phase 2 definition). **This test is heavily
  underpowered for it.** Under the same counterfactual, the expected effect is about +0.01 pp
  and would need 12,739,587 customers per group. Even a 10% relative lift (1.31% -> 1.44%) would
  need 124,067 customers per group (`repeat90_sample_size`).

**Guardrails**
- **Checkout conversion: NOT measurable in this dataset**, which has no visits or carts. In a live
  test it is **mandatory**: a longer promise is the most likely way this change loses money. A
  significant drop in conversion **vetoes the launch** even if reviews improve.
- **Cancellation rate** = orders with status `canceled` / orders placed. Baseline 0.59%
  (580 / 99,092; `cancellation_baseline`). With about 8,200 orders per group, only an increase of
  0.33 pp or more is detectable at 80% power (`cancellation_guardrail_mde_by_buffer`). The guardrail
  is weak and is treated as an alarm, not as proof of safety.

## 5. Expected effect, MDE, power, sample size and duration

| Item | Value | Source |
|---|---|---|
| Expected effect on the primary metric | **12.80% -> 11.28%, -1.51 pp (-11.82% relative)** | `counterfactual_by_buffer` |
| How the effect is derived | Orders 1-7 days late (3.77% of reviewed delivered orders) take the 1-2 share of on-time orders (9.25%) instead of their own | `counterfactual_by_buffer`, `primary_metric_baseline` |
| Expected effect on average score | +0.059 | `counterfactual_by_buffer` |
| MDE (= expected effect) | **1.51 pp absolute** | `sample_size_by_buffer` |
| alpha / power | 0.05 two-sided / 0.80 | -- |
| n per group (delivered reviewed orders) | **7,448** (7,268 before the 1.0247 design effect) | `sample_size_by_buffer` |
| Weekly volume (median, 2018-01..08) | 1,581 delivered reviewed orders; 1,640 orders placed | `weekly_volume_summary` |
| Enrolment | **10 weeks** (9.4 exact) | `sample_size_by_buffer` |
| Follow-up after enrolment ends | **5 weeks**: 95% of reviews arrive within 31 days of purchase | `purchase_to_review_days` |
| **Total duration** | **15 weeks** | -- |

**The expected effect is an upper bound.** It assumes that missing the promise causes all of
the extra bad reviews, and that delivery time itself plays no part. If the true effect is
smaller, the planned test has little power to detect it (`power_if_effect_is_smaller`):

| True effect as a share of the expected effect | 25% | 50% | 75% | 100% |
|---|---:|---:|---:|---:|
| Power with 7,448 per group | 10.15% | 28.17% | 55.06% | 80.00% |

## 6. Analysis rules (fixed before seeing any result)

1. **No peeking.** No metric is computed by arm before the end of follow-up. The only check
   during enrolment is the sample count per arm (see "extend" below).
2. **Sample-ratio mismatch (SRM):** chi-square goodness-of-fit test on **customers** per arm
   against 50/50 (orders per arm are also reported). **If p < 0.001, stop: the result is invalid.**
   Fix the assignment and restart.
3. **Primary test:** two-proportion z-test (pooled SE) on the share of 1-2 reviews,
   treatment - control; **95% CI of the difference** with the unpooled SE; two-sided p-value.
   The cluster-robust (delta-method) SE is reported as sensitivity.
4. Secondary metrics: difference with 95% CI (z-test on proportions; Welch z for the mean
   score). No multiplicity correction; they are descriptive.
5. Analysis code: `sql/03_ab_test.sql`. It must reproduce the assignment of section 3 exactly.

## 7. Decision rule

- **Launch** only if all of these hold:
  - no SRM;
  - the primary difference is significant (p < 0.05) and negative (fewer 1-2 reviews);
  - the cancellation guardrail is not breached (the CI of its difference does not lie entirely
    above 0);
  - in a live test, conversion is not significantly lower.

  **In this repository conversion cannot be measured, so no launch decision can be made from
  this data.**
- **Do not launch** if any guardrail is breached, if the primary effect is in the harmful
  direction, or if the primary result is not significant. A non-significant result means the
  effect, if any, is below what this design can detect. It is **not** re-tested by extending
  this experiment; a smaller or targeted buffer would need a new pre-registered test.
- **Extend** only for a reason decided **without** looking at outcomes: if at the end of the
  10 weeks either arm has fewer than 7,448 delivered reviewed orders, enrolment continues week by
  week until both arms reach it. Follow-up then runs for 5 weeks after the last enrolment week.
  Extending because the p-value "is close" is not allowed.

## 8. Validation plan for this repository (no real treatment exists)

- **A/A on real data:** run `sql/03_ab_test.sql` with the registered salt on the 2017-01..2018-08
  orders, without changing any outcome. Expected: no SRM and no significant difference.
- **A/A at scale:** repeat the assignment with 1,000 different salts. Expected: about 5% of
  primary tests with p < 0.05, and a uniform p-value histogram.
- **Simulation with an injected effect (SIMULATED):** sample 7,448 orders per group from the real
  population. In treatment, orders 1-7 days late become on time and their score is re-drawn from
  the real score distribution of on-time orders. Run 1,000 times and report empirical power, bias
  of the estimated effect and coverage of the 95% CI. Compare the empirical power with the 80%
  planned here.

## 9. Known limitations

- The conversion guardrail cannot be observed; in a live test it could veto the launch.
- The expected effect is an upper bound from a deterministic counterfactual, not an estimate.
- The metric is conditional on delivery and on the customer reviewing. If the promise changed
  who reviews, this conditioning could bias the comparison. The review rate per arm should be
  reported in a live test.
- Volume and lateness are seasonal (on-time share fell to 81.04% for 2018-03 purchases, Phase 2),
  so the effect depends on when the test runs.

## 10. Deviations from this plan

None at registration. Logged afterwards (the text above is unchanged since commit 9a16e6f):

- **Addition (not a change):** `scripts/power_simulation.py` also simulates a *half* effect (each
  affected order re-drawn with probability 0.5), to check the power curve of section 5. The
  pre-registered full-effect scenario is reported first and is unchanged.
- **Implementation detail:** the A/A over 1,000 salts uses the fixed salt list
  `aa-validation/salt-0000` .. `salt-0999`, so no random seed is involved. The power simulation
  uses seed 20261213 and per-run salts `power-sim/run-NNNN`.
