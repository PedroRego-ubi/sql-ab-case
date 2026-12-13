-- =============================================================================
-- 03a_design_inputs.sql -- inputs for designing the delivery-promise buffer test
-- =============================================================================
-- Run with:  python scripts/run_sql.py sql/03a_design_inputs.sql
--            (after 01_funnel.sql and 02_cohorts.sql: uses funnel_orders,
--             customer_cohort, first_purchase_experience and wilson_* macros)
-- Output:    results/03a_design_inputs.md
--
-- INTERVENTION BEING SIZED
--   Show customers a promised delivery date of estimated_delivery_date + B days
--   (B = 1..7). Actual delivery is assumed UNCHANGED; only the promise moves.
--   An order delivered d days late (1 <= d <= B) would therefore count as on time.
--
-- POPULATION (same as the funnel window)
--   Orders purchased 2017-01-01 .. 2018-08-31 (funnel_orders.in_window).
--   Primary-metric population = DELIVERED orders with a review; the order's score
--   is its latest answered review (01_funnel.sql rule).
--
-- PRIMARY METRIC
--   share_score_1_2 = delivered orders whose review score is 1 or 2
--                     / delivered orders with a review
--   Per-order SD for a proportion: sqrt(p * (1 - p)).
--
-- EXPECTED EFFECT (deterministic counterfactual -- an ASSUMPTION, not a result)
--   For buffer B, orders delivered 1..B days late become on time. We assume their
--   score distribution becomes that of on-time orders, i.e. their share of 1-2
--   scores becomes p12_on_time. Then, per buffer:
--     expected_p12_treatment = (n12_all - n12_affected
--                               + n_affected * p12_on_time) / n_reviewed
--   This is an UPPER-BOUND mechanism: it assumes the bad score is caused entirely
--   by missing the promise, not by the slow delivery itself.
--
-- SAMPLE SIZE (two-sided alpha = 0.05, power = 0.80, equal groups)
--   n_per_group = ( z_{1-a/2} * sqrt(2 * pbar * (1 - pbar))
--                 + z_{1-b}   * sqrt(p1 * (1 - p1) + p2 * (1 - p2)) )^2 / (p1 - p2)^2
--   z_{0.975} = 1.959964, z_{0.80} = 0.841621, pbar = (p1 + p2) / 2.
--   Unit of the sample size = delivered orders with a review (the metric's
--   denominator). Randomisation is by customer; query `design_effect` checks
--   that clustering of orders within customers does not inflate the variance.
-- =============================================================================


-- -----------------------------------------------------------------------------
-- Helper: standard normal CDF (DuckDB has none). Zelen & Severo (1964), Abramowitz
-- & Stegun 26.2.17, absolute error < 7.5e-8. Also used by 03_ab_test.sql.
-- -----------------------------------------------------------------------------

-- @setup: macro_norm_cdf
CREATE OR REPLACE MACRO norm_cdf(x) AS (
    CASE WHEN x >= 0 THEN
        1 - (EXP(-x * x / 2) / SQRT(2 * PI())) * (
              0.319381530  * (1 / (1 + 0.2316419 * x))
            - 0.356563782  * POW(1 / (1 + 0.2316419 * x), 2)
            + 1.781477937  * POW(1 / (1 + 0.2316419 * x), 3)
            - 1.821255978  * POW(1 / (1 + 0.2316419 * x), 4)
            + 1.330274429  * POW(1 / (1 + 0.2316419 * x), 5))
    ELSE
        (EXP(-x * x / 2) / SQRT(2 * PI())) * (
              0.319381530  * (1 / (1 - 0.2316419 * x))
            - 0.356563782  * POW(1 / (1 - 0.2316419 * x), 2)
            + 1.781477937  * POW(1 / (1 - 0.2316419 * x), 3)
            - 1.821255978  * POW(1 / (1 - 0.2316419 * x), 4)
            + 1.330274429  * POW(1 / (1 - 0.2316419 * x), 5))
    END
);

