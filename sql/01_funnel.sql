-- =============================================================================
-- 01_funnel.sql -- post-purchase order funnel (total, by customer state, by
--                  top-10 product category) and review score by delivery outcome
-- =============================================================================
-- Run with:  python scripts/run_sql.py sql/01_funnel.sql
-- Output:    results/01_funnel.md
--
-- UNIT OF ANALYSIS
--   One row = one order (orders.order_id). Every count below is
--   COUNT(DISTINCT order_id); no join is allowed to multiply orders.
--
-- STAGES (exact column that defines each one)
--   1. order_placed      orders.order_purchase_timestamp IS NOT NULL (true for all orders)
--   2. payment_approved  orders.order_approved_at IS NOT NULL
--   3. shipped           orders.order_delivered_carrier_date IS NOT NULL
--                        (order handed to the logistics carrier)
--   4. delivered         orders.order_delivered_customer_date IS NOT NULL
--   5. delivered_on_time order_delivered_customer_date::DATE
--                            <= order_estimated_delivery_date::DATE
--                        Compared at DAY grain: the estimate is a date (its time is
--                        always 00:00:00), so a timestamp comparison would mark an
--                        order delivered at 14:00 on the promised day as late.
--
-- WHY REVIEWS ARE NOT A STAGE (changed in Phase 2)
--   Phase 1 used "review received" as stage 5, but 95.89% of undelivered orders also
--   have a review and 4,769 reviews were answered before delivery
--   (00_data_quality.sql `reviews_for_undelivered_orders`,
--   `out_of_order_timestamps`): the survey is not sequential to delivery. Reviews
--   are now an OUTCOME metric, reported by delivery outcome (RESULT 6).
--
-- STRICT FUNNEL RULE
--   An order "reaches" stage k only if it has the events of stages 1..k.
--   This keeps the funnel monotone. Data-quality checks (00_data_quality.sql,
--   query `funnel_skips`) show the cost of this rule: 14 orders have a carrier or
--   delivery date without an approval date and 1 order has a delivery date without
--   a carrier date. Those orders stop at their first missing event. The total
--   funnel also reports the non-strict share of orders that have each event, so
--   the effect of the rule is visible.
--   Event ORDER is not enforced (timestamps out of order are flagged in
--   00_data_quality.sql but kept): an out-of-order timestamp is evidence that the
--   event happened with a mis-recorded time, not that it did not happen.
--
-- DELIVERY OUTCOME (used for review metrics and in 02b_repeat_drivers.sql)
--   'not_delivered'  order_delivered_customer_date IS NULL
--   'on_time'        delivered date <= estimated date (day grain, as stage 5)
--   'late'           delivered date >  estimated date
--   days_late = delivered date - estimated date, in days (>= 1 for late orders).
--   The outcome uses the raw delivery date (not the strict flags), so the 15
--   orders with a delivery date but a missing earlier event are still classified
--   by when they were delivered.
--
-- MULTIPLE REVIEWS PER ORDER
--   547 orders have 2-3 review rows (scores disagree in 202). The order-level
--   score is the score of the LATEST answered review (max review_answer_timestamp,
--   ties broken by the larger review_id): the customer's most recent opinion.
--   Orders count once in every review metric.
--
-- MULTIPLE CATEGORIES PER ORDER
--   0.8% of orders with items contain products from 2-3 categories. Each order is
--   assigned ONE primary category: the category with the highest summed item
--   price in that order; ties are broken by the category of the lowest
--   order_item_id. Category counts therefore add up to the total, and no order is
--   counted twice. Category names are translated to English with
--   category_translation; two categories without a translation keep their
--   Portuguese name. Products with a NULL category -> '(uncategorized)'.
--   Orders with no rows in order_items (775 orders, mostly 'unavailable' or
--   'canceled') -> '(no items)'.
--
-- ANALYSIS WINDOW
--   Purchases from 2017-01-01 (inclusive) to 2018-09-01 (exclusive): 20 complete,
--   consecutive months. Excluded (see query `window_sensitivity` and
--   00_data_quality.sql `monthly_coverage`):
--     * 2018-09 and 2018-10: 20 orders in total, 0% delivered -- the extract stops
--       mid-flow (last approval 2018-09-03, last review creation 2018-08-31).
--     * 2016-09 .. 2016-12: 329 orders, a ramp-up period with no orders at all in
--       2016-11 and a much lower delivery rate (83% in 2016-10).
--   2018-08 is KEPT, with a caveat corrected in Phase 2: its purchase VOLUME is
--   incomplete after 2018-08-22 (daily orders fall below 60% of the trailing
--   28-day mean and never recover; 00_data_quality.sql `daily_volume_tail`).
--   The orders that are present convert like the rest of 2018 (delivered share
--   97.53% vs 97.12%-98.85% in 2018-01..07, `monthly_coverage`), so the funnel
--   RATES are not distorted; monthly VOLUMES for 2018-08 must not be compared.
--
-- METRICS
--   n_<stage>               orders that reached the stage (strict rule)
--   step_conversion         n_stage / n_previous_stage
--   cumulative_conversion   n_stage / n_order_placed
--   delivered_ci95_low/high 95% Wilson score interval of placed -> delivered
--   on_time_ci95_low/high   95% Wilson score interval of placed -> delivered on time
--   avg_score               mean order-level review score (1-5) among orders with a
--                           review; 95% CI = mean +/- 1.96 * sd / sqrt(n)
--   share_score_1_2         share of reviewed orders whose score is 1 or 2
--                           (Wilson 95% CI)
--   cum_*_vs_*              'below'/'above' when the segment's 95% CI excludes the
--                           benchmark rate (states: all orders in window;
--                           categories: orders with at least one item). This is a
--                           screening flag, not a formal test, and it is NOT
--                           corrected for multiple comparisons (27 states,
--                           10 categories) -- small segments need caution.
-- =============================================================================


