# sql-ab-case -- where an e-commerce marketplace loses customers, and how to test a fix

Product-analytics case study in SQL (DuckDB) on ~100k real orders from the Olist marketplace
(Brazil, 2016-2018): post-purchase funnel, customer cohorts, and a pre-registered A/B test.

**Techniques:** SQL CTEs, window functions, censored cohort retention, confidence intervals,
power analysis, sample-ratio-mismatch check, A/A testing, Monte Carlo simulation,
pre-registration, reproducible pipeline.

## TL;DR

1. **Late delivery is the biggest leak in the funnel.** Only **90.48%** of orders arrive on time,
   and the 6,531 late orders outnumber all other losses combined. Being just 1-3 days late already
   costs about one review star: **4.29 -> 3.29**.
   ([`funnel_total`](results/01_funnel.md#funnel_total), [`review_by_days_late`](results/01_funnel.md#review_by_days_late))
2. **Customers almost never come back.** **97.84%** of customers bought only once up to the
   data cutoff, and only **1.31%** buy again within 90 days. This suggests an acquisition
   business, not a loyalty one.
   ([`purchase_days_per_customer`](results/02_cohorts.md#purchase_days_per_customer), [`retention_summary`](results/02_cohorts.md#retention_summary))
3. **A uniform 7-day buffer on the promised date would add 7 days to every promise (+29% on
   the median) to fix a tail of late orders concentrated in RJ and the Northeast -- and the
   median promise is already 2.4x the median delivery. Recommendation: do not launch; test a
   targeted buffer instead.**
   ([`promise_cost_by_buffer`](results/03a_design_inputs.md#promise_cost_by_buffer), [`promised_lead_time`](results/03a_design_inputs.md#promised_lead_time), [`funnel_by_state`](results/01_funnel.md#funnel_by_state))
   The pipeline is validated: the A/A test has **5.80%** false positives over 1,000
   re-randomisations, and the **SIMULATED** power is 80.9% against 80% planned.
   ([`03b_aa_simulation`](results/03b_aa_simulation.md), [`03c_power_simulation`](results/03c_power_simulation.md))

![Share of 1-2 star reviews by delivery delay](results/figures/dashboard_bad_reviews_by_delay.png)

**One-page dashboard:** [`dashboard.md`](dashboard.md). **Every method, table and caveat:**
[`docs/methods.md`](docs/methods.md).

> Rules this repository follows: every number is produced by versioned SQL or Python and saved
> in [`results/`](results/); every metric has a written definition; the experiment plan was
> committed before any analysis code; simulated effects are always labelled **SIMULATED**.

## The question

After a customer places an order, where does the marketplace lose them? Do they come back? And
if we change something to fix the biggest loss, how would we know whether it worked?

Every late or undelivered order is a refund, a support ticket and a customer less likely to
return. Knowing *which step* fails and *where* tells you which team owns the fix (payments,
seller operations, logistics).

## Dataset and licence

- [Brazilian E-Commerce Public Dataset by Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce)
  (Kaggle `olistbr/brazilian-ecommerce`), by **Olist**, licensed
  [**CC BY-NC-SA 4.0**](https://creativecommons.org/licenses/by-nc-sa/4.0/). It contains
  99,441 orders from 2016-09-04 to 2018-10-17 in 9 relational tables (orders, items,
  payments, reviews, customers, sellers and products). Schema and keys are in
  [`data/dictionary.md`](data/dictionary.md).
- **The data is not in this repository.** `run.sh` downloads it into `data/raw/`, which is
  git-ignored.
- The aggregated outputs in [`results/`](results/) are derived from the dataset, so they are
  shared under the same CC BY-NC-SA 4.0 licence (attribution, non-commercial, share-alike).
- The **code** is under the [MIT licence](LICENSE).

## How to reproduce

Requires Python 3.10+ (tested on 3.12) and a bash shell (Git Bash on Windows). No Kaggle
credentials were needed with the pinned Kaggle CLI. If yours asks for them, run
`kaggle auth login`.

```bash
git clone https://github.com/PedroRego-ubi/sql-ab-case.git
cd sql-ab-case
python -m venv .venv
source .venv/bin/activate          # Git Bash on Windows: source .venv/Scripts/activate
pip install -r requirements.txt
./run.sh                           # ~2 min, download included; ./run.sh --redownload to fetch again
```

`run.sh` downloads the data, rebuilds `olist.duckdb` from scratch, runs every SQL file and
script in order (12 steps), and rewrites `results/`. A failed assert stops it. The simulations
use fixed salts and a fixed seed, so every output, figures included, is byte-identical on every
run.

## Phase 1 -- Post-purchase funnel

Orders go through five strict stages: placed -> payment approved -> shipped -> delivered ->
delivered on time (compared by date).

- 90.48% of orders reach "delivered on time". The largest loss is lateness: **6,531** orders.
  The seller hand-off loses 1,595 and the last mile 1,173.
- Geography matters far more than category. Rio de Janeiro has 84.53% on time against 92.69% in
  São Paulo. RJ and 8 of the 9 Northeast states are below the total.
- Reviews are an *outcome* of delivery, not a funnel stage. The share of 1-2 star reviews goes
  from 9.25% for on-time orders to 32.14% at 1-3 days late, and 79.24% at 8+ days late.

SQL: [`sql/00_data_quality.sql`](sql/00_data_quality.sql),
[`sql/01_funnel.sql`](sql/01_funnel.sql). Outputs:
[`results/00_data_quality.md`](results/00_data_quality.md),
[`results/01_funnel.md`](results/01_funnel.md). Details: [methods section 3](docs/methods.md#3-results----funnel).

## Phase 2 -- Cohorts and repeat purchase

A customer is identified by `customer_unique_id`. A purchase is a valid order, and several
orders on the same day count as one purchase. Retention is censored at the 2018-08-22 data
cutoff.

- 90-day repeat rate: **1.31%** (992 of 75,711 customers). It is flat across cohorts.
- A late first delivery is associated with a lower repeat rate (1.02% against 1.33% on time),
  but only at borderline significance. This is a correlation, not a cause.
- Freight share shows no association with repeat purchase, so there is no evidence to
  prioritise a free-shipping test.

![90-day repeat rate by delivery outcome of the first order](results/figures/repeat90_by_delivery_outcome.png)

SQL: [`sql/02_cohorts.sql`](sql/02_cohorts.sql),
[`sql/02b_repeat_drivers.sql`](sql/02b_repeat_drivers.sql). Outputs:
[`results/02_cohorts.md`](results/02_cohorts.md),
[`results/02b_repeat_drivers.md`](results/02b_repeat_drivers.md). Details:
[methods sections 4-5](docs/methods.md#4-cohorts--repeat-purchase).

## Phase 3 -- A/B test: delivery-promise buffer

The intervention shows treatment customers a promised date of `estimated date + B days`, with
logistics unchanged. The hypothesis is that fewer orders would miss the promise, so there would
be fewer 1-2 star reviews. The data is historical and **no customer ever saw a different
promise**, so this phase delivers three things: a design, a validated pipeline and a
simulation. It does not measure a real effect.

- **Pre-registered plan:** [`docs/ab_test_plan.md`](docs/ab_test_plan.md), committed on its own in
  [`9a16e6f`](https://github.com/PedroRego-ubi/sql-ab-case/commit/9a16e6f1962eb114af512b40ffc7b3fb9f784621)
  before any analysis code.
  - B = 7 days. Primary metric: share of 1-2 reviews, baseline 12.80%.
  - MDE 1.51 pp, alpha 0.05, power 80%.
  - **7,448 orders per group**; 10 weeks of enrolment plus 5 weeks of follow-up.
- **A/A test on real data:** no sample-ratio mismatch (p = 0.82); primary difference
  +0.27 pp, p = 0.22. Over 1,000 re-randomisations the false-positive rate is 5.80%
  (95% CI 4.51%-7.42%) and the p-values are uniform.
- **SIMULATED power analysis** (effect injected into real data):
  - Power is 80.9% against 80% planned. Bias is within Monte Carlo noise, and 95% CI coverage
    is 95.5%.
  - At half the effect, power is 26.7% against 28.17% planned.

![On-time delivery by customer state](results/figures/dashboard_on_time_by_state.png)

Where a targeted buffer would apply: RJ and 8 of the 9 Northeast states are below the total.
The A/A p-value histogram is in [methods section 6.3](docs/methods.md#63-aa-at-scale-1000-re-randomisations-real-data-no-treatment).

SQL and scripts: [`sql/03a_design_inputs.sql`](sql/03a_design_inputs.sql),
[`sql/03_ab_test.sql`](sql/03_ab_test.sql), [`scripts/aa_simulation.py`](scripts/aa_simulation.py),
[`scripts/power_simulation.py`](scripts/power_simulation.py). Outputs:
[`results/03a_design_inputs.md`](results/03a_design_inputs.md),
[`results/03_ab_test.md`](results/03_ab_test.md),
[`results/03b_aa_simulation.md`](results/03b_aa_simulation.md),
[`results/03c_power_simulation.md`](results/03c_power_simulation.md). Details:
[methods section 6](docs/methods.md#6-ab-test-delivery-promise-buffer-phase-3).

## Limitations & next steps

- **Conversion is not measured, and this is the main limitation.** The dataset starts at a
  placed order: there are no visits, sessions or carts. A longer promise can lose checkouts,
  and nothing here can see that. A live test would need conversion (checkout completion per
  exposed visitor) as a guardrail with veto power.
- **B = 7 was chosen because the test is feasible with it, not because it is the best for the
  business.** It is the smallest buffer whose test fits in 12 weeks of enrolment. Smaller
  buffers would need a year or more. It lengthens the median promise from 24 to 31 days (+29%,
  [`promise_cost_by_buffer`](results/03a_design_inputs.md#promise_cost_by_buffer)).
- **The promise is not short, but the tail of delays is long.** The median promise (24 days) is
  already **2.4x** the median delivery time (10 days)
  ([`promised_lead_time`](results/03a_design_inputs.md#promised_lead_time)). A uniform buffer
  pays a cost on every order to fix a tail of late ones, concentrated in a few regions.
- **Next experiment (described, not run): a buffer targeted at RJ + Northeast.** Lateness
  concentrates there: RJ 84.53% on time, and AL 75.67%.
  - Treat only customers whose delivery address is in RJ or a Northeast state. Randomise by
    `customer_unique_id` inside that population.
  - Keep the same primary metric. Recompute the baseline, effect, sample size and duration for
    that population.
  - Add conversion as a guardrail, and write a **new pre-registration** before any data is
    looked at.
- Other caveats are in [methods section 1](docs/methods.md#1-limitations-read-first).
  - The drivers of repeat purchase are correlations.
  - Order capture is incomplete after 2018-08-22.
  - Segment comparisons are screenings without multiple-comparison correction.
  - The primary A/B metric only exists for delivered, reviewed orders.

## Repository layout

```
README.md                  this page            dashboard.md         one-page dashboard
docs/methods.md            all definitions, tables and caveats
docs/ab_test_plan.md       pre-registered experiment plan (commit 9a16e6f)
data/dictionary.md         tables, keys, relationships, derived views
run.sh                     one-command pipeline (12 steps)
sql/00_data_quality.sql    data-quality checks and asserts
sql/01_funnel.sql          post-purchase funnel, reviews by delivery outcome
sql/02_cohorts.sql         cohorts, retention, retention matrix
sql/02b_repeat_drivers.sql repeat-purchase drivers, order value / freight baseline
sql/03a_design_inputs.sql  A/B design inputs: baseline, counterfactual, sample size
sql/03_ab_test.sql         A/B analysis pipeline (run here as an A/A test)
scripts/                   download, load, SQL runner, A/A and SIMULATED power, figures
results/                   auto-generated output of every SQL file and script, figures/
```

## Licence

Code: [MIT](LICENSE). Data: Olist, CC BY-NC-SA 4.0. The data is not redistributed here, and
derived outputs in `results/` are under the same terms.