-- Sanity check of the macro against known values (Phi(1.959964) = 0.975,
-- Phi(0) = 0.5, Phi(-1) = 0.158655); any error above 1e-6 fails the run.
-- @assert: norm_cdf_accuracy
SELECT x, expected, norm_cdf(x) AS got
FROM (VALUES (1.959964, 0.975), (0.0, 0.5), (-1.0, 0.158655254), (0.841621, 0.8)) t(x, expected)
WHERE ABS(norm_cdf(x) - expected) > 1e-6;


-- -----------------------------------------------------------------------------
-- 1. Baseline of the primary and secondary metrics
-- -----------------------------------------------------------------------------

-- @query: primary_metric_baseline
WITH delivered AS (
    SELECT * FROM funnel_orders WHERE in_window AND has_delivered
),
reviewed AS (
    SELECT * FROM delivered WHERE review_score IS NOT NULL
)
SELECT
    (SELECT COUNT(*) FROM delivered)                                    AS n_delivered,
    COUNT(*)                                                            AS n_delivered_reviewed,
    COUNT(*) FILTER (WHERE review_score <= 2)                           AS n_score_1_2,
    ROUND(AVG((review_score <= 2)::INT), 5)                             AS share_score_1_2,
    ROUND(SQRT(AVG((review_score <= 2)::INT)
               * (1 - AVG((review_score <= 2)::INT))), 5)               AS sd_share_score_1_2,
    ROUND(AVG(review_score), 4)                                         AS avg_score,
    ROUND(STDDEV_SAMP(review_score), 4)                                 AS sd_score,
    ROUND((SELECT AVG(has_on_time::INT) FROM delivered), 5)             AS on_time_share_of_delivered,
    ROUND(AVG((review_score <= 2)::INT) FILTER (WHERE has_on_time), 5)  AS share_1_2_on_time_orders,
    ROUND(AVG((review_score <= 2)::INT) FILTER (WHERE NOT has_on_time), 5) AS share_1_2_late_orders
FROM reviewed;

-- Score distribution of on-time delivered orders: the distribution that the
-- power simulation (scripts/power_simulation.py) re-draws from.
-- @query: on_time_score_distribution
SELECT
    review_score,
    COUNT(*)                                       AS n_orders,
    ROUND(COUNT(*) / SUM(COUNT(*)) OVER (), 5)     AS share
FROM funnel_orders
WHERE in_window AND has_delivered AND has_on_time AND review_score IS NOT NULL
GROUP BY review_score
ORDER BY review_score;


-- -----------------------------------------------------------------------------
-- 2. Deterministic counterfactual for B = 1..7 days
-- -----------------------------------------------------------------------------

-- @setup: view_buffer_counterfactual
CREATE OR REPLACE VIEW buffer_counterfactual AS
WITH buffers AS (
    SELECT UNNEST(RANGE(1, 8)) AS buffer_days
),
delivered AS (
    SELECT has_on_time, days_late, review_score
    FROM funnel_orders
    WHERE in_window AND has_delivered
),
base AS (
    SELECT
        COUNT(*)                                                     AS n_delivered,
        COUNT(*) FILTER (WHERE NOT has_on_time)                      AS n_late,
        COUNT(*) FILTER (WHERE has_on_time)                          AS n_on_time,
        COUNT(review_score)                                          AS n_reviewed,
        COUNT(*) FILTER (WHERE review_score <= 2)                    AS n12,
        AVG((review_score <= 2)::INT) FILTER (WHERE has_on_time)     AS p12_on_time,
        AVG(review_score)               FILTER (WHERE has_on_time)   AS avg_score_on_time,
        SUM(review_score)                                            AS sum_score
    FROM delivered
),
affected AS (
    SELECT
        b.buffer_days,
        COUNT(*) FILTER (WHERE NOT d.has_on_time AND d.days_late <= b.buffer_days)  AS n_late_recovered,
        COUNT(d.review_score) FILTER (WHERE NOT d.has_on_time AND d.days_late <= b.buffer_days) AS n_affected_reviewed,
        COUNT(*) FILTER (WHERE NOT d.has_on_time AND d.days_late <= b.buffer_days
                           AND d.review_score <= 2)                                 AS n12_affected,
        SUM(d.review_score) FILTER (WHERE NOT d.has_on_time AND d.days_late <= b.buffer_days) AS sum_score_affected
    FROM buffers b
    CROSS JOIN delivered d
    GROUP BY b.buffer_days
)
SELECT
    a.buffer_days,
    base.n_late,
    a.n_late_recovered,
    a.n_late_recovered / base.n_late                                      AS share_of_late_recovered,
    base.n_on_time / base.n_delivered                                     AS on_time_share_control,
    (base.n_on_time + a.n_late_recovered) / base.n_delivered              AS on_time_share_treatment,
    a.n_affected_reviewed / base.n_reviewed                               AS share_of_reviewed_affected,
    base.n12 / base.n_reviewed                                            AS p12_control,
    (base.n12 - a.n12_affected + a.n_affected_reviewed * base.p12_on_time)
        / base.n_reviewed                                                 AS p12_treatment_expected,
    base.sum_score / base.n_reviewed                                      AS avg_score_control,
    (base.sum_score - a.sum_score_affected
        + a.n_affected_reviewed * base.avg_score_on_time) / base.n_reviewed AS avg_score_treatment_expected