-- -----------------------------------------------------------------------------
-- Helpers
-- -----------------------------------------------------------------------------

-- 95% Wilson score interval for a proportion x/n (z = 1.96).
-- @setup: macro_wilson_low
CREATE OR REPLACE MACRO wilson_low(x, n) AS (
    (x / n + 1.96 ^ 2 / (2 * n)
     - 1.96 * SQRT((x / n) * (1 - x / n) / n + 1.96 ^ 2 / (4 * n ^ 2)))
    / (1 + 1.96 ^ 2 / n)
);

-- @setup: macro_wilson_high
CREATE OR REPLACE MACRO wilson_high(x, n) AS (
    (x / n + 1.96 ^ 2 / (2 * n)
     + 1.96 * SQRT((x / n) * (1 - x / n) / n + 1.96 ^ 2 / (4 * n ^ 2)))
    / (1 + 1.96 ^ 2 / n)
);


-- -----------------------------------------------------------------------------
-- funnel_orders: one row per order (ALL orders; in_window flags the analysis set)
-- -----------------------------------------------------------------------------

-- @setup: view_funnel_orders
CREATE OR REPLACE VIEW funnel_orders AS
WITH params AS (
    SELECT TIMESTAMP '2017-01-01' AS window_start,
           TIMESTAMP '2018-09-01' AS window_end
),
-- Order-level review: the latest answered review of each order (outcome metric).
latest_review AS (
    SELECT order_id, review_score
    FROM order_reviews
    WHERE review_answer_timestamp IS NOT NULL
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY order_id
        ORDER BY review_answer_timestamp DESC, review_id DESC
    ) = 1
),
-- Revenue per (order, category); the category key keeps NULLs distinguishable.
order_category_revenue AS (
    SELECT
        i.order_id,
        COALESCE(t.product_category_name_english,
                 p.product_category_name,
                 '(uncategorized)')          AS category,
        SUM(i.price)                         AS category_revenue,
        MIN(i.order_item_id)                 AS first_item_id
    FROM order_items i
    JOIN products p USING (product_id)
    LEFT JOIN category_translation t USING (product_category_name)
    GROUP BY 1, 2
),
-- Primary category: highest revenue, tie -> category of the earliest item.
primary_category AS (
    SELECT order_id, category
    FROM order_category_revenue
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY order_id
        ORDER BY category_revenue DESC, first_item_id ASC
    ) = 1
)
SELECT
    o.order_id,
    o.order_status,
    o.order_purchase_timestamp,
    DATE_TRUNC('month', o.order_purchase_timestamp)::DATE           AS purchase_month,
    c.customer_state,
    COALESCE(pc.category, '(no items)')                              AS category,
    o.order_purchase_timestamp >= params.window_start
        AND o.order_purchase_timestamp < params.window_end           AS in_window,
    -- raw events (non-strict)
    o.order_approved_at IS NOT NULL                                  AS has_approved,
    o.order_delivered_carrier_date IS NOT NULL                       AS has_shipped,
    o.order_delivered_customer_date IS NOT NULL                      AS has_delivered,
    has_delivered
        AND o.order_delivered_customer_date::DATE
            <= o.order_estimated_delivery_date::DATE                 AS has_on_time,
    -- delivery outcome (raw delivery date, day grain)
    CASE
        WHEN NOT has_delivered THEN 'not_delivered'
        WHEN has_on_time       THEN 'on_time'
        ELSE 'late'
    END                                                              AS delivery_outcome,
    CASE WHEN has_delivered
         THEN DATE_DIFF('day', o.order_estimated_delivery_date::DATE,
                               o.order_delivered_customer_date::DATE)
    END                                                              AS days_late,
    -- review outcome (latest answered review)
    r.order_id IS NOT NULL                                           AS has_review,
    r.review_score,
    -- strict funnel flags
    TRUE                                                             AS reached_placed,
    has_approved                                                     AS reached_approved,
    has_approved AND has_shipped                                     AS reached_shipped,
    has_approved AND has_shipped AND has_delivered                   AS reached_delivered,
    has_approved AND has_shipped AND has_delivered AND has_on_time   AS reached_on_time
