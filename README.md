# sql-ab-case -- funnel, cohort and repeat-purchase analytics on the Olist marketplace

A product-analytics case study in SQL (DuckDB) on ~100k real e-commerce orders.
**Phase 3 of 4:** data-quality audit, post-purchase funnel with on-time delivery, review
outcomes, customer cohorts, the drivers of repeat purchase, and a pre-registered A/B test design
validated with A/A tests on real data and a clearly labelled simulation.

> Every number in this README is produced by a versioned SQL file and saved verbatim in
> [`results/`](results/). Each number links to the query (`file -> @query name`) that produced it.

## 1. Business questions

1. **After a customer places an order, where does the marketplace lose it -- and which
   customer states and product categories lose disproportionately more?** (Phase 1, revised)
2. **Do customers come back, and what about their first purchase is associated with coming
   back?** (Phase 2)
3. **Would a longer delivery promise reduce bad reviews, and how would we know?** (Phase 3)

Every order that is not delivered, or delivered late, is a refund, a support ticket and a
customer less likely to return. Knowing *which step* fails and *where* tells you which team
owns the fix (payments, seller operations, logistics); knowing *how rarely* customers return
tells you whether the business runs on acquisition or on loyalty.

## 2. Dataset

[Brazilian E-Commerce Public Dataset by Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce)
(Kaggle `olistbr/brazilian-ecommerce`, CC BY-NC-SA 4.0): 99,441 orders placed on the Olist
marketplace between 2016-09-04 and 2018-10-17, with items, payments, reviews, customers,
sellers and products in 9 relational tables.
Full schema, keys and relationships: [`data/dictionary.md`](data/dictionary.md).

## 3. Limitations (read first)

1. **No visit, session or cart data.** The dataset starts at a *placed order*, so the funnel is
   a **post-purchase (fulfilment) funnel**, not an acquisition funnel.
2. **Reviews are not a funnel stage.** 95.89% of *undelivered* orders also have a review and
   4,769 reviews were answered before delivery
   (`sql/00_data_quality.sql -> reviews_for_undelivered_orders, out_of_order_timestamps`).
   Since Phase 2, reviews are an *outcome* metric reported by delivery outcome.
3. **Order capture is incomplete after 2018-08-22.** Daily orders fall below 60% of their
   trailing 28-day mean on 2018-08-23 and never recover (`sql/00_data_quality.sql -> daily_volume_tail`).
   Monthly *volumes* for 2018-08 are therefore incomplete, and every cohort metric is
   censored at **2018-08-22** (section 6).
4. **"Shipped but not delivered" cannot be split into lost parcels vs. missing delivery records.**
5. **Segment comparisons are screenings, not formal tests.** 95% intervals, no
   multiple-comparison correction (27 states, 10 categories).
6. **Repeat-purchase drivers are correlations, not causes** (section 7). Customers self-select
   into regions, categories and baskets; nothing here is randomised. That is why Phase 3 is an
   A/B test.
7. **No experiment was actually run.** Phase 3 validates a design and its pipeline on historical
   data (A/A, real) and measures power with an injected effect (**SIMULATED**, section 8). No
   effect of the intervention is measured anywhere in this repository.

## 4. Metric definitions

### 4.1 Funnel (unit: one order, `orders.order_id`)

| Stage | Definition (exact column) |
|---|---|
| 1. Order placed | `orders.order_purchase_timestamp IS NOT NULL` (all orders) |
| 2. Payment approved | `orders.order_approved_at IS NOT NULL` |
| 3. Shipped | `orders.order_delivered_carrier_date IS NOT NULL` (handed to the carrier) |
| 4. Delivered | `orders.order_delivered_customer_date IS NOT NULL` |
| 5. Delivered on time | `order_delivered_customer_date::DATE <= order_estimated_delivery_date::DATE` |

Stage 5 compares **dates, not timestamps**: the estimate is a date (time 00:00:00), so a
timestamp comparison would call an order delivered at 14:00 on the promised day "late".