FROM affected a CROSS JOIN base;

-- @query: counterfactual_by_buffer
SELECT
    buffer_days,
    n_late,
    n_late_recovered,
    ROUND(share_of_late_recovered, 4)                         AS share_of_late_recovered,
    ROUND(on_time_share_control, 5)                           AS on_time_share_control,
    ROUND(on_time_share_treatment, 5)                         AS on_time_share_treatment,
    ROUND(share_of_reviewed_affected, 5)                      AS share_of_reviewed_affected,
    ROUND(p12_control, 5)                                     AS p12_control,
    ROUND(p12_treatment_expected, 5)                          AS p12_treatment_expected,
    ROUND(p12_treatment_expected - p12_control, 5)            AS expected_abs_effect_p12,
    ROUND((p12_treatment_expected - p12_control) / p12_control, 4) AS expected_rel_effect_p12,
    ROUND(avg_score_treatment_expected - avg_score_control, 4) AS expected_effect_avg_score
FROM buffer_counterfactual
ORDER BY buffer_days;


-- -----------------------------------------------------------------------------
-- 3. Cost of the buffer: the promised lead time grows by B days
-- -----------------------------------------------------------------------------

-- Promised lead time = estimated delivery date - purchase date (days), all orders
-- in the window (the promise is shown to every customer at checkout).
-- @query: promised_lead_time
WITH lead AS (
    SELECT DATE_DIFF('day', o.order_purchase_timestamp::DATE,
                     o.order_estimated_delivery_date::DATE) AS promised_days,
           DATE_DIFF('day', o.order_purchase_timestamp::DATE,
                     o.order_delivered_customer_date::DATE) AS actual_days
    FROM orders o
    JOIN funnel_orders f USING (order_id)
    WHERE f.in_window
)
SELECT
    COUNT(*)                                        AS n_orders,
    QUANTILE_CONT(promised_days, 0.25)              AS promised_p25_days,
    QUANTILE_CONT(promised_days, 0.50)              AS promised_median_days,
    QUANTILE_CONT(promised_days, 0.75)              AS promised_p75_days,
    QUANTILE_CONT(actual_days, 0.50)                AS actual_median_days_delivered_orders,
    -- how many times the typical delivery fits in the typical promise (Phase 4 summary)
    ROUND(QUANTILE_CONT(promised_days, 0.50)
          / QUANTILE_CONT(actual_days, 0.50), 2)    AS promised_to_actual_median_ratio
FROM lead;

