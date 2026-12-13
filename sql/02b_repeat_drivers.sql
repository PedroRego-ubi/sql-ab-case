-- =============================================================================
-- 02b_repeat_drivers.sql -- what is associated with a 90-day repeat purchase,
--                           and baseline numbers for the Phase 3 experiment
-- =============================================================================
-- Run with:  python scripts/run_sql.py sql/02b_repeat_drivers.sql
--            (after 01_funnel.sql and 02_cohorts.sql: uses the views
--             funnel_orders and customer_cohort and the wilson_* macros)
-- Output:    results/02b_repeat_drivers.md
--
-- CORRELATION, NOT CAUSATION
--   Every rate here compares customers who SELF-SELECTED into different first-
--   purchase experiences (region, category, basket, delivery luck). Differences
--   are associations; confounders (e.g. state drives both lateness and freight)
--   are not controlled. Causal claims need an experiment -> Phase 3.
--
-- POPULATION
--   Customers (customer_unique_id) whose first purchase is in 2017-01..2018-08
--   AND who are observable for 90 days (first_purchase_date + 90 <= cutoff
--   2018-08-22), i.e. customer_cohort.in_cohort_window AND eligible_90.
--   Outcome: repeat_90 (definition in 02_cohorts.sql).
--
-- FIRST-PURCHASE EXPERIENCE = attributes of the FIRST ORDER
--   The first purchase day can contain several orders (same-day rule). Its
--   attributes are taken from the earliest valid order of that day
--   (customer_cohort.first_order_id; ties by order_id). Query `population`
--   reports how many customers had > 1 order on their first day.
--   delivery_outcome   on_time / late / not_delivered (01_funnel.sql definition)
--   review_score       latest answered review of that order (01_funnel.sql);
--                      '(no review)' if none
--   customer_state     state of that order; top 10 states by customers shown
--   category           primary category of that order (Phase 1 rule: highest
--                      summed item price); top 10 categories shown
--   freight_share      SUM(freight_value) / (SUM(price) + SUM(freight_value)) over
--                      the order's items, i.e. freight as a share of what the
--                      customer paid for that order. Quartiles via NTILE(4) over
--                      the population; '(no items)' if the order has no items.
--
-- METRICS
--   repeat_rate_90     repeaters / customers in the level; 95% Wilson CI
--   rate_ratio         level rate / overall population rate
--   factor spread      max - min level rate within a factor, among levels with
--                      >= 500 customers, EXCLUDING missing-value levels
--                      ('(no review)', '(no items)': they are not values of the
--                      factor); 'yes' if the two 95% CIs do not overlap. With 10
--                      levels the extremes are partly selected by noise (winner's
--                      curse); treat the spread as an upper bound.
-- =============================================================================


-- -----------------------------------------------------------------------------
-- One row per eligible customer with the attributes of the first order
-- -----------------------------------------------------------------------------

-- @setup: view_first_purchase_experience
CREATE OR REPLACE VIEW first_purchase_experience AS
WITH population AS (
    SELECT customer_unique_id, first_order_id, n_orders_first_day, repeat_90
    FROM customer_cohort
    WHERE in_cohort_window AND eligible_90
),
order_value AS (
    SELECT
        order_id,
        SUM(price)                                         AS items_value,
        SUM(freight_value)                                 AS freight_value,
        SUM(price) + SUM(freight_value)                    AS order_value
    FROM order_items
    GROUP BY order_id
),
joined AS (
    SELECT
        p.customer_unique_id,
        p.n_orders_first_day,
        p.repeat_90,
        f.delivery_outcome,
        COALESCE(f.review_score::VARCHAR, '(no review)')   AS review_score,
        f.customer_state,
        f.category,
        v.items_value,
        v.freight_value,
        v.order_value,
        v.freight_value / NULLIF(v.order_value, 0)         AS freight_share
    FROM population p
    JOIN funnel_orders f ON f.order_id = p.first_order_id
    LEFT JOIN order_value v ON v.order_id = p.first_order_id
)
SELECT
    *,
    CASE WHEN freight_share IS NOT NULL
         -- customer_unique_id breaks ties so equal shares split deterministically
         THEN NTILE(4) OVER (PARTITION BY freight_share IS NOT NULL
                             ORDER BY freight_share, customer_unique_id)
    END                                                    AS freight_share_quartile