| Metric | Definition |
|---|---|
| Reached stage *k* (strict) | Order has the events of stages 1..*k* (monotone funnel). |
| Step / cumulative conversion | stage *k* / stage *k-1*; stage *k* / orders placed |
| 95% CI of a rate | Wilson score interval |
| Loss index (state) | state's share of orders lost at a step / state's share of orders placed |
| Delivery outcome | `not_delivered` (no delivery date) / `on_time` / `late` (raw delivery date, day grain) |
| Days late | delivered date - estimated date (>= 1 for late orders) |
| Order review score | score of the order's latest answered review (547 orders have 2-3 reviews) |
| Average score, 95% CI | mean +/- 1.96 x SD / sqrt(n), orders with a review |
| % scores 1-2 | reviewed orders with score <= 2 / reviewed orders (Wilson CI) |

Double-counting rules (header of [`sql/01_funnel.sql`](sql/01_funnel.sql)): one row per order;
one **primary category** per order (highest summed item price; 0.80% of orders span 2-3
categories); orders without items -> `(no items)`; categories are benchmarked against orders
*with* items. Out-of-order timestamps are kept and flagged.

**Funnel window:** purchases 2017-01-01 .. 2018-08-31. 2016 (329 orders, ramp-up, no orders in
2016-11) and 2018-09/10 (20 orders, 0% delivered) are excluded
(`sql/01_funnel.sql -> window_sensitivity`). 2018-08 is kept for *rates* (its orders convert like
the rest of 2018: delivered 97.53% vs 97.12%-98.85% in 2018-01..07), but its *volume* is incomplete.

### 4.2 Cohorts (unit: one customer)

| Term | Definition ([`sql/02_cohorts.sql`](sql/02_cohorts.sql)) |
|---|---|
| Customer | `customers.customer_unique_id` -- **never** `customer_id`, which Olist issues per order |
| Valid order | `order_approved_at IS NOT NULL` and `order_status NOT IN ('canceled','unavailable')` |
| First purchase | earliest valid purchase date, computed on **all** data (incl. 2016) |
| Cohort | calendar month of the first purchase; reported for 2017-01 .. 2018-08 |
| Purchase day | all valid orders of a customer on one calendar day = one purchase |
| Repeat purchase | a valid purchase on a **different day** after the first purchase date |
| Data cutoff | **2018-08-22**: day before the first day (from 2018-06-01) that starts 7 consecutive days below 60% of the trailing 28-day mean |
| Retention N (30/60/90) | customers with a repeat purchase within N days / customers whose first purchase + N days <= cutoff |
| Retention matrix cell (c, k) | % of cohort c with a purchase day in calendar month c+k; NULL if that month ends after the cutoff (not observable), never 0 |

## 5. Results -- funnel

### 5.1 Overall funnel (99,092 orders)

Source: [`sql/01_funnel.sql`](sql/01_funnel.sql) -> `funnel_total`, `lost_orders_by_status`
(output: [`results/01_funnel.md`](results/01_funnel.md)).

| Stage | Orders | Step conversion | Cumulative | Orders lost at step |
|---|---:|---:|---:|---:|
| Order placed | 99,092 | -- | 100.00% | -- |
| Payment approved | 98,957 | 99.86% | 99.86% | 135 |
| Shipped | 97,362 | 98.39% | 98.25% | 1,595 |
| Delivered | 96,189 | 98.80% | 97.07% | 1,173 |
| **Delivered on time** | **89,658** | **93.21%** | **90.48%** | **6,531** |

- **Lateness is the biggest leak in the funnel:** 6,531 delivered orders arrived after the
  promised date -- 4x the seller hand-off loss (1,595) and 5.6x the last-mile loss (1,173).
- Lateness is seasonal: the on-time share of delivered orders fell to 87.60% for 2017-11
  purchases and 81.04% for 2018-03, against 96.97%-97.21% in 2017-05..08 (`on_time_by_month`).
- The seller hand-off loss is mostly `unavailable` (602), `canceled` (394), `processing` (299) and
  `invoiced` (296) orders; 1,097 of the 1,173 last-mile losses are still `shipped`, at every
  purchase quarter (0.87%-1.65%), so this is not right-censoring
  (`stuck_in_transit_by_purchase_quarter`).

### 5.2 By customer state

Source: `sql/01_funnel.sql` -> `funnel_by_state` (all 27 states with CIs), `loss_concentration_by_state`.
Total cumulative on-time: 90.48%.