-- @query: promise_cost_by_buffer
WITH med AS (
    SELECT QUANTILE_CONT(DATE_DIFF('day', o.order_purchase_timestamp::DATE,
                                   o.order_estimated_delivery_date::DATE), 0.5) AS promised_median_days
    FROM orders o JOIN funnel_orders f USING (order_id)
    WHERE f.in_window
)
SELECT
    b.buffer_days,
    m.promised_median_days                               AS median_promise_control,
    m.promised_median_days + b.buffer_days               AS median_promise_treatment,
    ROUND(b.buffer_days / m.promised_median_days, 4)     AS relative_increase
FROM (SELECT UNNEST(RANGE(1, 8)) AS buffer_days) b
CROSS JOIN med m
ORDER BY b.buffer_days;


-- -----------------------------------------------------------------------------
-- 4. Weekly volume (to convert sample size into duration)
-- -----------------------------------------------------------------------------
-- Complete Monday-Sunday weeks from 2018-01-01 to 2018-08-19 (the last full week
-- before the 2018-08-22 data cutoff): recent, steady-state volume.

-- @setup: view_weekly_volume
CREATE OR REPLACE VIEW weekly_volume AS
SELECT
    DATE_TRUNC('week', f.order_purchase_timestamp)::DATE                   AS purchase_week,
    COUNT(*)                                                               AS n_orders,
    COUNT(DISTINCT c.customer_unique_id)                                   AS n_customers,
    COUNT(*) FILTER (WHERE f.has_delivered AND f.review_score IS NOT NULL) AS n_delivered_reviewed
FROM funnel_orders f
JOIN orders o USING (order_id)
JOIN customers c ON c.customer_id = o.customer_id
WHERE f.order_purchase_timestamp >= TIMESTAMP '2018-01-01'
  AND f.order_purchase_timestamp <  TIMESTAMP '2018-08-20'
GROUP BY 1;

-- @query: weekly_volume_summary
SELECT
    COUNT(*)                                         AS n_weeks,
    MIN(purchase_week)                               AS first_week,
    MAX(purchase_week)                               AS last_week,
    ROUND(AVG(n_orders), 1)                          AS mean_orders_per_week,
    QUANTILE_CONT(n_orders, 0.5)                     AS median_orders_per_week,
    ROUND(AVG(n_customers), 1)                       AS mean_customers_per_week,
    QUANTILE_CONT(n_customers, 0.5)                  AS median_customers_per_week,
    ROUND(AVG(n_delivered_reviewed), 1)              AS mean_delivered_reviewed_per_week,
    QUANTILE_CONT(n_delivered_reviewed, 0.5)         AS median_delivered_reviewed_per_week,
    MIN(n_delivered_reviewed)                        AS min_delivered_reviewed_per_week
FROM weekly_volume;

-- Follow-up needed after enrolment: days from purchase to the latest review answer,
-- delivered reviewed orders in the window.
-- @query: purchase_to_review_days
WITH latest AS (
    SELECT order_id, review_answer_timestamp
    FROM order_reviews
    QUALIFY ROW_NUMBER() OVER (PARTITION BY order_id
                               ORDER BY review_answer_timestamp DESC, review_id DESC) = 1
)
SELECT
    COUNT(*)                                                                         AS n_orders,
    QUANTILE_CONT(DATE_DIFF('day', f.order_purchase_timestamp, l.review_answer_timestamp), 0.5) AS median_days,
    QUANTILE_CONT(DATE_DIFF('day', f.order_purchase_timestamp, l.review_answer_timestamp), 0.9) AS p90_days,
    QUANTILE_CONT(DATE_DIFF('day', f.order_purchase_timestamp, l.review_answer_timestamp), 0.95) AS p95_days,
    CEIL(QUANTILE_CONT(DATE_DIFF('day', f.order_purchase_timestamp, l.review_answer_timestamp), 0.95) / 7)
                                                                                     AS follow_up_weeks_p95
FROM funnel_orders f
JOIN latest l USING (order_id)
WHERE f.in_window AND f.has_delivered;