FROM joined;

-- Guard: one row per customer.
-- @assert: first_purchase_experience_one_row_per_customer
SELECT customer_unique_id, COUNT(*) AS n
FROM first_purchase_experience
GROUP BY customer_unique_id
HAVING COUNT(*) > 1;

-- Guard: every eligible customer is present (no row lost in the joins).
-- @assert: first_purchase_experience_complete
SELECT
    (SELECT COUNT(*) FROM first_purchase_experience) AS n_view,
    (SELECT COUNT(*) FROM customer_cohort WHERE in_cohort_window AND eligible_90) AS n_expected
WHERE (SELECT COUNT(*) FROM first_purchase_experience)
   <> (SELECT COUNT(*) FROM customer_cohort WHERE in_cohort_window AND eligible_90);


-- -----------------------------------------------------------------------------
-- Long table: repeat rate by factor level
-- -----------------------------------------------------------------------------

-- @setup: view_repeat90_by_factor
CREATE OR REPLACE VIEW repeat90_by_factor AS
WITH top_states AS (
    SELECT customer_state FROM first_purchase_experience
    GROUP BY 1 ORDER BY COUNT(*) DESC, customer_state LIMIT 10
),
top_categories AS (
    SELECT category FROM first_purchase_experience
    WHERE category NOT IN ('(no items)', '(uncategorized)')
    GROUP BY 1 ORDER BY COUNT(*) DESC, category LIMIT 10
),
quartile_labels AS (
    SELECT
        freight_share_quartile,
        'Q' || freight_share_quartile || ' ('
            || ROUND(100 * MIN(freight_share), 1) || '%-'
            || ROUND(100 * MAX(freight_share), 1) || '%)'  AS label
    FROM first_purchase_experience
    WHERE freight_share_quartile IS NOT NULL
    GROUP BY 1
),
levels AS (
    SELECT 'delivery_outcome' AS factor, delivery_outcome AS level,
           CASE delivery_outcome WHEN 'on_time' THEN 1 WHEN 'late' THEN 2 ELSE 3 END AS level_order,
           repeat_90
    FROM first_purchase_experience
    UNION ALL
    SELECT 'review_score', review_score,
           CASE WHEN review_score = '(no review)' THEN 9 ELSE review_score::INT END,
           repeat_90
    FROM first_purchase_experience
    UNION ALL
    SELECT 'customer_state_top10', f.customer_state, NULL, f.repeat_90
    FROM first_purchase_experience f JOIN top_states USING (customer_state)
    UNION ALL
    SELECT 'category_top10', f.category, NULL, f.repeat_90
    FROM first_purchase_experience f JOIN top_categories USING (category)
    UNION ALL
    SELECT 'freight_share_quartile', COALESCE(q.label, '(no items)'),
           COALESCE(f.freight_share_quartile, 9), f.repeat_90
    FROM first_purchase_experience f
    LEFT JOIN quartile_labels q USING (freight_share_quartile)
),
overall AS (
    SELECT AVG(repeat_90::INT) AS overall_rate FROM first_purchase_experience
)
SELECT
    factor,
    level,
    level_order,
    COUNT(*)                                              AS n_customers,
    COUNT(*) FILTER (WHERE repeat_90)                     AS n_repeat,
    AVG(repeat_90::INT)                                   AS repeat_rate_90,
    wilson_low (COUNT(*) FILTER (WHERE repeat_90), COUNT(*))  AS ci_low,
    wilson_high(COUNT(*) FILTER (WHERE repeat_90), COUNT(*))  AS ci_high,
    AVG(repeat_90::INT) / ANY_VALUE(overall.overall_rate)     AS rate_ratio