FROM orders o
CROSS JOIN params
JOIN customers c USING (customer_id)          -- 1:1, enforced by the FK/PK asserts
LEFT JOIN primary_category pc USING (order_id) -- at most 1 row per order (QUALIFY)
LEFT JOIN latest_review r USING (order_id)     -- at most 1 row per order (QUALIFY)
;

-- Guard: the view must have exactly one row per order.
-- @assert: funnel_orders_one_row_per_order
WITH counts AS (
    SELECT (SELECT COUNT(*) FROM funnel_orders)                   AS view_rows,
           (SELECT COUNT(DISTINCT order_id) FROM funnel_orders)   AS view_orders,
           (SELECT COUNT(*) FROM orders)                          AS source_orders
)
SELECT * FROM counts
WHERE view_rows <> view_orders OR view_rows <> source_orders;

-- Guard: the strict flags must be monotone (no stage larger than the previous one).
-- @assert: funnel_flags_monotone
SELECT order_id FROM funnel_orders
WHERE (reached_on_time   AND NOT reached_delivered)
   OR (reached_delivered AND NOT reached_shipped)
   OR (reached_shipped   AND NOT reached_approved);


-- -----------------------------------------------------------------------------
-- funnel_segment_summary: counts and conversions per segment, analysis window only
-- -----------------------------------------------------------------------------