-- -----------------------------------------------------------------------------
-- 5. Clustering check: orders per customer in the primary-metric population
-- -----------------------------------------------------------------------------
-- Randomisation is by customer but the metric is per order. Design effect =
-- delta-method (cluster-robust) variance of the ratio metric / naive binomial
-- variance. ~1 means an order-level z-test is adequate.
-- @setup: view_design_effect
CREATE OR REPLACE VIEW design_effect AS
WITH per_customer AS (
    SELECT
        c.customer_unique_id,
        COUNT(*)                                          AS m,
        COUNT(*) FILTER (WHERE f.review_score <= 2)       AS y
    FROM funnel_orders f
    JOIN orders o USING (order_id)
    JOIN customers c ON c.customer_id = o.customer_id
    WHERE f.in_window AND f.has_delivered AND f.review_score IS NOT NULL
    GROUP BY 1
),
agg AS (
    SELECT
        COUNT(*)              AS k_customers,
        SUM(m)                AS n_orders,
        SUM(y) / SUM(m)       AS p,
        AVG(m)                AS m_bar
    FROM per_customer
)
SELECT
    a.k_customers,
    a.n_orders,
    ROUND(a.m_bar, 4)                                                       AS orders_per_customer,
    COUNT(*) FILTER (WHERE pc.m > 1)                                        AS customers_with_2plus_orders,
    ROUND(a.p * (1 - a.p) / a.n_orders * 1e6, 4)                            AS naive_var_x1e6,
    ROUND(VAR_SAMP(pc.y - a.p * pc.m) / (a.k_customers * a.m_bar ^ 2) * 1e6, 4) AS delta_var_x1e6,
    ROUND((VAR_SAMP(pc.y - a.p * pc.m) / (a.k_customers * a.m_bar ^ 2))
          / (a.p * (1 - a.p) / a.n_orders), 4)                              AS design_effect
FROM per_customer pc CROSS JOIN agg a
GROUP BY a.k_customers, a.n_orders, a.m_bar, a.p;

-- @query: design_effect
SELECT * FROM design_effect;


-- -----------------------------------------------------------------------------
-- 6. Sample size and duration by buffer (primary metric)
-- -----------------------------------------------------------------------------

-- @query: sample_size_by_buffer
WITH z AS (
    SELECT 1.959964 AS z_alpha, 0.841621 AS z_beta
),
vol AS (
    SELECT QUANTILE_CONT(n_delivered_reviewed, 0.5) AS reviewed_per_week,
           QUANTILE_CONT(n_orders, 0.5)             AS orders_per_week
    FROM weekly_volume
),
deff AS (
    SELECT design_effect FROM design_effect
),
calc AS (
    SELECT
        c.buffer_days,
        c.p12_control                                   AS p1,
        c.p12_treatment_expected                        AS p2,
        (c.p12_control + c.p12_treatment_expected) / 2  AS pbar,
        z.z_alpha, z.z_beta
    FROM buffer_counterfactual c CROSS JOIN z
),
n AS (
    SELECT
        buffer_days, p1, p2,
        CEIL(POW(z_alpha * SQRT(2 * pbar * (1 - pbar))
                 + z_beta * SQRT(p1 * (1 - p1) + p2 * (1 - p2)), 2)
             / POW(p1 - p2, 2))                         AS n_per_group
    FROM calc
)
SELECT
    n.buffer_days,
    ROUND(n.p1, 5)                                          AS p12_control,
    ROUND(n.p2, 5)                                          AS p12_treatment_expected,
    ROUND(n.p2 - n.p1, 5)                                   AS expected_abs_effect,
    n.n_per_group                                           AS n_per_group_unadjusted,
    -- inflate by the clustering design effect (query design_effect)
    CEIL(n.n_per_group * d.design_effect)                   AS n_per_group,
    ROUND(2 * CEIL(n.n_per_group * d.design_effect) / v.reviewed_per_week, 1) AS enrolment_weeks_exact,
    CEIL(2 * CEIL(n.n_per_group * d.design_effect) / v.reviewed_per_week)    AS enrolment_weeks,
    -- orders PLACED per group during those enrolment weeks (guardrail denominator)
    CEIL(2 * CEIL(n.n_per_group * d.design_effect) / v.reviewed_per_week) * v.orders_per_week / 2
                                                            AS n_orders_placed_per_group