| State | Orders | Shipped -> delivered | Delivered -> on time | Cum. on time [95% CI] | vs. total | Loss index (not delivered) |
|---|---:|---:|---:|---|---|---:|
| SP | 41,621 | 99.11% | 95.50% | 92.69% [92.43, 92.93] | above | 0.73 |
| RJ | 12,792 | 97.59% | 87.85% | 84.53% [83.89, 85.15] | **below** | **2.01** |
| MG | 11,591 | 99.33% | 95.41% | 93.15% [92.68, 93.60] | above | 0.55 |
| RS | 5,441 | 99.33% | 93.90% | 91.89% [91.14, 92.59] | above | 0.56 |
| PR | 5,025 | 99.37% | 95.94% | 93.61% [92.90, 94.26] | above | 0.52 |
| BA | 3,376 | 97.86% | 87.83% | 84.63% [83.37, 85.80] | **below** | **1.78** |
| PE | 1,645 | 97.78% | 90.36% | 87.17% [85.47, 88.70] | **below** | 1.85 |
| CE | 1,328 | 97.10% | 86.16% | 82.53% [80.39, 84.48] | **below** | **2.42** |

- **Rio de Janeiro** has 12.91% of orders but 25.92% of shipped-but-not-delivered losses, and
  only 84.53% of its orders arrive on time (vs 92.69% in SP).
- **The Northeast repeats the pattern:** BA, CE and PE are below the total on time; the lowest
  rates are AL 75.67% [71.30, 79.57] and MA 79.00% [75.93, 81.78]. South/Southeast (SP, MG, RS,
  PR) are above.

### 5.3 By product category (top 10)

Source: `sql/01_funnel.sql` -> `funnel_by_top10_category`, `funnel_benchmarks`. Benchmark = orders
with at least one item (cumulative delivered 97.80%, on time 91.16%). The top 10 hold 62.55% of
orders. Category matters far less than geography: cumulative on-time ranges from 90.43%
(watches_gifts) to 92.27% (housewares); only housewares (above) and health_beauty (90.55%
[89.92, 91.14], below) are distinguishable from the benchmark on time, and only bed_bath_table
(98.45%) on delivered. The 602 `unavailable` orders have no items and cannot be attributed to
any category.

### 5.4 Reviews as an outcome of delivery

Source: `sql/01_funnel.sql` -> `review_by_delivery_outcome`, `review_by_days_late`.

| Delivery outcome | Orders | Reviewed | Avg. score [95% CI] | % scores 1-2 [95% CI] |
|---|---:|---:|---|---|
| On time | 89,672 | 89,182 | 4.29 [4.28, 4.30] | 9.25% [9.06, 9.44] |
| Late 1-3 days | 1,869 | 1,851 | 3.29 [3.22, 3.36] | 32.14% [30.06, 34.31] |
| Late 4-7 days | 1,802 | 1,748 | 2.10 [2.03, 2.17] | 67.68% [65.45, 69.83] |
| Late 8+ days | 2,861 | 2,780 | 1.70 [1.65, 1.74] | 79.24% [77.70, 80.71] |
| *All late* | 6,532 | 6,379 | 2.27 [2.23, 2.31] | 62.41% [61.21, 63.59] |
| Not delivered | 2,888 | 2,769 | 1.75 [1.70, 1.80] | 77.79% [76.20, 79.30] |

**One to three days late already costs a full star** (4.29 -> 3.29) and multiplies the share of
1-2 scores by 3.5 (9.25% -> 32.14%); from 8 days late the review is as bad as for an order that never arrived.

## 6. Cohorts & repeat purchase

![90-day repeat rate by delivery outcome of the first order](results/figures/repeat90_by_delivery_outcome.png)

**Conclusion.** Olist is an acquisition business, not a loyalty one: only **1.31%** of new
customers buy again within 90 days, and 97.84% of customers in the 2017-01..2018-08 cohorts
made a single purchase up to the cutoff. A bad first delivery is associated with a lower repeat
rate (late 1.02% vs on time 1.33%), but the gap is small next to the overall level and only
borderline significant -- lateness hurts reviews far more visibly than it hurts return visits.

Figure: [`scripts/plot_repeat_by_experience.py`](scripts/plot_repeat_by_experience.py), which
plots `sql/02b_repeat_drivers.sql -> repeat90_by_delivery_outcome`.