-- @setup: view_funnel_segment_summary
CREATE OR REPLACE VIEW funnel_segment_summary AS
WITH in_scope AS (
    SELECT * FROM funnel_orders WHERE in_window
),
segmented AS (
    SELECT 'total' AS segment_type, 'ALL' AS segment, * FROM in_scope
    UNION ALL
    -- benchmark for categories: orders that have at least one item row
    SELECT 'total_with_items', 'ALL_WITH_ITEMS', * FROM in_scope
    WHERE category <> '(no items)'
    UNION ALL
    SELECT 'customer_state', customer_state, * FROM in_scope
    UNION ALL
    SELECT 'category', category, * FROM in_scope
),
counts AS (
    SELECT
        segment_type,
        segment,
        COUNT(DISTINCT order_id)                                     AS n_placed,
        COUNT(DISTINCT order_id) FILTER (WHERE reached_approved)     AS n_approved,
        COUNT(DISTINCT order_id) FILTER (WHERE reached_shipped)      AS n_shipped,
        COUNT(DISTINCT order_id) FILTER (WHERE reached_delivered)    AS n_delivered,
        COUNT(DISTINCT order_id) FILTER (WHERE reached_on_time)      AS n_on_time
    FROM segmented
    GROUP BY segment_type, segment
)
SELECT
    segment_type,
    segment,
    n_placed, n_approved, n_shipped, n_delivered, n_on_time,
    -- step-by-step
    n_approved  / n_placed                       AS step_placed_to_approved,
    n_shipped   / NULLIF(n_approved, 0)          AS step_approved_to_shipped,
    n_delivered / NULLIF(n_shipped, 0)           AS step_shipped_to_delivered,
    n_on_time   / NULLIF(n_delivered, 0)         AS step_delivered_to_on_time,
    -- cumulative (from order placed)
    n_shipped   / n_placed                       AS cum_shipped,
    n_delivered / n_placed                       AS cum_delivered,
    n_on_time   / n_placed                       AS cum_on_time,
    wilson_low (n_delivered, n_placed)           AS delivered_ci95_low,
    wilson_high(n_delivered, n_placed)           AS delivered_ci95_high,
    wilson_low (n_on_time, n_placed)             AS on_time_ci95_low,
    wilson_high(n_on_time, n_placed)             AS on_time_ci95_high
FROM counts;


-- -----------------------------------------------------------------------------
-- RESULT 1 -- total funnel, long format
-- -----------------------------------------------------------------------------

-- @query: funnel_total
WITH s AS (
    SELECT * FROM funnel_segment_summary WHERE segment_type = 'total'
),
non_strict AS (
    SELECT
        COUNT(*)                                   AS n_placed,
        COUNT(*) FILTER (WHERE has_approved)       AS n_approved,
        COUNT(*) FILTER (WHERE has_shipped)        AS n_shipped,
        COUNT(*) FILTER (WHERE has_delivered)      AS n_delivered,
        COUNT(*) FILTER (WHERE has_on_time)        AS n_on_time
    FROM funnel_orders
    WHERE in_window
),
long AS (
    SELECT 1 AS stage_number, 'order_placed'     AS stage, s.n_placed    AS n_orders, ns.n_placed    AS n_with_event_non_strict FROM s, non_strict ns
    UNION ALL SELECT 2, 'payment_approved',  s.n_approved,  ns.n_approved  FROM s, non_strict ns
    UNION ALL SELECT 3, 'shipped',           s.n_shipped,   ns.n_shipped   FROM s, non_strict ns
    UNION ALL SELECT 4, 'delivered',         s.n_delivered, ns.n_delivered FROM s, non_strict ns
    UNION ALL SELECT 5, 'delivered_on_time', s.n_on_time,   ns.n_on_time   FROM s, non_strict ns
)
SELECT
    stage_number,
    stage,
    n_orders,
    n_orders / LAG(n_orders) OVER (ORDER BY stage_number)          AS step_conversion,
    n_orders / FIRST_VALUE(n_orders) OVER (ORDER BY stage_number)  AS cumulative_conversion,
    LAG(n_orders) OVER (ORDER BY stage_number) - n_orders          AS orders_lost_at_step,
    n_with_event_non_strict
FROM long
ORDER BY stage_number;


-- -----------------------------------------------------------------------------
-- RESULT 2 -- funnel by customer state (all 27 states), sorted by volume
-- -----------------------------------------------------------------------------

