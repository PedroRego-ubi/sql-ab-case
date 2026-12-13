-- =============================================================================
-- 03_ab_test.sql -- analysis pipeline for the delivery-promise buffer experiment
-- =============================================================================
-- Pre-registered plan: docs/ab_test_plan.md (commit 9a16e6f, written BEFORE this file).
-- Run with:  python scripts/run_sql.py sql/03_ab_test.sql
--            (after 01, 02 and 03a: uses funnel_orders, customer_cohort and the
--             norm_cdf / wilson_* macros)
-- Output:    results/03_ab_test.md
--
-- !! THIS RUN IS AN A/A TEST ON REAL HISTORICAL DATA !!
--   No customer in the data ever saw a different promise. The pipeline assigns
--   arms with the registered salt and compares outcomes that were NOT changed.
--   Any difference below is noise by construction. Expected: no SRM, no
--   significant difference. This validates the pipeline, not the intervention.
--
-- ASSIGNMENT (plan, section 3)
--   bucket = int(first 8 hex digits of md5(salt || ':' || customer_unique_id), 16) mod 2
--   0 -> control, 1 -> treatment; salt = 'sql-ab-case/phase3/delivery-buffer/v1'.
--   scripts/aa_simulation.py and scripts/power_simulation.py reproduce this exactly.
--
-- EXPERIMENT POPULATION FOR THE A/A
--   Orders purchased in the funnel window 2017-01-01 .. 2018-08-31 (all treated as
--   if enrolled). Primary-metric population: delivered orders with a review.
--
-- TESTS (plan, section 6)
--   SRM            chi-square goodness of fit vs 50/50 on customers (1 df);
--                  p = 2 * (1 - Phi(sqrt(chi2))); invalid if p < 0.001
--   proportions    diff = treatment - control; z with pooled SE; 95% CI with
--                  unpooled SE; p = 2 * (1 - Phi(|z|))
--   mean score     Welch z: diff / sqrt(s1^2/n1 + s2^2/n2)
--   primary, cluster-robust SE: delta method per arm on customer totals
-- =============================================================================


-- -----------------------------------------------------------------------------
-- Assignment
-- -----------------------------------------------------------------------------

-- @setup: macro_ab_bucket
CREATE OR REPLACE MACRO ab_bucket(customer_key, salt) AS (
    ('0x' || SUBSTR(MD5(salt || ':' || customer_key), 1, 8))::UBIGINT % 2
);

-- @setup: view_ab_orders
CREATE OR REPLACE VIEW ab_orders AS
WITH params AS (
    SELECT 'sql-ab-case/phase3/delivery-buffer/v1' AS salt
)
SELECT
    f.order_id,
    c.customer_unique_id,
    CASE ab_bucket(c.customer_unique_id, params.salt)
        WHEN 0 THEN 'control' ELSE 'treatment' END                AS arm,
    f.has_delivered,
    f.has_on_time,
    f.review_score,
    f.has_delivered AND f.review_score IS NOT NULL                AS in_primary_population,
    f.review_score <= 2                                           AS is_score_1_2,
    f.order_status = 'canceled'                                   AS is_canceled
FROM funnel_orders f
JOIN orders o USING (order_id)
JOIN customers c ON c.customer_id = o.customer_id
CROSS JOIN params
WHERE f.in_window;

-- Guard: one arm per customer (assignment is at customer level).
-- @assert: one_arm_per_customer
SELECT customer_unique_id
FROM ab_orders
GROUP BY customer_unique_id
HAVING COUNT(DISTINCT arm) > 1;


-- -----------------------------------------------------------------------------
-- 1. Sample-ratio mismatch
-- -----------------------------------------------------------------------------