### 6.1 Retention at 30 / 60 / 90 days

Source: [`sql/02_cohorts.sql`](sql/02_cohorts.sql) -> `retention_summary`
(output: [`results/02_cohorts.md`](results/02_cohorts.md)). Cutoff 2018-08-22
(`data_cutoff_used`); 535 orders placed after it are ignored.

| Horizon | Eligible customers | Repeaters | Retention [95% CI] | Last eligible first purchase |
|---|---:|---:|---|---|
| 30 days | 86,605 | 573 | 0.66% [0.61, 0.72] | 2018-07-23 |
| 60 days | 81,068 | 838 | 1.03% [0.97, 1.11] | 2018-06-23 |
| 90 days | 75,711 | 992 | **1.31% [1.23, 1.39]** | 2018-05-24 |

- **Why not "~3%"?** 3.12% of customers have >= 2 orders of any status. Each rule of the
  definition lowers it (`repeat_definition_reconciliation`): valid orders only 3.04%;
  same-day orders as one purchase **2.17%** (823 customers had several valid orders, all on a
  single day); within 90 days and observable 1.31%.
- 90-day retention is flat across cohorts: 0.93%-1.89% for every cohort with 90 days observed,
  with no upward trend (`retention_by_cohort_month`).
- Among customers who did return, the median time to the second purchase is 74 days and only
  29.82% came back within 30 days (`days_to_second_purchase`).
- 10 customers who first bought in 2016 bought again in the window: computing the first
  purchase on all data keeps them out of the 2017-2018 "new" cohorts (`first_purchase_before_window`).

### 6.2 Monthly retention matrix

`sql/02_cohorts.sql -> retention_matrix_pct` (full table in `results/02_cohorts.md`): % of each
cohort with a purchase in month *k* after the first purchase, months 0-12. Every observable cell
from month 1 on is between 0.00% and 0.71%; cells whose month ends after the cutoff are empty
(e.g. the 2018-07 cohort has no observable month 1, the 2018-08 cohort none at all).

## 7. What is associated with a 90-day repeat purchase

Source: [`sql/02b_repeat_drivers.sql`](sql/02b_repeat_drivers.sql)
(output: [`results/02b_repeat_drivers.md`](results/02b_repeat_drivers.md)). Population: the
75,711 customers observable for 90 days; attributes of their **first order** (earliest order of
the first purchase day).

> **This is correlation, not causation.** Customers choose their region, category and basket,
> and a late delivery is not random (it depends on region and season). Any of these could
> drive repeat purchase through a third factor. Phase 3 therefore tests a change with a
> randomised A/B test instead of reading it off this table.

Factors ranked by the gap between their best and worst level (levels with >= 500 customers,
missing-value levels excluded; `factor_spread`):

| Factor | Best level [95% CI] | Worst level [95% CI] | CIs overlap? |
|---|---|---|---|
| Category (top 10) | bed_bath_table 1.99% [1.69, 2.35] | cool_stuff 0.57% [0.36, 0.89] | no |
| State (top 10) | ES 1.95% [1.38, 2.76] | PR 0.96% [0.70, 1.32] | no |
| Review score | 5: 1.45% [1.35, 1.57] | 2: 1.02% [0.69, 1.50] | yes |
| Delivery outcome | not delivered 1.36% [0.88, 2.10] | late 1.02% [0.79, 1.32] | yes |
| Freight share quartile | Q4 1.37% [1.22, 1.55] | Q3 1.28% [1.13, 1.45] | yes |

- With 10 levels, the extremes of category and state are partly picked by chance; read them as
  upper bounds.
- Endpoint contrasts of the two ordered factors (`pairwise_contrasts`): review 5 vs 1 =
  1.45% vs 1.05% (z = 2.91); on time vs late = 1.33% vs 1.02% (z = 1.99, borderline).
- **Freight share shows no association with repeat purchase** (1.28%-1.37% across quartiles).
  An observational null does not prove that free shipping would have no effect (confounders can
  cancel out), but it gives **no evidence to prioritise a free-shipping test**, and the dataset
  cannot measure the conversion effect such a test would mainly target. Phase 3 therefore tests a
  delivery-promise buffer instead, aimed at the funnel's largest leak (section 8).

### 7.1 Order value and freight baseline (context)