-- @query: funnel_by_state
WITH s AS (
    SELECT * FROM funnel_segment_summary WHERE segment_type = 'customer_state'
),
total AS (
    SELECT cum_delivered AS total_cum_delivered,
           cum_on_time   AS total_cum_on_time
    FROM funnel_segment_summary WHERE segment_type = 'total'
)
SELECT
    segment                                       AS customer_state,
    n_placed,
    ROUND(step_placed_to_approved, 4)             AS step_approved,
    ROUND(step_approved_to_shipped, 4)            AS step_shipped,
    ROUND(step_shipped_to_delivered, 4)           AS step_delivered,
    ROUND(step_delivered_to_on_time, 4)           AS step_on_time,
    ROUND(cum_delivered, 4)                       AS cum_delivered,
    ROUND(delivered_ci95_low, 4)                  AS cum_delivered_ci_low,
    ROUND(delivered_ci95_high, 4)                 AS cum_delivered_ci_high,
    ROUND(cum_on_time, 4)                         AS cum_on_time,
    ROUND(on_time_ci95_low, 4)                    AS cum_on_time_ci_low,
    ROUND(on_time_ci95_high, 4)                   AS cum_on_time_ci_high,
    -- does the 95% CI exclude the overall rate?
    CASE WHEN delivered_ci95_high < total_cum_delivered THEN 'below total'
         WHEN delivered_ci95_low  > total_cum_delivered THEN 'above total'
         ELSE 'not distinguishable' END           AS cum_delivered_vs_total,
    CASE WHEN on_time_ci95_high < total_cum_on_time THEN 'below total'
         WHEN on_time_ci95_low  > total_cum_on_time THEN 'above total'
         ELSE 'not distinguishable' END           AS cum_on_time_vs_total
FROM s CROSS JOIN total
ORDER BY n_placed DESC, customer_state;


-- -----------------------------------------------------------------------------
-- RESULT 3 -- funnel by top-10 product category (by orders placed in window)
-- -----------------------------------------------------------------------------

-- @query: funnel_by_top10_category
WITH s AS (
    SELECT * FROM funnel_segment_summary
    WHERE segment_type = 'category'
      AND segment NOT IN ('(no items)', '(uncategorized)')
),
ranked AS (
    SELECT *, ROW_NUMBER() OVER (ORDER BY n_placed DESC, segment) AS volume_rank
    FROM s
),
-- Benchmark = orders WITH items, not the grand total: the 739 '(no items)' orders
-- (mostly 'unavailable'/'canceled', never shipped) have no category, so including
-- them in the benchmark would make every category look better than average.
benchmark AS (
    SELECT cum_delivered AS total_cum_delivered,
           cum_on_time   AS total_cum_on_time
    FROM funnel_segment_summary WHERE segment_type = 'total_with_items'
)
SELECT
    volume_rank,
    segment                                       AS category,
    n_placed,
    ROUND(step_placed_to_approved, 4)             AS step_approved,
    ROUND(step_approved_to_shipped, 4)            AS step_shipped,
    ROUND(step_shipped_to_delivered, 4)           AS step_delivered,
    ROUND(step_delivered_to_on_time, 4)           AS step_on_time,
    ROUND(cum_delivered, 4)                       AS cum_delivered,
    ROUND(delivered_ci95_low, 4)                  AS cum_delivered_ci_low,
    ROUND(delivered_ci95_high, 4)                 AS cum_delivered_ci_high,
    ROUND(cum_on_time, 4)                         AS cum_on_time,
    ROUND(on_time_ci95_low, 4)                    AS cum_on_time_ci_low,
    ROUND(on_time_ci95_high, 4)                   AS cum_on_time_ci_high,
    CASE WHEN delivered_ci95_high < total_cum_delivered THEN 'below benchmark'
         WHEN delivered_ci95_low  > total_cum_delivered THEN 'above benchmark'
         ELSE 'not distinguishable' END           AS cum_delivered_vs_orders_with_items,
    CASE WHEN on_time_ci95_high < total_cum_on_time THEN 'below benchmark'
         WHEN on_time_ci95_low  > total_cum_on_time THEN 'above benchmark'
         ELSE 'not distinguishable' END           AS cum_on_time_vs_orders_with_items