FROM levels CROSS JOIN overall
GROUP BY factor, level, level_order;


-- -----------------------------------------------------------------------------
-- RESULTS
-- -----------------------------------------------------------------------------

-- @query: population
SELECT
    COUNT(*)                                          AS n_customers,
    COUNT(*) FILTER (WHERE repeat_90)                 AS n_repeat_90,
    COUNT(*) FILTER (WHERE n_orders_first_day > 1)    AS customers_with_2plus_orders_on_first_day
FROM first_purchase_experience;

-- @query: repeat90_by_delivery_outcome
SELECT level AS delivery_outcome, n_customers, n_repeat,
       ROUND(repeat_rate_90, 4) AS repeat_rate_90,
       ROUND(ci_low, 4) AS ci_low, ROUND(ci_high, 4) AS ci_high,
       ROUND(rate_ratio, 2) AS rate_ratio
FROM repeat90_by_factor WHERE factor = 'delivery_outcome'
ORDER BY level_order;

-- @query: repeat90_by_review_score
SELECT level AS review_score, n_customers, n_repeat,
       ROUND(repeat_rate_90, 4) AS repeat_rate_90,
       ROUND(ci_low, 4) AS ci_low, ROUND(ci_high, 4) AS ci_high,
       ROUND(rate_ratio, 2) AS rate_ratio
FROM repeat90_by_factor WHERE factor = 'review_score'
ORDER BY level_order;

-- @query: repeat90_by_state_top10
SELECT level AS customer_state, n_customers, n_repeat,
       ROUND(repeat_rate_90, 4) AS repeat_rate_90,
       ROUND(ci_low, 4) AS ci_low, ROUND(ci_high, 4) AS ci_high,
       ROUND(rate_ratio, 2) AS rate_ratio
FROM repeat90_by_factor WHERE factor = 'customer_state_top10'
ORDER BY n_customers DESC, level;

-- @query: repeat90_by_category_top10
SELECT level AS category, n_customers, n_repeat,
       ROUND(repeat_rate_90, 4) AS repeat_rate_90,
       ROUND(ci_low, 4) AS ci_low, ROUND(ci_high, 4) AS ci_high,
       ROUND(rate_ratio, 2) AS rate_ratio
FROM repeat90_by_factor WHERE factor = 'category_top10'
ORDER BY n_customers DESC, level;

-- @query: repeat90_by_freight_share_quartile
SELECT level AS freight_share_quartile, n_customers, n_repeat,
       ROUND(repeat_rate_90, 4) AS repeat_rate_90,
       ROUND(ci_low, 4) AS ci_low, ROUND(ci_high, 4) AS ci_high,
       ROUND(rate_ratio, 2) AS rate_ratio
FROM repeat90_by_factor WHERE factor = 'freight_share_quartile'
ORDER BY level_order;

-- Which factors separate repeat rates the most? Levels with >= 500 customers,
-- missing-value levels excluded.
-- @query: factor_spread
WITH eligible_levels AS (
    SELECT * FROM repeat90_by_factor
    WHERE n_customers >= 500
      AND level NOT IN ('(no review)', '(no items)')
),
extremes AS (
    SELECT
        factor,
        ARG_MAX(level, repeat_rate_90)    AS best_level,
        MAX(repeat_rate_90)               AS best_rate,
        ARG_MAX(ci_low, repeat_rate_90)   AS best_ci_low,
        ARG_MAX(ci_high, repeat_rate_90)  AS best_ci_high,
        ARG_MIN(level, repeat_rate_90)    AS worst_level,
        MIN(repeat_rate_90)               AS worst_rate,
        ARG_MIN(ci_low, repeat_rate_90)   AS worst_ci_low,
        ARG_MIN(ci_high, repeat_rate_90)  AS worst_ci_high,
        COUNT(*)                          AS n_levels
    FROM eligible_levels
    GROUP BY factor
)
SELECT
    factor,
    n_levels,
    best_level,
    ROUND(best_rate, 4)                                        AS best_rate,
    ROUND(best_ci_low, 4) || ' - ' || ROUND(best_ci_high, 4)   AS best_ci,
    worst_level,
    ROUND(worst_rate, 4)                                       AS worst_rate,
    ROUND(worst_ci_low, 4) || ' - ' || ROUND(worst_ci_high, 4) AS worst_ci,
    ROUND(best_rate - worst_rate, 4)                           AS spread_pp_as_share,
    ROUND(best_rate / NULLIF(worst_rate, 0), 2)                AS best_to_worst_ratio,
    CASE WHEN worst_ci_high < best_ci_low THEN 'yes' ELSE 'no' END AS cis_do_not_overlap
