# sql-ab-case -- post-purchase funnel analytics on the Olist marketplace

A product-analytics case study in SQL (DuckDB) on ~100k real e-commerce orders.
**Phase 1 of 4:** data loading, data-quality audit and a post-purchase order funnel.

> Every number in this README is produced by a versioned SQL file and saved verbatim in
> [`results/`](results/). Each number links to the query (`file -> @query name`) that produced it.

## 1. Business question

**After a customer places an order, where does the marketplace lose it -- and which customer
states and product categories lose disproportionately more?**

Every order that is placed but not delivered is lost revenue, a refund, a support ticket and
a customer less likely to come back. Knowing *which step* fails (payment, seller hand-off,
last-mile delivery) and *where* (region, category) tells you which team owns the fix:
payments, seller operations or logistics.

## 2. Dataset

[Brazilian E-Commerce Public Dataset by Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce)
(Kaggle `olistbr/brazilian-ecommerce`, CC BY-NC-SA 4.0): 99,441 orders placed on the Olist
marketplace between 2016-09-04 and 2018-10-17, with items, payments, reviews, customers,
sellers and products in 9 relational tables.
Full schema, keys and relationships: [`data/dictionary.md`](data/dictionary.md).

## 3. Limitations (read first)

1. **No visit, session or cart data.** The dataset starts at a *placed order*, so this is a
   **post-purchase (fulfilment) funnel**, not an acquisition funnel. It cannot answer
   "what share of visitors buy" -- only "what share of placed orders are approved, shipped,
   delivered and reviewed".
2. **The review stage is not strictly sequential.** 95.89% of *undelivered* orders also have a
   review, and 4,769 reviews were answered before the delivery timestamp
   (`sql/00_data_quality.sql -> reviews_for_undelivered_orders, out_of_order_timestamps`).
   The survey is evidently not triggered by delivery, so "review received" measures survey
   response, not post-delivery engagement. Review coverage is ~99% in every month; whether
   that reflects how the public extract was sampled cannot be verified from the data.
3. **"Shipped but not delivered" cannot be split into lost parcels vs. missing delivery
   records.** Those orders keep status `shipped` with no delivery date.
4. **Segment comparisons are a screening, not formal tests.** Flags use 95% Wilson intervals
   with no multiple-comparison correction (27 states, 10 categories).

## 4. Metric definitions

Unit of analysis: **one order** (`orders.order_id`). All counts are distinct orders.

| Stage | Definition (exact column) |
|---|---|
| 1. Order placed | `orders.order_purchase_timestamp IS NOT NULL` (all orders) |
| 2. Payment approved | `orders.order_approved_at IS NOT NULL` |
| 3. Shipped | `orders.order_delivered_carrier_date IS NOT NULL` (handed to the carrier) |
| 4. Delivered | `orders.order_delivered_customer_date IS NOT NULL` |
| 5. Review received | >= 1 row in `order_reviews` with `review_answer_timestamp IS NOT NULL` |

| Metric | Definition |
|---|---|
| Reached stage *k* (strict) | Order has the events of stages 1..*k*. Guarantees a monotone funnel. |
| Step conversion | orders at stage *k* / orders at stage *k-1* |
| Cumulative conversion | orders at stage *k* / orders placed |
| Delivered rate 95% CI | Wilson score interval of placed -> delivered |
| Loss index (state) | state's share of orders lost at a step / state's share of orders placed (>1 = loses more than its weight) |

Rules that prevent double counting (details in the header of [`sql/01_funnel.sql`](sql/01_funnel.sql)):

- **Several reviews per order** (547 orders): stage 5 is a per-order boolean (`EXISTS`), so the order counts once.
- **Several items / categories per order** (0.80% of orders with items span 2-3 categories): each order gets **one
  primary category** = the category with the highest summed item price in the order (tie: category of the
  lowest `order_item_id`). Category counts add up to the total.
- **Orders with no items** (739 in the window) -> bucket `(no items)`; products with NULL category -> `(uncategorized)`.
  Both are excluded from the top-10 ranking, and categories are compared against orders *with items*
  (otherwise the 739 never-shipped `(no items)` orders would make every category look above average).
- **Out-of-order timestamps are kept** (flagged in `00_data_quality.sql`): a mis-recorded time is evidence the event
  happened. The funnel checks presence, not ordering.

**Analysis window: purchases from 2017-01-01 to 2018-08-31** (20 complete, consecutive months).
2018-09 and 2018-10 (20 orders, 0% delivered: the extract stops mid-flow) and 2016 (329 orders, ramp-up,
no orders at all in 2016-11) are excluded. The effect on the overall rates is small (cumulative delivered
97.00% with every order vs 97.07% in the window), but the edge months would distort any monthly view
(`sql/01_funnel.sql -> window_sensitivity, monthly_funnel_edges`; `sql/00_data_quality.sql -> monthly_coverage, months_without_orders`).
2018-08 is kept: its delivered share (97.53%) is within the range of 2018-01..2018-07 (97.12%-98.85%).