FROM ranked CROSS JOIN benchmark
WHERE volume_rank <= 10
ORDER BY volume_rank;

-- Benchmark rows used above (grand total vs orders with at least one item).
-- @query: funnel_benchmarks
SELECT
    segment_type,
    n_placed,
    ROUND(step_placed_to_approved, 4)    AS step_approved,
    ROUND(step_approved_to_shipped, 4)   AS step_shipped,
    ROUND(step_shipped_to_delivered, 4)  AS step_delivered,
    ROUND(step_delivered_to_on_time, 4)  AS step_on_time,
    ROUND(cum_delivered, 4)              AS cum_delivered,
    ROUND(cum_on_time, 4)                AS cum_on_time
FROM funnel_segment_summary
WHERE segment_type IN ('total', 'total_with_items')
ORDER BY segment_type;

-- How much of the window the top-10 categories cover, and the size of the
-- buckets excluded from the ranking.
-- @query: category_bucket_coverage
WITH s AS (
    SELECT segment, n_placed,
           ROW_NUMBER() OVER (
               ORDER BY (segment IN ('(no items)', '(uncategorized)')), n_placed DESC, segment
           ) AS rk
    FROM funnel_segment_summary
    WHERE segment_type = 'category'
)
SELECT
    CASE WHEN segment IN ('(no items)', '(uncategorized)') THEN segment
         WHEN rk <= 10 THEN 'top-10 categories'
         ELSE 'other categories' END             AS bucket,
    COUNT(*)                                     AS n_categories,
    SUM(n_placed)                                AS n_placed,
    ROUND(SUM(n_placed) / SUM(SUM(n_placed)) OVER (), 4) AS share_of_window_orders
FROM s
GROUP BY 1
ORDER BY n_placed DESC, bucket;


-- -----------------------------------------------------------------------------
-- RESULT 4 -- where orders are lost: order_status of orders that stopped at each
-- step (analysis window). Explains the drops in RESULT 1-3.
-- -----------------------------------------------------------------------------

-- @query: lost_orders_by_status
WITH stopped AS (
    SELECT
        order_status,
        CASE
            WHEN NOT reached_approved  THEN '1 placed -> not approved'
            WHEN NOT reached_shipped   THEN '2 approved -> not shipped'
            WHEN NOT reached_delivered THEN '3 shipped -> not delivered'
            WHEN NOT reached_on_time   THEN '4 delivered -> late'
        END AS stopped_after
    FROM funnel_orders
    WHERE in_window AND NOT reached_on_time
)
SELECT
    stopped_after,
    order_status,
    COUNT(*)                                                         AS n_orders,
    ROUND(COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY stopped_after), 4) AS share_within_step
FROM stopped
GROUP BY 1, 2
ORDER BY stopped_after, n_orders DESC, order_status;


-- Which states concentrate the losses of each step? share_of_losses /
-- share_of_orders > 1 means the state loses more than its weight.
-- @query: loss_concentration_by_state
WITH per_state AS (
    SELECT
        customer_state,
        COUNT(*)                                                   AS n_placed,
        COUNT(*) FILTER (WHERE reached_approved AND NOT reached_shipped)   AS lost_approved_to_shipped,
        COUNT(*) FILTER (WHERE reached_shipped  AND NOT reached_delivered) AS lost_shipped_to_delivered
    FROM funnel_orders
    WHERE in_window
    GROUP BY customer_state
),
shares AS (
    SELECT
        customer_state,
        n_placed,
        lost_approved_to_shipped,
        lost_shipped_to_delivered,
        n_placed                  / SUM(n_placed)                  OVER () AS share_of_orders,
        lost_approved_to_shipped  / SUM(lost_approved_to_shipped)  OVER () AS share_of_lost_not_shipped,
        lost_shipped_to_delivered / SUM(lost_shipped_to_delivered) OVER () AS share_of_lost_not_delivered
    FROM per_state
)
SELECT
    customer_state,
    n_placed,
    lost_approved_to_shipped,
    lost_shipped_to_delivered,
    ROUND(share_of_orders, 4)                                         AS share_of_orders,
    ROUND(share_of_lost_not_shipped, 4)                               AS share_of_lost_not_shipped,
    ROUND(share_of_lost_not_delivered, 4)                             AS share_of_lost_not_delivered,
    ROUND(share_of_lost_not_delivered / share_of_orders, 2)           AS not_delivered_loss_index
