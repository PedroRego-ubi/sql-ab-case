# Dashboard -- Olist delivery, reviews and repeat purchase

Orders purchased 2017-01 .. 2018-08. Every number links to the file in `results/` that
produced it, and every chart is drawn by [`scripts/plot_dashboard.py`](scripts/plot_dashboard.py)
from named queries. Rebuild everything with `./run.sh`.

## Key numbers

| | Number | Source |
|---|---:|---|
| Orders delivered on time (% of orders placed) | **90.48%** | [`01_funnel.md -> funnel_total`](results/01_funnel.md#funnel_total) |
| Average review score: on time vs 1-3 days late | **4.29 vs 3.29** | [`01_funnel.md -> review_by_days_late`](results/01_funnel.md#review_by_days_late) |
| Customers who bought only once (up to the 2018-08-22 cutoff) | **97.84%** | [`02_cohorts.md -> purchase_days_per_customer`](results/02_cohorts.md#purchase_days_per_customer) |
| Repeat purchase within 90 days | **1.31%** | [`02_cohorts.md -> retention_summary`](results/02_cohorts.md#retention_summary) |
| A/B test size: delivered reviewed orders per group (B = 7 days) | **7,448** | [`03a_design_inputs.md -> sample_size_by_buffer`](results/03a_design_inputs.md#sample_size_by_buffer) |

## Bad reviews rise with every day of delay

![Share of 1-2 star reviews by delivery delay](results/figures/dashboard_bad_reviews_by_delay.png)

From 8 days late, the review is as bad as for an order that never arrived. Source:
[`01_funnel.md -> review_by_days_late`](results/01_funnel.md#review_by_days_late).

## Lateness concentrates in RJ and the Northeast

![On-time delivery by customer state](results/figures/dashboard_on_time_by_state.png)

RJ and 8 of the 9 Northeast states are below the total (RN is not distinguishable from it).
Source: [`01_funnel.md -> funnel_by_state`](results/01_funnel.md#funnel_by_state).

## Recommended decision

Do not launch the 7-day promise buffer, and do not run the test as designed until conversion is
instrumented. The analysis pipeline is validated: the A/A false-positive rate is 5.80% over
1,000 re-randomisations ([`03b_aa_simulation.md`](results/03b_aa_simulation.md)), and the
**SIMULATED** power is 80.9% against 80% planned
([`03c_power_simulation.md`](results/03c_power_simulation.md)). The next candidate is a buffer
targeted at RJ and the Northeast, with its own pre-registration.

## Main limitations

1. **Conversion is not measured.** The data starts at a placed order, so the cost of a longer
   promise in lost checkouts is invisible.
2. **No real treatment exists.** A/B results are an A/A on real data plus a **SIMULATED**
   effect. The planned effect is an upper bound, and at half of it power is only 28.17%
   ([`03a_design_inputs.md -> power_if_effect_is_smaller`](results/03a_design_inputs.md#power_if_effect_is_smaller)).
3. **Associations, not causes.** Repeat-purchase drivers and the delay-review link are
   observational. Lateness is also seasonal and regional, which confounds them.

Full methods: [`docs/methods.md`](docs/methods.md). Plan: [`docs/ab_test_plan.md`](docs/ab_test_plan.md).