Prepared in Phase 2 for a free-shipping test that was dropped in Phase 3 (see above); kept as
descriptive context.

Source: `sql/02b_repeat_drivers.sql -> baseline_order_value_and_freight, baseline_freight_above_20pct, baseline_repeat_90`.
Order value = items + freight (BRL); freight share = freight / order value. 97,891 valid orders
with items, 2017-01..2018-08:

| Metric | Mean | SD | P25 | Median | P75 | P90 |
|---|---:|---:|---:|---:|---:|---:|
| Order value (BRL) | 160.20 | 219.21 | 61.96 | 105.28 | 176.70 | 306.94 |
| Freight (BRL) | 22.82 | 21.65 | 13.86 | 17.18 | 24.04 | 39.48 |
| Freight share | 20.89% | 12.58% | 11.66% | 18.33% | 27.57% | 38.37% |

- **44.58%** of orders pay freight above 20% of the order value (43.86% of first orders).
- **90-day repeat rate: 1.31%** (992 / 75,711), per-customer SD **0.1137** (= sqrt(p(1-p))),
  standard error 0.0004, 95% CI [1.23%, 1.39%].

## 8. A/B test: delivery-promise buffer (Phase 3)

> **Read this first.** The data is historical: **no customer ever saw a different promise**, so
> nothing here measures the real effect of the intervention. Phase 3 delivers (1) a
> **pre-registered design**, (2) the analysis pipeline **validated with A/A tests on the real data**,
> and (3) a **simulation with an injected effect**. Every effect from (3) is labelled
> **SIMULATED**.