FROM shares
WHERE n_placed >= 1000          -- index is unstable for small states
ORDER BY lost_shipped_to_delivered DESC, customer_state;


-- Orders stuck in 'shipped' (carrier date, no delivery date): are they recent
-- (still in transit when the extract was taken = right-censoring) or old (lost)?
-- @query: stuck_in_transit_by_purchase_quarter
WITH stuck AS (
    SELECT
        DATE_TRUNC('quarter', order_purchase_timestamp)::DATE AS purchase_quarter,
        reached_shipped AND NOT reached_delivered              AS is_stuck
    FROM funnel_orders
    WHERE in_window AND reached_shipped
)
SELECT
    purchase_quarter,
    COUNT(*)                                     AS n_shipped,
    COUNT(*) FILTER (WHERE is_stuck)             AS n_not_delivered,
    ROUND(AVG(is_stuck::INT), 4)                 AS share_not_delivered
FROM stuck
GROUP BY purchase_quarter
ORDER BY purchase_quarter;


-- -----------------------------------------------------------------------------
-- RESULT 5 -- window sensitivity: does excluding the edge months change the rates?
-- -----------------------------------------------------------------------------

-- @query: window_sensitivity
WITH scenarios AS (
    SELECT 'A. all orders (no exclusion)' AS scenario, * FROM funnel_orders
    UNION ALL
    SELECT 'B. exclude 2018-09 and 2018-10 only', * FROM funnel_orders
    WHERE order_purchase_timestamp < TIMESTAMP '2018-09-01'
    UNION ALL
    SELECT 'C. analysis window 2017-01 .. 2018-08', * FROM funnel_orders
    WHERE in_window
    UNION ALL
    SELECT 'D. excluded months only (2016 + 2018-09/10)', * FROM funnel_orders
    WHERE NOT in_window
)
SELECT
    scenario,
    COUNT(*)                                                  AS n_placed,
    ROUND(AVG(reached_approved::INT),  4)                     AS cum_approved,
    ROUND(AVG(reached_shipped::INT),   4)                     AS cum_shipped,
    ROUND(AVG(reached_delivered::INT), 4)                     AS cum_delivered,
    ROUND(AVG(reached_on_time::INT),   4)                     AS cum_on_time
FROM scenarios
GROUP BY scenario
ORDER BY scenario;

-- Monthly cumulative delivered rate at the edges of the data (context for the
-- window choice; full monthly table in results/00_data_quality.md).
-- @query: monthly_funnel_edges
SELECT
    purchase_month,
    in_window,
    COUNT(*)                                   AS n_placed,
    ROUND(AVG(reached_approved::INT),  4)      AS cum_approved,
    ROUND(AVG(reached_shipped::INT),   4)      AS cum_shipped,
    ROUND(AVG(reached_delivered::INT), 4)      AS cum_delivered,
    ROUND(AVG(reached_on_time::INT),   4)      AS cum_on_time
FROM funnel_orders
WHERE purchase_month < DATE '2017-03-01' OR purchase_month >= DATE '2018-06-01'
GROUP BY purchase_month, in_window
ORDER BY purchase_month;