FROM extremes
ORDER BY best_rate - worst_rate DESC;


-- -----------------------------------------------------------------------------
-- ORDER VALUE / FREIGHT BASELINE -- prepared in Phase 2 for a free-shipping test.
-- That test was DROPPED in Phase 3 (freight share shows no association with repeat
-- purchase, and conversion is not observable); kept as descriptive context.
-- -----------------------------------------------------------------------------
-- Order value = SUM(price) + SUM(freight_value) of the order's items (BRL).
-- freight_share = freight / order value (as above). Two populations:
--   'valid orders 2017-01..2018-08'  every valid order (02_cohorts.sql rule) with
--                                    items, purchased in the analysis window
--   'first orders, 90d-eligible'     the first order of each customer in the
--                                    repeat-purchase population above
-- STDDEV_SAMP is the sample standard deviation.

-- @query: baseline_order_value_and_freight
WITH order_value AS (
    SELECT order_id,
           SUM(price) + SUM(freight_value)                    AS order_value,
           SUM(freight_value)                                 AS freight_value,
           SUM(freight_value) / NULLIF(SUM(price) + SUM(freight_value), 0) AS freight_share
    FROM order_items
    GROUP BY order_id
),
valid_window_orders AS (
    SELECT 'valid orders 2017-01..2018-08' AS population, v.*
    FROM orders o
    JOIN order_value v USING (order_id)
    WHERE o.order_approved_at IS NOT NULL
      AND o.order_status NOT IN ('canceled', 'unavailable')
      AND o.order_purchase_timestamp >= TIMESTAMP '2017-01-01'
      AND o.order_purchase_timestamp <  TIMESTAMP '2018-09-01'
),
first_orders AS (
    SELECT 'first orders, 90d-eligible' AS population, v.*
    FROM customer_cohort c
    JOIN order_value v ON v.order_id = c.first_order_id
    WHERE c.in_cohort_window AND c.eligible_90
),
both_pops AS (
    SELECT * FROM valid_window_orders
    UNION ALL
    SELECT * FROM first_orders
),
long AS (
    SELECT population, 'order_value_brl' AS metric, order_value AS x FROM both_pops
    UNION ALL
    SELECT population, 'freight_value_brl', freight_value FROM both_pops
    UNION ALL
    SELECT population, 'freight_share', freight_share FROM both_pops
)
SELECT
    population,
    metric,
    COUNT(*)                              AS n_orders,
    ROUND(AVG(x), 4)                      AS mean,
    ROUND(STDDEV_SAMP(x), 4)              AS sd,
    ROUND(QUANTILE_CONT(x, 0.25), 4)      AS p25,
    ROUND(QUANTILE_CONT(x, 0.50), 4)      AS p50_median,
    ROUND(QUANTILE_CONT(x, 0.75), 4)      AS p75,
    ROUND(QUANTILE_CONT(x, 0.90), 4)      AS p90
FROM long
GROUP BY population, metric
ORDER BY population DESC, metric;