-- @query: srm_check
WITH units AS (
    SELECT 'customers' AS unit, arm, COUNT(DISTINCT customer_unique_id) AS n FROM ab_orders GROUP BY arm
    UNION ALL
    SELECT 'orders', arm, COUNT(*) FROM ab_orders GROUP BY arm
    UNION ALL
    SELECT 'delivered reviewed orders', arm, COUNT(*) FROM ab_orders WHERE in_primary_population GROUP BY arm
),
wide AS (
    SELECT unit,
           SUM(n) FILTER (WHERE arm = 'control')   AS n_control,
           SUM(n) FILTER (WHERE arm = 'treatment') AS n_treatment
    FROM units GROUP BY unit
),
chi AS (
    SELECT *,
           (n_control + n_treatment) / 2.0 AS expected,
           POW(n_control - (n_control + n_treatment) / 2.0, 2) / ((n_control + n_treatment) / 2.0)
         + POW(n_treatment - (n_control + n_treatment) / 2.0, 2) / ((n_control + n_treatment) / 2.0) AS chi2
    FROM wide
)
SELECT
    unit,
    n_control,
    n_treatment,
    ROUND(n_treatment / (n_control + n_treatment), 5)    AS share_treatment,
    ROUND(chi2, 4)                                        AS chi2,
    ROUND(2 * (1 - norm_cdf(SQRT(chi2))), 4)              AS p_value,
    CASE WHEN unit <> 'customers' THEN 'informational'
         WHEN 2 * (1 - norm_cdf(SQRT(chi2))) < 0.001 THEN 'SRM -> STOP'
         ELSE 'no SRM' END                                AS verdict
FROM chi
ORDER BY CASE unit WHEN 'customers' THEN 1 WHEN 'orders' THEN 2 ELSE 3 END;


-- -----------------------------------------------------------------------------
-- 2. Metrics by arm
-- -----------------------------------------------------------------------------

-- @setup: view_ab_metrics_by_arm
CREATE OR REPLACE VIEW ab_metrics_by_arm AS
WITH repeat_pop AS (
    SELECT cc.customer_unique_id, cc.repeat_90,
           CASE ab_bucket(cc.customer_unique_id, 'sql-ab-case/phase3/delivery-buffer/v1')
               WHEN 0 THEN 'control' ELSE 'treatment' END AS arm
    FROM customer_cohort cc
    WHERE cc.in_cohort_window AND cc.eligible_90
)
SELECT 'primary: share of 1-2 reviews' AS metric, 'proportion' AS kind, arm,
       COUNT(*) AS n, COUNT(*) FILTER (WHERE is_score_1_2) AS x,
       AVG(is_score_1_2::INT) AS value, NULL::DOUBLE AS sd
FROM ab_orders WHERE in_primary_population GROUP BY arm
UNION ALL
SELECT 'secondary: average review score', 'mean', arm,
       COUNT(*), NULL, AVG(review_score), STDDEV_SAMP(review_score)
FROM ab_orders WHERE in_primary_population GROUP BY arm
UNION ALL
SELECT 'secondary: on-time share of delivered', 'proportion', arm,
       COUNT(*), COUNT(*) FILTER (WHERE has_on_time), AVG(has_on_time::INT), NULL
FROM ab_orders WHERE has_delivered GROUP BY arm
UNION ALL
SELECT 'guardrail: cancellation rate', 'proportion', arm,
       COUNT(*), COUNT(*) FILTER (WHERE is_canceled), AVG(is_canceled::INT), NULL
FROM ab_orders GROUP BY arm
UNION ALL
SELECT 'exploratory: 90-day repeat (customers)', 'proportion', arm,
       COUNT(*), COUNT(*) FILTER (WHERE repeat_90), AVG(repeat_90::INT), NULL
FROM repeat_pop GROUP BY arm;

-- @query: metrics_by_arm
SELECT metric, arm, n, x, ROUND(value, 5) AS value, ROUND(sd, 4) AS sd
FROM ab_metrics_by_arm
ORDER BY metric, arm;


-- -----------------------------------------------------------------------------
-- 3. Differences, 95% CIs and p-values (treatment - control)
-- -----------------------------------------------------------------------------