## 5. Results

### 5.1 Overall funnel (99,092 orders)

Source: [`sql/01_funnel.sql`](sql/01_funnel.sql) -> `funnel_total`, `lost_orders_by_status`
(output: [`results/01_funnel.md`](results/01_funnel.md)).

| Stage | Orders | Step conversion | Cumulative | Orders lost at step |
|---|---:|---:|---:|---:|
| Order placed | 99,092 | -- | 100.00% | -- |
| Payment approved | 98,957 | 99.86% | 99.86% | 135 |
| Shipped | 97,362 | 98.39% | 98.25% | 1,595 |
| Delivered | 96,189 | 98.80% | 97.07% | 1,173 |
| Review received | 95,546 | 99.33% | 96.42% | 643 |

- **The biggest leak is the seller hand-off (approved -> shipped): 1,595 orders.** Of those, 602 are
  `unavailable`, 394 `canceled`, 299 `processing` and 296 `invoiced` (`lost_orders_by_status`).
- **Last mile (shipped -> delivered) loses 1,173 orders; 1,097 of them are still `shipped`** with no delivery
  date. This is not right-censoring: the not-delivered share is 0.87%-1.65% in every purchase quarter,
  including 2017 (`stuck_in_transit_by_purchase_quarter`).
- Payment approval is not a meaningful bottleneck: 135 orders, 116 of them `canceled`.

### 5.2 By customer state

Source: `sql/01_funnel.sql` -> `funnel_by_state` (all 27 states with CIs), `loss_concentration_by_state`.

| State | Orders | Approved -> shipped | Shipped -> delivered | Cum. delivered [95% CI] | vs. total | Loss index (not delivered) |
|---|---:|---:|---:|---|---|---:|
| SP | 41,621 | 98.08% | 99.11% | 97.05% [96.88, 97.21] | not distinguishable | 0.73 |
| RJ | 12,792 | 98.69% | 97.59% | 96.22% [95.87, 96.53] | **below** | **2.01** |
| MG | 11,591 | 98.39% | 99.33% | 97.64% [97.34, 97.90] | above | 0.55 |
| RS | 5,441 | 98.71% | 99.33% | 97.87% [97.45, 98.22] | above | 0.56 |
| PR | 5,025 | 98.33% | 99.37% | 97.57% [97.11, 97.96] | above | 0.52 |
| BA | 3,376 | 98.52% | 97.86% | 96.36% [95.67, 96.94] | **below** | **1.78** |
| PE | 1,645 | 98.66% | 97.78% | 96.47% [95.47, 97.26] | not distinguishable | 1.85 |
| CE | 1,328 | 98.87% | 97.10% | 95.78% [94.56, 96.74] | **below** | **2.42** |

(The loss index is shown for states with >= 1,000 orders; all 27 states are in `results/01_funnel.md`.)

- **Rio de Janeiro is the largest problem in absolute terms:** 12.91% of orders but 25.92% of all
  shipped-but-not-delivered losses (304 orders, index 2.01). Its approval and hand-off steps are at or above
  the national level; the gap is entirely in the last mile (97.59% vs 99.11% in SP).
- **The same last-mile pattern repeats in the Northeast:** BA, CE and MA are significantly below the total
  (MA: 95.83% [94.14, 97.05]), with loss indices of 1.78 (BA), 2.42 (CE) and 1.85 (PE). The South/Southeast
  states MG, RS and PR are significantly above, with indices of 0.52-0.56.
- RR has the lowest delivered rate (90.91%) but only 44 orders (CI 78.84%-96.41%): too small to act on.

### 5.3 By product category (top 10 by orders)

Source: `sql/01_funnel.sql` -> `funnel_by_top10_category`, `funnel_benchmarks`, `category_bucket_coverage`.
The top 10 categories hold 62.55% of the window's orders. Benchmark = orders with at least one item
(98,353 orders, cumulative delivered 97.80%).