-- Share of orders whose freight is more than 20% of the order value.
-- @query: baseline_freight_above_20pct
WITH order_value AS (
    SELECT order_id,
           SUM(freight_value) / NULLIF(SUM(price) + SUM(freight_value), 0) AS freight_share
    FROM order_items
    GROUP BY order_id
),
pops AS (
    SELECT 'valid orders 2017-01..2018-08' AS population, v.freight_share
    FROM orders o JOIN order_value v USING (order_id)
    WHERE o.order_approved_at IS NOT NULL
      AND o.order_status NOT IN ('canceled', 'unavailable')
      AND o.order_purchase_timestamp >= TIMESTAMP '2017-01-01'
      AND o.order_purchase_timestamp <  TIMESTAMP '2018-09-01'
    UNION ALL
    SELECT 'first orders, 90d-eligible', freight_share
    FROM first_purchase_experience
    WHERE freight_share IS NOT NULL
)
SELECT
    population,
    COUNT(*)                                            AS n_orders,
    COUNT(*) FILTER (WHERE freight_share > 0.20)        AS n_freight_above_20pct,
    ROUND(AVG((freight_share > 0.20)::INT), 4)          AS share_freight_above_20pct
FROM pops
GROUP BY population
ORDER BY population DESC;

-- Baseline 90-day repeat rate for power calculations. For a binary outcome the
-- per-customer standard deviation is sqrt(p * (1 - p)).
-- @query: baseline_repeat_90
WITH agg AS (
    SELECT COUNT(*) AS n_customers,
           COUNT(*) FILTER (WHERE repeat_90) AS n_repeat,
           AVG(repeat_90::INT) AS p
    FROM first_purchase_experience
)
SELECT
    n_customers,
    n_repeat,
    ROUND(p, 5)                                 AS repeat_rate_90,
    ROUND(SQRT(p * (1 - p)), 5)                 AS sd_per_customer,
    ROUND(SQRT(p * (1 - p) / n_customers), 6)   AS standard_error,
    ROUND(wilson_low (n_repeat, n_customers), 5) AS ci_low,
    ROUND(wilson_high(n_repeat, n_customers), 5) AS ci_high
FROM agg;

-- Contrasts between the natural endpoints of the two ORDERED factors (chosen by
-- the factor's meaning, not by the observed extremes; added after the first look
-- at the data, so not pre-registered): on_time vs late, review score 5 vs 1.
-- Two-proportion z-test with pooled SE; |z| > 1.96 ~ p < 0.05, unadjusted.
-- @query: pairwise_contrasts
WITH pairs AS (
    SELECT 'delivery_outcome' AS factor, 'on_time' AS level_a, 'late' AS level_b
    UNION ALL SELECT 'review_score', '5', '1'
),
j AS (
    SELECT p.factor, p.level_a, p.level_b,
           a.n_customers AS n_a, a.n_repeat AS x_a, a.repeat_rate_90 AS rate_a,
           a.ci_low AS ci_low_a, a.ci_high AS ci_high_a,
           b.n_customers AS n_b, b.n_repeat AS x_b, b.repeat_rate_90 AS rate_b,
           b.ci_low AS ci_low_b, b.ci_high AS ci_high_b
    FROM pairs p
    JOIN repeat90_by_factor a ON a.factor = p.factor AND a.level = p.level_a
    JOIN repeat90_by_factor b ON b.factor = p.factor AND b.level = p.level_b
),
z AS (
    SELECT *,
           (x_a + x_b) / (n_a + n_b) AS pooled_p
    FROM j
)
SELECT
    factor,
    level_a, ROUND(rate_a, 4) AS rate_a, ROUND(ci_low_a, 4) || ' - ' || ROUND(ci_high_a, 4) AS ci_a,
    level_b, ROUND(rate_b, 4) AS rate_b, ROUND(ci_low_b, 4) || ' - ' || ROUND(ci_high_b, 4) AS ci_b,
    ROUND(rate_a - rate_b, 4)                                                   AS difference,
    ROUND((rate_a - rate_b) / SQRT(pooled_p * (1 - pooled_p) * (1 / n_a + 1 / n_b)), 2) AS z_stat
FROM z
ORDER BY factor;