-- @query: ab_test_results
WITH w AS (
    SELECT
        metric, ANY_VALUE(kind) AS kind,
        MAX(n)     FILTER (WHERE arm = 'control')   AS n_c,
        MAX(x)     FILTER (WHERE arm = 'control')   AS x_c,
        MAX(value) FILTER (WHERE arm = 'control')   AS v_c,
        MAX(sd)    FILTER (WHERE arm = 'control')   AS sd_c,
        MAX(n)     FILTER (WHERE arm = 'treatment') AS n_t,
        MAX(x)     FILTER (WHERE arm = 'treatment') AS x_t,
        MAX(value) FILTER (WHERE arm = 'treatment') AS v_t,
        MAX(sd)    FILTER (WHERE arm = 'treatment') AS sd_t
    FROM ab_metrics_by_arm
    GROUP BY metric
),
se AS (
    SELECT *,
        v_t - v_c AS diff,
        CASE kind
            WHEN 'proportion' THEN SQRT(v_c * (1 - v_c) / n_c + v_t * (1 - v_t) / n_t)
            ELSE SQRT(sd_c ^ 2 / n_c + sd_t ^ 2 / n_t)
        END AS se_unpooled,
        CASE kind
            WHEN 'proportion' THEN SQRT(((x_c + x_t) / (n_c + n_t)) * (1 - (x_c + x_t) / (n_c + n_t))
                                        * (1 / n_c + 1 / n_t))
            ELSE SQRT(sd_c ^ 2 / n_c + sd_t ^ 2 / n_t)
        END AS se_test
    FROM w
)
SELECT
    metric,
    n_c, ROUND(v_c, 5)                                    AS control,
    n_t, ROUND(v_t, 5)                                    AS treatment,
    ROUND(diff, 5)                                        AS diff_t_minus_c,
    ROUND(diff - 1.959964 * se_unpooled, 5)               AS ci95_low,
    ROUND(diff + 1.959964 * se_unpooled, 5)               AS ci95_high,
    ROUND(diff / se_test, 3)                              AS z,
    ROUND(2 * (1 - norm_cdf(ABS(diff / se_test))), 4)     AS p_value,
    CASE WHEN 2 * (1 - norm_cdf(ABS(diff / se_test))) < 0.05
         THEN 'significant' ELSE 'not significant' END    AS at_alpha_0_05
FROM se
ORDER BY CASE WHEN metric LIKE 'primary%' THEN 1 WHEN metric LIKE 'secondary%' THEN 2
              WHEN metric LIKE 'guardrail%' THEN 3 ELSE 4 END, metric;

-- Sensitivity: cluster-robust (delta-method) SE of the primary difference.
-- Per arm: Var(p) ~= Var_i(y_i - p * m_i) / (K * m_bar^2) over customers i.
-- @query: primary_cluster_robust_se
WITH per_customer AS (
    SELECT arm, customer_unique_id,
           COUNT(*) AS m, COUNT(*) FILTER (WHERE is_score_1_2) AS y
    FROM ab_orders WHERE in_primary_population
    GROUP BY arm, customer_unique_id
),
arm_p AS (
    SELECT arm, SUM(y) / SUM(m) AS p, COUNT(*) AS k, AVG(m) AS m_bar, SUM(m) AS n
    FROM per_customer GROUP BY arm
),
arm_var AS (
    SELECT a.arm, a.p, a.n, a.k,
           VAR_SAMP(pc.y - a.p * pc.m) / (a.k * a.m_bar ^ 2) AS var_delta,
           a.p * (1 - a.p) / a.n                              AS var_naive
    FROM per_customer pc JOIN arm_p a USING (arm)
    GROUP BY a.arm, a.p, a.n, a.k, a.m_bar
),
d AS (
    SELECT
        MAX(p) FILTER (WHERE arm = 'treatment') - MAX(p) FILTER (WHERE arm = 'control') AS diff,
        SQRT(SUM(var_delta)) AS se_cluster,
        SQRT(SUM(var_naive)) AS se_naive
    FROM arm_var
)
SELECT
    ROUND(diff, 5)                                       AS diff_t_minus_c,
    ROUND(se_naive, 6)                                   AS se_naive_unpooled,
    ROUND(se_cluster, 6)                                 AS se_cluster_robust,
    ROUND(se_cluster / se_naive, 4)                      AS se_ratio,
    ROUND(diff - 1.959964 * se_cluster, 5)               AS ci95_low_cluster,
    ROUND(diff + 1.959964 * se_cluster, 5)               AS ci95_high_cluster,
    ROUND(2 * (1 - norm_cdf(ABS(diff / se_cluster))), 4) AS p_value_cluster
FROM d;