-- -----------------------------------------------------------------------------
-- RESULT 6 -- reviews as an OUTCOME of the delivery experience (analysis window)
-- -----------------------------------------------------------------------------

-- On-time share by purchase month (context: lateness is not constant over time).
-- @query: on_time_by_month
SELECT
    purchase_month,
    COUNT(*) FILTER (WHERE has_delivered)                               AS n_delivered,
    ROUND(AVG(has_on_time::INT) FILTER (WHERE has_delivered), 4)        AS on_time_share_of_delivered
FROM funnel_orders
WHERE in_window
GROUP BY purchase_month
ORDER BY purchase_month;

-- Review score by delivery outcome.
-- @query: review_by_delivery_outcome
WITH reviewed AS (
    SELECT delivery_outcome, review_score
    FROM funnel_orders
    WHERE in_window
),
agg AS (
    SELECT
        delivery_outcome,
        COUNT(*)                                       AS n_orders,
        COUNT(review_score)                            AS n_reviewed,
        AVG(review_score)                              AS avg_score,
        STDDEV_SAMP(review_score)                      AS sd_score,
        COUNT(*) FILTER (WHERE review_score <= 2)      AS n_score_1_2
    FROM reviewed
    GROUP BY delivery_outcome
)
SELECT
    delivery_outcome,
    n_orders,
    n_reviewed,
    ROUND(avg_score, 3)                                            AS avg_score,
    ROUND(avg_score - 1.96 * sd_score / SQRT(n_reviewed), 3)       AS avg_score_ci_low,
    ROUND(avg_score + 1.96 * sd_score / SQRT(n_reviewed), 3)       AS avg_score_ci_high,
    ROUND(n_score_1_2 / n_reviewed, 4)                             AS share_score_1_2,
    ROUND(wilson_low (n_score_1_2, n_reviewed), 4)                 AS share_1_2_ci_low,
    ROUND(wilson_high(n_score_1_2, n_reviewed), 4)                 AS share_1_2_ci_high
FROM agg
ORDER BY CASE delivery_outcome WHEN 'on_time' THEN 1 WHEN 'late' THEN 2 ELSE 3 END;

-- Review score by how many days late the delivery was.
-- @query: review_by_days_late
WITH bucketed AS (
    SELECT
        CASE
            WHEN delivery_outcome = 'not_delivered' THEN '5 not delivered'
            WHEN days_late <= 0                     THEN '1 on time (<= 0 days)'
            WHEN days_late BETWEEN 1 AND 3          THEN '2 late 1-3 days'
            WHEN days_late BETWEEN 4 AND 7          THEN '3 late 4-7 days'
            ELSE                                         '4 late 8+ days'
        END AS delay_bucket,
        review_score
    FROM funnel_orders
    WHERE in_window
),
agg AS (
    SELECT
        delay_bucket,
        COUNT(*)                                       AS n_orders,
        COUNT(review_score)                            AS n_reviewed,
        AVG(review_score)                              AS avg_score,
        STDDEV_SAMP(review_score)                      AS sd_score,
        COUNT(*) FILTER (WHERE review_score <= 2)      AS n_score_1_2
    FROM bucketed
    GROUP BY delay_bucket
)
SELECT
    delay_bucket,
    n_orders,
    n_reviewed,
    ROUND(avg_score, 3)                                            AS avg_score,
    ROUND(avg_score - 1.96 * sd_score / SQRT(n_reviewed), 3)       AS avg_score_ci_low,
    ROUND(avg_score + 1.96 * sd_score / SQRT(n_reviewed), 3)       AS avg_score_ci_high,
    ROUND(n_score_1_2 / n_reviewed, 4)                             AS share_score_1_2,
    ROUND(wilson_low (n_score_1_2, n_reviewed), 4)                 AS share_1_2_ci_low,
    ROUND(wilson_high(n_score_1_2, n_reviewed), 4)                 AS share_1_2_ci_high
FROM agg
ORDER BY delay_bucket;