FROM n CROSS JOIN vol v CROSS JOIN deff d
ORDER BY n.buffer_days;

-- Power of the primary test at the planned n if the TRUE effect is only a fraction
-- of the counterfactual (upper-bound) effect. Normal approximation:
--   power = Phi( (|d| * sqrt(n) - z_a * sqrt(2 pbar (1-pbar))) / sqrt(p1(1-p1) + p2(1-p2)) )
-- with n = n_per_group / design_effect (effective n).
-- @query: power_if_effect_is_smaller
WITH z AS (SELECT 1.959964 AS z_alpha, 0.841621 AS z_beta),
deff AS (SELECT design_effect FROM design_effect),
planned AS (
    SELECT
        c.buffer_days,
        c.p12_control AS p1,
        c.p12_treatment_expected - c.p12_control AS full_effect,
        CEIL(CEIL(POW(z.z_alpha * SQRT(2 * ((c.p12_control + c.p12_treatment_expected) / 2)
                                           * (1 - (c.p12_control + c.p12_treatment_expected) / 2))
                      + z.z_beta * SQRT(c.p12_control * (1 - c.p12_control)
                                       + c.p12_treatment_expected * (1 - c.p12_treatment_expected)), 2)
                  / POW(c.p12_treatment_expected - c.p12_control, 2)) * d.design_effect) AS n_per_group
    FROM buffer_counterfactual c CROSS JOIN z CROSS JOIN deff d
),
fractions AS (SELECT UNNEST([0.25, 0.5, 0.75, 1.0]) AS fraction),
calc AS (
    SELECT
        pl.buffer_days, f.fraction, pl.n_per_group,
        pl.p1, pl.p1 + f.fraction * pl.full_effect AS p2,
        pl.n_per_group / (SELECT design_effect FROM deff) AS n_eff
    FROM planned pl CROSS JOIN fractions f
)
SELECT
    buffer_days,
    fraction                                          AS fraction_of_counterfactual_effect,
    ROUND(p2 - p1, 5)                                 AS true_abs_effect,
    n_per_group,
    ROUND(norm_cdf(
        (ABS(p2 - p1) * SQRT(n_eff)
         - 1.959964 * SQRT(2 * ((p1 + p2) / 2) * (1 - (p1 + p2) / 2)))
        / SQRT(p1 * (1 - p1) + p2 * (1 - p2))), 4)   AS power
FROM calc
ORDER BY buffer_days, fraction;


-- -----------------------------------------------------------------------------
-- 7. Guardrail baseline: cancellation rate
-- -----------------------------------------------------------------------------
-- cancellation = order_status = 'canceled', all orders placed in the window.
-- Detectable increase at 80% power for a given number of orders per group:
--   mde = (z_alpha + z_beta) * sqrt(2 * p * (1 - p) / n)
-- @query: cancellation_baseline
WITH base AS (
    SELECT COUNT(*) AS n_orders,
           COUNT(*) FILTER (WHERE order_status = 'canceled') AS n_canceled,
           AVG((order_status = 'canceled')::INT) AS p
    FROM funnel_orders
    WHERE in_window
)
SELECT
    n_orders,
    n_canceled,
    ROUND(p, 5)                     AS cancellation_rate,
    ROUND(SQRT(p * (1 - p)), 5)     AS sd_per_order
FROM base;