**Pre-registration:** [`docs/ab_test_plan.md`](docs/ab_test_plan.md), committed on its own in
[`9a16e6f`](https://github.com/PedroRego-ubi/sql-ab-case/commit/9a16e6f1962eb114af512b40ffc7b3fb9f784621)
before any analysis code existed. To verify the order:
`git log --reverse --format="%h %ci %s" -- docs/ab_test_plan.md sql/03_ab_test.sql scripts/aa_simulation.py scripts/power_simulation.py`.

**Why this intervention.** Lateness is the largest leak in the funnel (6,531 orders, 5.1), and 1-3
days late already costs a full review star (5.4). Treatment customers would see a promise of
`estimated_delivery_date + B` days, with logistics unchanged. Free shipping was dropped (section 7).

### 8.1 Design

Source: [`sql/03a_design_inputs.sql`](sql/03a_design_inputs.sql) -> [`results/03a_design_inputs.md`](results/03a_design_inputs.md); full rationale in the plan.

- **Primary metric:** share of 1-2 reviews among delivered orders (latest review). Baseline
  **12.80%** (12,228 / 95,561), per-order SD 0.3341 (`primary_metric_baseline`). Secondary:
  average score (4.1563) and on-time share (93.21%). Exploratory: 90-day repeat purchase.
- **B = 7 days.** It is the smallest buffer whose test fits in 12 weeks of enrolment
  (`sample_size_by_buffer`). B = 6 needs 16 weeks, and B <= 4 needs a year or more. It recovers
  56.20% of late orders and costs a median promise of 31 instead of 24 days (+29.17%,
  `promise_cost_by_buffer`).
- **Expected effect (upper bound):** 12.80% -> 11.28%, **-1.51 pp** (`counterfactual_by_buffer`),
  assuming orders 1-7 days late get the 1-2 share of on-time orders (9.25%).
- **MDE 1.51 pp, alpha 0.05 two-sided, power 80%: 7,448 delivered reviewed orders per group**,
  after a 1.0247 clustering design effect (`design_effect`). Duration: **10 weeks of enrolment +
  5 weeks of follow-up** (`weekly_volume_summary`, `purchase_to_review_days`).
- **If the true effect is half the upper bound, power is only 28.17%**
  (`power_if_effect_is_smaller`).
- Randomisation by `customer_unique_id` with a fixed-salt md5 hash, 50/50. SRM is checked with
  chi-square and the test is invalid if p < 0.001. Primary test: two-proportion z-test with a
  95% CI of the difference.
- 90-day repeat is hopelessly underpowered: the expected effect would need 12,739,587 customers
  per group, and even a 10% lift would need 124,067 (`repeat90_sample_size`).
- **Guardrails:** cancellation (0.59%; only a +0.33 pp increase is detectable,
  `cancellation_guardrail_mde_by_buffer`). **Conversion is not measurable in this dataset.** In a
  live test it would be mandatory and could veto the launch.

### 8.2 A/A test on the real data (REAL, no treatment)

Source: [`sql/03_ab_test.sql`](sql/03_ab_test.sql) -> [`results/03_ab_test.md`](results/03_ab_test.md),
registered salt, 2017-01..2018-08 orders.

- **No SRM:** 47,922 vs 47,852 customers (p = 0.8211, `srm_check`).
- **Primary:** 12.66% control vs 12.93% "treatment", difference **+0.27 pp [-0.16, +0.69],
  p = 0.2156** -- not significant, as it should be (`ab_test_results`). The cluster-robust SE is
  1.0123x the naive one (`primary_cluster_robust_se`).
- No secondary, guardrail or exploratory metric is significant (all p >= 0.0786).

### 8.3 A/A at scale: 1,000 re-randomisations (REAL data, no treatment)

Source: [`scripts/aa_simulation.py`](scripts/aa_simulation.py) -> [`results/03b_aa_simulation.md`](results/03b_aa_simulation.md).
The registered salt is cross-checked against the SQL output, and Python and SQL assign every one
of 20,000 test customers identically.

![A/A p-value histogram](results/figures/aa_pvalue_histogram.png)

- **False-positive rate 5.80%** (58 / 1,000; 95% CI 4.51%-7.42%, which contains the nominal 5%).
- **p-values are uniform** (chi-square 12.76 on 19 df, p = 0.8511), and there were **0 SRM alarms**
  at p < 0.001.
- The spread of A/A differences (SD 0.002213) is 2.4% larger than the SE the test reports
  (0.002161), consistent with the 1.0247 design effect the plan already budgets for.

### 8.4 SIMULATED power analysis (effect injected by the script)

Source: [`scripts/power_simulation.py`](scripts/power_simulation.py) -> [`results/03c_power_simulation.md`](results/03c_power_simulation.md).
The **SIMULATED** effect model: in treatment, orders 1-7 days late become on time and their score
is re-drawn from the real on-time score distribution. There are 1,000 experiments of 7,448 orders
per group, with seed 20261213.

![SIMULATED estimates](results/figures/power_simulation_estimates.png)

| SIMULATED scenario | Injected effect | Empirical power [95% CI] | Planned power | Bias (MC SE) | 95% CI coverage |
|---|---:|---|---:|---|---:|
| Full effect | -1.51 pp | **80.90%** [78.35, 83.22] | 80.00% | +0.015 pp (0.017) | 95.50% |
| Half effect | -0.76 pp | 26.70% [24.05, 29.53] | 28.17% | +0.019 pp (0.017) | 95.60% |

- **Empirical and planned power agree.** Both planned values lie inside the Monte Carlo
  intervals, the bias is about one Monte Carlo SE (noise), and coverage is nominal. The test is
  slightly conservative: the SE it reports (0.005329) is a little larger than the real spread of
  the estimates (0.005241).
- That agreement is **conditional on the effect model**. The simulation injects exactly the
  upper-bound mechanism used to size the test, so it validates the arithmetic and the pipeline,
  not the size of the real effect.

### 8.5 Recommended decision and limitations

- **Decision: do not launch from this data, and do not run the test as designed without
  instrumenting conversion.** The pipeline is validated: the A/A is clean, the false-positive rate
  is about 5%, and power, bias and coverage behave as planned. But the decision rule
  (`docs/ab_test_plan.md`, section 7) requires a conversion guardrail that this dataset cannot
  provide, and a 29% longer promise is exactly the kind of change that can lose more checkouts
  than it saves in reviews.
- **The design only has power if the effect is close to its upper bound** (28.17% power at half).
  Before a live test, a buffer applied only where lateness is concentrated (RJ and the Northeast,
  section 5.2) could raise the share of treated orders that are affected. That would need its own
  pre-registered design.
- Other limitations: the primary metric is conditional on delivery and on the customer
  reviewing, and lateness is seasonal (81.04% on time for 2018-03 purchases), so results depend on
  when the test runs.

## 9. Data quality

All checks: [`sql/00_data_quality.sql`](sql/00_data_quality.sql) -> [`results/00_data_quality.md`](results/00_data_quality.md).
Primary keys and foreign keys are hard asserts (all pass); each SQL file also asserts its own
grain (one row per order / per customer). Everything else is reported, not fixed.

| Finding | Size | Treatment |
|---|---|---|
| Last months truncated (2018-09: 16 orders, 2018-10: 4) | 20 orders | Excluded from the funnel window |
| Order capture incomplete after 2018-08-22 | 535 orders after cutoff | Cohort cutoff 2018-08-22; 2018-08 volumes not compared |
| 2016 sparse, 2016-11 has no orders | 329 orders | Excluded from the funnel window; used for first purchase |
| Carrier date before approval / before purchase | 1,359 / 166 orders | Kept; ordering not enforced |
| Review answered before delivery; reviews on undelivered orders | 4,769 / 2,843 orders | Review removed from the funnel |
| `delivered` status with no delivery date / without approval | 8 / 14 orders | Strict rule stops them at the first missing event |
| Orders with > 1 review (scores disagree in 202) | 547 orders | Latest review used for scores |
| Customers with several orders on one day only | 823 customers | One purchase (same-day rule) |
| `customer_id` is per order | 99,441 ids vs 96,096 people | Cohorts use `customer_unique_id` |
| Orders without items | 775 orders | `(no items)` bucket |
| Products without category / untranslated categories | 610 products / 2 categories | `(uncategorized)` / Portuguese name |

## 10. How to reproduce

Requires Python 3.10+ and a bash shell (Git Bash on Windows). No Kaggle credentials were needed
with Kaggle CLI 2.2.5; if your CLI asks for them, run `kaggle auth login`.

```bash
pip install -r requirements.txt
./run.sh               # download (if needed) -> load -> checks -> funnel -> cohorts -> drivers
                       # -> figure -> A/B design -> A/A -> A/A x 1,000 -> SIMULATED power (~3 min)
./run.sh --redownload  # same, but deletes data/raw/ and downloads again
```

`run.sh` rebuilds `olist.duckdb` from scratch and rewrites `results/`; a failed assert stops it.
SQL files are executed by [`scripts/run_sql.py`](scripts/run_sql.py), a thin runner with no
analysis logic. The order matters: later SQL files and the simulation scripts reuse views and
macros created by earlier files. The simulations use fixed salts and a fixed seed, so every output,
figures included, is identical on every run.

## 11. Repository layout

```
run.sh                              one-command pipeline
requirements.txt
scripts/download_data.sh            Kaggle download into data/raw/ (git-ignored)
scripts/load_data.py                CSV -> DuckDB with explicit types
scripts/run_sql.py                  executes @setup / @query / @assert blocks, writes results/
scripts/plot_repeat_by_experience.py  figure from a named query in 02b
scripts/ab_stats.py                 shared A/B statistics (hash assignment, z-test, SRM)
scripts/aa_simulation.py            A/A over 1,000 salts on real data
scripts/power_simulation.py         SIMULATED power analysis (injected effect)
docs/ab_test_plan.md                pre-registered experiment plan (commit 9a16e6f)
sql/00_data_quality.sql             data-quality checks
sql/01_funnel.sql                   post-purchase funnel + review outcomes
sql/02_cohorts.sql                  cohorts, retention, retention matrix
sql/02b_repeat_drivers.sql          repeat-purchase drivers + order value / freight baseline
sql/03a_design_inputs.sql           A/B design inputs: baseline, counterfactual, sample size
sql/03_ab_test.sql                  A/B analysis pipeline (run here as an A/A test)
results/                            auto-generated outputs of every SQL file, figures/
data/dictionary.md                  tables, keys, relationships, derived views
notebooks/                          (later phases)
dashboard.md                        placeholder (Phase 4)
```

## 12. Roadmap

- ~~Phase 1 -- data quality and post-purchase funnel~~ (done)
- ~~Phase 2 -- cohorts, retention and repeat-purchase drivers~~ (done)
- ~~Phase 3 -- A/B test: pre-registered delivery-promise buffer design, A/A validation,
  SIMULATED power analysis~~ (done)
- **Phase 4 -- Dashboard:** funnel, cohort and experiment metrics, linked from [`dashboard.md`](dashboard.md).