| # | Category | Orders | Approved -> shipped | Shipped -> delivered | Cum. delivered [95% CI] | vs. benchmark |
|---|---|---:|---:|---:|---|---|
| 1 | bed_bath_table | 9,329 | 99.61% | 98.84% | 98.45% [98.17, 98.68] | **above** |
| 2 | health_beauty | 8,758 | 99.22% | 98.71% | 97.94% [97.63, 98.22] | not distinguishable |
| 3 | sports_leisure | 7,663 | 98.85% | 98.67% | 97.51% [97.13, 97.83] | not distinguishable |
| 4 | computers_accessories | 6,653 | 98.98% | 98.71% | 97.70% [97.31, 98.03] | not distinguishable |
| 5 | furniture_decor | 6,283 | 99.04% | 98.71% | 97.72% [97.33, 98.06] | not distinguishable |
| 6 | housewares | 5,812 | 98.95% | 98.61% | 97.57% [97.15, 97.94] | not distinguishable |
| 7 | watches_gifts | 5,601 | 99.05% | 98.61% | 97.68% [97.25, 98.04] | not distinguishable |
| 8 | telephony | 4,169 | 98.94% | 98.57% | 97.51% [96.99, 97.94] | not distinguishable |
| 9 | auto | 3,867 | 98.97% | 98.82% | 97.80% [97.29, 98.22] | not distinguishable |
| 10 | toys | 3,847 | 98.70% | 99.21% | 97.92% [97.42, 98.33] | not distinguishable |

- **Category explains far less than geography.** The top-10 delivered rates span under 1 pp
  (97.51%-98.45%); only bed_bath_table is distinguishable from the benchmark, and its edge comes from the
  seller hand-off (99.61% vs 99.01% for all orders with items).
- **The largest single failure mode is invisible at category level:** the 602 `unavailable` orders have no
  rows in `order_items`, so they cannot be attributed to any product or category. Explaining stock-outs
  needs seller-side data.

## 6. Data quality

All checks: [`sql/00_data_quality.sql`](sql/00_data_quality.sql) -> [`results/00_data_quality.md`](results/00_data_quality.md).
Primary keys and foreign keys are hard asserts (all pass); everything else is reported, not fixed.

| Finding | Size | Treatment |
|---|---|---|
| Last months truncated (2018-09: 16 orders, 2018-10: 4) | 20 orders | Excluded via analysis window |
| 2016 sparse, 2016-11 has no orders | 329 orders | Excluded via analysis window |
| Carrier date before approval date | 1,359 orders (median gap 17 h) | Kept; ordering not enforced |
| Carrier date before purchase | 166 orders | Kept; flagged |
| Delivered before carrier / before approval | 23 / 61 orders | Kept; flagged |
| Review answered before delivery | 4,769 orders | Kept; documented as a limitation |
| `delivered` status with no delivery date / without approval | 8 / 14 orders | Strict rule stops them at the first missing event |
| Orders with > 1 review (scores disagree in 202) | 547 orders | Counted once (EXISTS) |
| `review_id` shared by several orders | 789 review ids | No impact: the funnel counts orders |
| Orders without items | 775 orders | `(no items)` bucket |
| Products without category / untranslated categories | 610 products / 2 categories | `(uncategorized)` / Portuguese name kept |
| `payment_type = 'not_defined'`, zero-value payments | 3 / 9 rows | Not used in Phase 1 |

## 7. How to reproduce

Requires Python 3.10+ and a bash shell (Git Bash on Windows). No Kaggle credentials were needed with
Kaggle CLI 2.2.5; if your CLI asks for them, run `kaggle auth login`.

```bash
pip install -r requirements.txt
./run.sh               # download (if needed) -> load -> data-quality checks -> funnel
./run.sh --redownload  # same, but deletes data/raw/ and downloads again
```

`run.sh` rebuilds `olist.duckdb` from scratch and rewrites `results/*.md`; a run that fails a
primary-/foreign-key assert exits with an error. The SQL files are executed by
[`scripts/run_sql.py`](scripts/run_sql.py), a thin runner with no analysis logic (it only needs the
`duckdb` pip package, not the DuckDB CLI). The database and raw CSVs are git-ignored.

## 8. Repository layout

```
run.sh                    one-command pipeline
requirements.txt
scripts/download_data.sh  Kaggle download into data/raw/ (git-ignored)
scripts/load_data.py      CSV -> DuckDB with explicit types
scripts/run_sql.py        executes @setup / @query / @assert blocks, writes results/
sql/00_data_quality.sql   data-quality checks
sql/01_funnel.sql         post-purchase funnel
results/                  auto-generated outputs of every SQL file
data/dictionary.md        tables, keys, relationships
notebooks/                (Phase 2+)
dashboard.md              placeholder (Phase 4)
```

## 9. Roadmap

- **Phase 2 -- Cohorts:** retention and repeat purchase by first-purchase month, using
  `customer_unique_id` (not `customer_id`, which is one per order).
- **Phase 3 -- A/B test:** design and analysis of an experiment in SQL (hypothesis, primary metric,
  power/sample size, randomization checks, result and decision).
- **Phase 4 -- Dashboard:** the funnel, cohort and experiment metrics in a dashboard linked from
  [`dashboard.md`](dashboard.md).