-- Smallest cancellation-rate increase detectable (80% power, alpha 0.05 two-sided)
-- with the orders placed per group during each buffer's enrolment period.
-- @query: cancellation_guardrail_mde_by_buffer
WITH base AS (
    SELECT AVG((order_status = 'canceled')::INT) AS p FROM funnel_orders WHERE in_window
),
vol AS (
    SELECT QUANTILE_CONT(n_delivered_reviewed, 0.5) AS reviewed_per_week,
           QUANTILE_CONT(n_orders, 0.5)             AS orders_per_week
    FROM weekly_volume
),
z AS (SELECT 1.959964 AS z_alpha, 0.841621 AS z_beta),
n AS (
    SELECT
        c.buffer_days,
        CEIL(CEIL(POW(z.z_alpha * SQRT(2 * ((c.p12_control + c.p12_treatment_expected) / 2)
                                           * (1 - (c.p12_control + c.p12_treatment_expected) / 2))
                      + z.z_beta * SQRT(c.p12_control * (1 - c.p12_control)
                                       + c.p12_treatment_expected * (1 - c.p12_treatment_expected)), 2)
                  / POW(c.p12_treatment_expected - c.p12_control, 2))
             * (SELECT design_effect FROM design_effect)) AS n_per_group
    FROM buffer_counterfactual c CROSS JOIN z
)
SELECT
    n.buffer_days,
    CEIL(2 * n.n_per_group / v.reviewed_per_week) * v.orders_per_week / 2  AS n_orders_placed_per_group,
    ROUND(b.p, 5)                                                          AS cancellation_rate,
    ROUND((z.z_alpha + z.z_beta)
          * SQRT(2 * b.p * (1 - b.p)
                 / (CEIL(2 * n.n_per_group / v.reviewed_per_week) * v.orders_per_week / 2)), 5)
                                                                           AS detectable_increase_abs
FROM n CROSS JOIN vol v CROSS JOIN base b CROSS JOIN z
ORDER BY n.buffer_days;


-- -----------------------------------------------------------------------------
-- 8. Exploratory metric: 90-day repeat purchase -- how big would the test need to be?
-- -----------------------------------------------------------------------------
-- Expected effect under the same counterfactual: first orders 1..B days late
-- move from the late repeat rate to the on-time repeat rate (02b populations).
-- n per group is in CUSTOMERS. Also shown: n for a 10% relative lift.
-- @query: repeat90_sample_size
WITH z AS (SELECT 1.959964 AS z_alpha, 0.841621 AS z_beta),
fpe AS (
    SELECT f.repeat_90, fo.has_on_time, fo.has_delivered, fo.days_late
    FROM first_purchase_experience f
    JOIN customer_cohort c USING (customer_unique_id)
    JOIN funnel_orders fo ON fo.order_id = c.first_order_id
),
rates AS (
    SELECT
        AVG(repeat_90::INT)                                       AS p_all,
        AVG(repeat_90::INT) FILTER (WHERE has_on_time)            AS p_on_time,
        AVG(repeat_90::INT) FILTER (WHERE has_delivered AND NOT has_on_time) AS p_late,
        COUNT(*)                                                  AS n_customers
    FROM fpe
),
per_buffer AS (
    SELECT
        b.buffer_days,
        COUNT(*) FILTER (WHERE f.has_delivered AND NOT f.has_on_time
                           AND f.days_late <= b.buffer_days) / ANY_VALUE(r.n_customers) AS share_affected
    FROM (SELECT UNNEST(RANGE(1, 8)) AS buffer_days) b
    CROSS JOIN fpe f CROSS JOIN rates r
    GROUP BY b.buffer_days
),
scenarios AS (
    SELECT 'buffer ' || pb.buffer_days || ' days (counterfactual)' AS scenario, pb.buffer_days AS sort_key,
           r.p_all AS p1, r.p_all + pb.share_affected * (r.p_on_time - r.p_late) AS p2
    FROM per_buffer pb CROSS JOIN rates r
    UNION ALL
    SELECT '10% relative lift', 99, r.p_all, r.p_all * 1.10 FROM rates r
)
SELECT
    scenario,
    ROUND(p1, 5)                  AS repeat90_control,
    ROUND(p2, 5)                  AS repeat90_treatment_expected,
    ROUND(p2 - p1, 6)             AS expected_abs_effect,
    CEIL(POW(z.z_alpha * SQRT(2 * ((p1 + p2) / 2) * (1 - (p1 + p2) / 2))
             + z.z_beta * SQRT(p1 * (1 - p1) + p2 * (1 - p2)), 2)
         / POW(p2 - p1, 2))       AS n_customers_per_group
FROM scenarios CROSS JOIN z
ORDER BY sort_key;
