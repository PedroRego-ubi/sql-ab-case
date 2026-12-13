-- =============================================================================
-- 02_cohorts.sql -- customer cohorts, repeat purchase and retention
-- =============================================================================
-- Run with:  python scripts/run_sql.py sql/02_cohorts.sql   (after 01_funnel.sql:
--            it reuses the wilson_low / wilson_high macros created there)
-- Output:    results/02_cohorts.md
--
-- CUSTOMER = customers.customer_unique_id. NEVER customers.customer_id.
--   In Olist, customer_id is issued per ORDER (99,441 customer_ids for 99,441
--   orders). Counting customer_id would make every customer a one-time buyer.
--   orders -> customers is joined on customer_id only to look up customer_unique_id.
--
-- VALID ORDER (the only orders used in this file)
--   orders.order_approved_at IS NOT NULL
--   AND orders.order_status NOT IN ('canceled', 'unavailable')
--   i.e. the payment went through and the order was not cancelled or reported as
--   unavailable. Delivery is NOT required: a customer who paid made a purchase
--   decision, and delivery quality is analysed as a driver in 02b.
--
-- FIRST PURCHASE
--   Computed on ALL valid orders (including 2016), so a customer who first bought
--   in 2016 is never counted as "new" in a 2017-2018 cohort. Cohorts are then
--   REPORTED only for first purchases in 2017-01-01 .. 2018-08-31.
--   cohort_month = calendar month of the first purchase date.
--
-- PURCHASE DAY / REPEAT PURCHASE
--   Valid orders are collapsed to one row per (customer, purchase date). Several
--   orders on the same calendar day are ONE purchase (a same-day burst of orders
--   is one shopping decision, not a customer coming back). A repeat purchase is a valid order on a
--   DIFFERENT calendar day after the first purchase date. Query
--   `same_day_rule_impact` reports how many customers this rule affects.
--
-- DATA CUTOFF (right-censoring)
--   The last purchase timestamp is 2018-10-17, but order capture is incomplete
--   from 2018-08-23 (00_data_quality.sql `daily_volume_tail`). Using 2018-10-17
--   would treat ~2 months with almost no orders as "observed, no repurchase" and
--   bias retention down. Cutoff rule (view data_cutoff): find the first day D on
--   or after 2018-06-01 such that D AND the 6 following days all have an order
--   volume below 60% of their trailing 28-day mean (a sustained collapse, not an
--   isolated dip such as Christmas or late May 2018); cutoff_date = D - 1 day.
--   It evaluates to 2018-08-22. (A simpler "last day >= 60% of the trailing mean"
--   rule fails: the trailing mean itself decays towards zero in Sep-Oct 2018, so a
--   single order passes the threshold.) Purchases after the cutoff are ignored.
--
-- METRICS
--   repeat_N (N = 30, 60, 90)   customer has a purchase day d with
--                               first_purchase_date < d <= first_purchase_date + N
--   eligible_N                  first_purchase_date + N <= cutoff_date
--                               (the whole N-day window is observed)
--   retention_N                 repeaters_N / eligible_N, eligible customers only;
--                               95% Wilson CI
--   retention matrix cell (cohort c, month k >= 1)
--                               share of the cohort's customers with >= 1 purchase
--                               day in calendar month c + k. Month 0 = 100% (cohort
--                               size); m0_repeat = share with a 2nd purchase day in
--                               month 0 itself. A cell is shown only if calendar
--                               month c + k ends on or before the cutoff date;
--                               otherwise it is NULL (not observable), not 0.
-- =============================================================================


-- -----------------------------------------------------------------------------
-- Data cutoff
-- -----------------------------------------------------------------------------

-- @setup: view_data_cutoff
CREATE OR REPLACE VIEW data_cutoff AS
WITH daily AS (
    SELECT order_purchase_timestamp::DATE AS purchase_date, COUNT(*) AS n_orders
    FROM orders
    GROUP BY 1
),
calendar AS (
    SELECT UNNEST(GENERATE_SERIES(
               (SELECT MIN(purchase_date) FROM daily),
               (SELECT MAX(purchase_date) FROM daily),
               INTERVAL 1 DAY))::DATE AS purchase_date
),
with_trailing AS (
    SELECT
        c.purchase_date,
        COALESCE(d.n_orders, 0) AS n_orders,
        AVG(COALESCE(d.n_orders, 0)) OVER (
            ORDER BY c.purchase_date ROWS BETWEEN 28 PRECEDING AND 1 PRECEDING
        ) AS trailing_28d_mean
    FROM calendar c
    LEFT JOIN daily d USING (purchase_date)
),
flagged AS (
    SELECT
        purchase_date,
        -- highest ratio over this day and the next 6: < 0.6 means a sustained collapse
        MAX(n_orders / trailing_28d_mean) OVER (
            ORDER BY purchase_date ROWS BETWEEN CURRENT ROW AND 6 FOLLOWING
        ) AS max_ratio_next_7_days
    FROM with_trailing
)
SELECT (MIN(purchase_date) - INTERVAL 1 DAY)::DATE AS cutoff_date
FROM flagged
WHERE purchase_date >= DATE '2018-06-01'
  AND max_ratio_next_7_days < 0.6;


-- -----------------------------------------------------------------------------
-- customer_purchase_days: one row per (customer_unique_id, purchase date), ALL data
-- -----------------------------------------------------------------------------

-- @setup: view_customer_purchase_days
CREATE OR REPLACE VIEW customer_purchase_days AS
WITH valid_orders AS (
    SELECT
        c.customer_unique_id,
        o.order_id,
        o.order_purchase_timestamp,
        o.order_purchase_timestamp::DATE AS purchase_date
    FROM orders o
    JOIN customers c USING (customer_id)
    WHERE o.order_approved_at IS NOT NULL
      AND o.order_status NOT IN ('canceled', 'unavailable')
),
days AS (
    SELECT
        customer_unique_id,
        purchase_date,
        COUNT(*)                         AS n_orders_that_day,
        -- the day's first order: used in 02b to describe the first purchase
        ARG_MIN(order_id, (order_purchase_timestamp, order_id)) AS first_order_id_that_day
    FROM valid_orders
    GROUP BY customer_unique_id, purchase_date
)
SELECT
    customer_unique_id,
    purchase_date,
    n_orders_that_day,
    first_order_id_that_day,
    MIN(purchase_date) OVER w_customer                          AS first_purchase_date,
    ROW_NUMBER() OVER (PARTITION BY customer_unique_id
                       ORDER BY purchase_date)                  AS purchase_day_number,
    LAG(purchase_date) OVER (PARTITION BY customer_unique_id
                             ORDER BY purchase_date)            AS previous_purchase_date,
    DATE_DIFF('day', MIN(purchase_date) OVER w_customer,
              purchase_date)                                    AS days_since_first_purchase,
    COUNT(*) OVER w_customer                                    AS n_purchase_days_all_data
FROM days
WINDOW w_customer AS (PARTITION BY customer_unique_id);


-- -----------------------------------------------------------------------------
-- customer_cohort: one row per customer_unique_id with a valid order
-- -----------------------------------------------------------------------------

-- @setup: view_customer_cohort
CREATE OR REPLACE VIEW customer_cohort AS
WITH cutoff AS (
    SELECT cutoff_date FROM data_cutoff
),
per_customer AS (
    SELECT
        d.customer_unique_id,
        MIN(d.first_purchase_date)                                             AS first_purchase_date,
        ANY_VALUE(d.first_order_id_that_day) FILTER (WHERE d.purchase_day_number = 1) AS first_order_id,
        ANY_VALUE(d.n_orders_that_day)       FILTER (WHERE d.purchase_day_number = 1) AS n_orders_first_day,
        MIN(d.purchase_date) FILTER (WHERE d.purchase_day_number = 2)          AS second_purchase_date,
        MAX(d.n_purchase_days_all_data)                                        AS n_purchase_days_all_data,
        SUM(d.n_orders_that_day)                                               AS n_valid_orders_all_data,
        -- repeat flags: a later purchase day within N days, never past the cutoff
        BOOL_OR(d.purchase_day_number > 1 AND d.days_since_first_purchase <= 30
                AND d.purchase_date <= cutoff.cutoff_date)          AS any_repeat_30,
        BOOL_OR(d.purchase_day_number > 1 AND d.days_since_first_purchase <= 60
                AND d.purchase_date <= cutoff.cutoff_date)          AS any_repeat_60,
        BOOL_OR(d.purchase_day_number > 1 AND d.days_since_first_purchase <= 90
                AND d.purchase_date <= cutoff.cutoff_date)          AS any_repeat_90
    FROM customer_purchase_days d
    CROSS JOIN cutoff
    GROUP BY d.customer_unique_id, cutoff.cutoff_date
)
SELECT
    p.customer_unique_id,
    p.first_purchase_date,
    DATE_TRUNC('month', p.first_purchase_date)::DATE                          AS cohort_month,
    p.first_purchase_date BETWEEN DATE '2017-01-01' AND DATE '2018-08-31'    AS in_cohort_window,
    p.first_order_id,
    p.n_orders_first_day,
    p.second_purchase_date,
    DATE_DIFF('day', p.first_purchase_date, p.second_purchase_date)           AS days_to_second_purchase,
    p.n_purchase_days_all_data,
    p.n_valid_orders_all_data,
    c.cutoff_date,
    p.first_purchase_date + INTERVAL 30 DAY <= c.cutoff_date                  AS eligible_30,
    p.first_purchase_date + INTERVAL 60 DAY <= c.cutoff_date                  AS eligible_60,
    p.first_purchase_date + INTERVAL 90 DAY <= c.cutoff_date                  AS eligible_90,
    p.any_repeat_30                                                           AS repeat_30,
    p.any_repeat_60                                                           AS repeat_60,
    p.any_repeat_90                                                           AS repeat_90
FROM per_customer p
CROSS JOIN cutoff c;

-- Guard: one row per customer_unique_id.
-- @assert: customer_cohort_one_row_per_customer
SELECT customer_unique_id, COUNT(*) AS n
FROM customer_cohort
GROUP BY customer_unique_id
HAVING COUNT(*) > 1;

-- Guard: repeat flags must be nested (30 <= 60 <= 90).
-- @assert: repeat_flags_nested
SELECT customer_unique_id
FROM customer_cohort
WHERE (repeat_30 AND NOT repeat_60) OR (repeat_60 AND NOT repeat_90);


-- -----------------------------------------------------------------------------
-- RESULT 1 -- definitions in numbers
-- -----------------------------------------------------------------------------

-- @query: data_cutoff_used
SELECT
    cutoff_date,
    (SELECT MAX(order_purchase_timestamp) FROM orders)::DATE             AS last_purchase_date_in_data,
    (SELECT COUNT(*) FROM orders
      WHERE order_purchase_timestamp::DATE > cutoff_date)                AS orders_after_cutoff,
    cutoff_date - INTERVAL 90 DAY                                        AS last_first_purchase_eligible_for_90d
FROM data_cutoff;

-- How many orders the valid-order rule keeps, and why the others are dropped.
-- @query: valid_order_rule
WITH classified AS (
    SELECT
        CASE
            WHEN order_status IN ('canceled', 'unavailable') THEN 'excluded: status ' || order_status
            WHEN order_approved_at IS NULL                   THEN 'excluded: payment not approved'
            ELSE 'valid'
        END AS order_class
    FROM orders
)
SELECT
    order_class,
    COUNT(*)                                        AS n_orders,
    ROUND(COUNT(*) / SUM(COUNT(*)) OVER (), 4)      AS share
FROM classified
GROUP BY order_class
ORDER BY n_orders DESC, order_class;

-- @query: customer_counts
SELECT
    (SELECT COUNT(DISTINCT customer_id) FROM customers)              AS distinct_customer_id,
    (SELECT COUNT(DISTINCT customer_unique_id) FROM customers)       AS distinct_customer_unique_id,
    COUNT(*)                                                         AS customers_with_valid_order,
    COUNT(*) FILTER (WHERE in_cohort_window)                         AS customers_first_purchase_in_window,
    COUNT(*) FILTER (WHERE first_purchase_date < DATE '2017-01-01')  AS customers_first_purchase_in_2016
FROM customer_cohort;

-- Customers whose first purchase was in 2016 and who bought again inside the
-- window: they would have been wrongly counted as "new" in a 2017-2018 cohort if
-- the first purchase were computed on the window only.
-- @query: first_purchase_before_window
SELECT
    COUNT(DISTINCT d.customer_unique_id) AS customers_first_in_2016_who_bought_in_window
FROM customer_purchase_days d
WHERE d.first_purchase_date < DATE '2017-01-01'
  AND d.purchase_date BETWEEN DATE '2017-01-01' AND DATE '2018-08-31';

-- Impact of "same day = same purchase": customers with >= 2 valid orders but only
-- one purchase day would be repeat buyers under an order-count definition.
-- @query: same_day_rule_impact
SELECT
    COUNT(*) FILTER (WHERE n_valid_orders_all_data >= 2)                  AS customers_with_2plus_valid_orders,
    COUNT(*) FILTER (WHERE n_purchase_days_all_data >= 2)                 AS customers_with_2plus_purchase_days,
    COUNT(*) FILTER (WHERE n_valid_orders_all_data >= 2
                       AND n_purchase_days_all_data = 1)                  AS customers_reclassified_as_one_time,
    COUNT(*) FILTER (WHERE n_orders_first_day >= 2)                       AS customers_with_2plus_orders_on_first_day
FROM customer_cohort;


-- -----------------------------------------------------------------------------
-- RESULT 2 -- retention at 30 / 60 / 90 days (cohort window, censoring applied)
-- -----------------------------------------------------------------------------

-- @query: retention_summary
WITH cohort AS (
    SELECT * FROM customer_cohort WHERE in_cohort_window
),
long AS (
    SELECT 30 AS horizon_days, COUNT(*) FILTER (WHERE eligible_30) AS n_eligible,
           COUNT(*) FILTER (WHERE eligible_30 AND repeat_30) AS n_repeat,
           MAX(first_purchase_date) FILTER (WHERE eligible_30) AS last_eligible_first_purchase
    FROM cohort
    UNION ALL
    SELECT 60, COUNT(*) FILTER (WHERE eligible_60), COUNT(*) FILTER (WHERE eligible_60 AND repeat_60),
           MAX(first_purchase_date) FILTER (WHERE eligible_60)
    FROM cohort
    UNION ALL
    SELECT 90, COUNT(*) FILTER (WHERE eligible_90), COUNT(*) FILTER (WHERE eligible_90 AND repeat_90),
           MAX(first_purchase_date) FILTER (WHERE eligible_90)
    FROM cohort
)
SELECT
    horizon_days,
    n_eligible,
    n_repeat,
    ROUND(n_repeat / n_eligible, 4)                 AS retention,
    ROUND(wilson_low (n_repeat, n_eligible), 4)     AS retention_ci_low,
    ROUND(wilson_high(n_repeat, n_eligible), 4)     AS retention_ci_high,
    last_eligible_first_purchase
FROM long
ORDER BY horizon_days;

-- Retention by cohort month. NULL = no customer of that cohort is observable for N days.
-- @query: retention_by_cohort_month
SELECT
    cohort_month,
    COUNT(*)                                                                 AS cohort_size,
    COUNT(*) FILTER (WHERE eligible_30)                                      AS eligible_30,
    ROUND(AVG(repeat_30::INT) FILTER (WHERE eligible_30), 4)                 AS retention_30,
    COUNT(*) FILTER (WHERE eligible_60)                                      AS eligible_60,
    ROUND(AVG(repeat_60::INT) FILTER (WHERE eligible_60), 4)                 AS retention_60,
    COUNT(*) FILTER (WHERE eligible_90)                                      AS eligible_90,
    ROUND(AVG(repeat_90::INT) FILTER (WHERE eligible_90), 4)                 AS retention_90
FROM customer_cohort
WHERE in_cohort_window
GROUP BY cohort_month
ORDER BY cohort_month;


-- -----------------------------------------------------------------------------
-- RESULT 3 -- monthly retention matrix, months 0..12 (values in %)
-- -----------------------------------------------------------------------------

-- @query: retention_matrix_pct
WITH cohort AS (
    SELECT customer_unique_id, cohort_month, first_purchase_date
    FROM customer_cohort
    WHERE in_cohort_window
),
cohort_size AS (
    SELECT cohort_month, COUNT(*) AS n_customers
    FROM cohort
    GROUP BY cohort_month
),
-- every purchase day after the first one, with its month offset from the cohort
activity AS (
    SELECT DISTINCT
        c.cohort_month,
        d.customer_unique_id,
        DATE_DIFF('month', c.cohort_month, DATE_TRUNC('month', d.purchase_date)) AS month_offset
    FROM cohort c
    JOIN customer_purchase_days d USING (customer_unique_id)
    WHERE d.purchase_day_number > 1
),
offsets AS (
    SELECT UNNEST(RANGE(0, 13)) AS month_offset
),
grid AS (
    SELECT
        s.cohort_month,
        s.n_customers,
        o.month_offset,
        -- observable only if the whole calendar month c + k is on or before the cutoff
        (s.cohort_month + TO_MONTHS(o.month_offset + 1) - INTERVAL 1 DAY)::DATE
            <= (SELECT cutoff_date FROM data_cutoff)                         AS is_observable
    FROM cohort_size s
    CROSS JOIN offsets o
),
cells AS (
    SELECT
        g.cohort_month,
        g.n_customers,
        g.month_offset,
        CASE WHEN g.is_observable
             THEN 100.0 * COUNT(a.customer_unique_id) / g.n_customers
        END AS pct_active
    FROM grid g
    LEFT JOIN activity a
           ON a.cohort_month = g.cohort_month AND a.month_offset = g.month_offset
    GROUP BY g.cohort_month, g.n_customers, g.month_offset, g.is_observable
)
SELECT
    cohort_month,
    n_customers                                                           AS cohort_size,
    100.0                                                                 AS m0,
    ROUND(MAX(pct_active) FILTER (WHERE month_offset = 0), 2)             AS m0_repeat,
    ROUND(MAX(pct_active) FILTER (WHERE month_offset = 1), 2)             AS m1,
    ROUND(MAX(pct_active) FILTER (WHERE month_offset = 2), 2)             AS m2,
    ROUND(MAX(pct_active) FILTER (WHERE month_offset = 3), 2)             AS m3,
    ROUND(MAX(pct_active) FILTER (WHERE month_offset = 4), 2)             AS m4,
    ROUND(MAX(pct_active) FILTER (WHERE month_offset = 5), 2)             AS m5,
    ROUND(MAX(pct_active) FILTER (WHERE month_offset = 6), 2)             AS m6,
    ROUND(MAX(pct_active) FILTER (WHERE month_offset = 7), 2)             AS m7,
    ROUND(MAX(pct_active) FILTER (WHERE month_offset = 8), 2)             AS m8,
    ROUND(MAX(pct_active) FILTER (WHERE month_offset = 9), 2)             AS m9,
    ROUND(MAX(pct_active) FILTER (WHERE month_offset = 10), 2)            AS m10,
    ROUND(MAX(pct_active) FILTER (WHERE month_offset = 11), 2)            AS m11,
    ROUND(MAX(pct_active) FILTER (WHERE month_offset = 12), 2)            AS m12
FROM cells
GROUP BY cohort_month, n_customers
ORDER BY cohort_month;


-- -----------------------------------------------------------------------------
-- RESULT 4 -- shape of repeat behaviour (descriptive)
-- -----------------------------------------------------------------------------

-- Purchase days per customer up to the cutoff (cohort window). Not censoring-
-- corrected: late cohorts had less time to come back.
-- @query: purchase_days_per_customer
WITH counted AS (
    SELECT
        c.customer_unique_id,
        COUNT(*) FILTER (WHERE d.purchase_date <= c.cutoff_date) AS n_days
    FROM customer_cohort c
    JOIN customer_purchase_days d USING (customer_unique_id)
    WHERE c.in_cohort_window
    GROUP BY c.customer_unique_id
)
SELECT
    CASE WHEN n_days >= 4 THEN '4+' ELSE n_days::VARCHAR END  AS purchase_days,
    COUNT(*)                                                 AS n_customers,
    ROUND(COUNT(*) / SUM(COUNT(*)) OVER (), 4)               AS share
FROM counted
WHERE n_days >= 1
GROUP BY 1
ORDER BY 1;

-- Days from first to second purchase, among customers whose second purchase
-- happened on or before the cutoff (cohort window).
-- @query: days_to_second_purchase
SELECT
    COUNT(*)                                               AS n_repeaters,
    QUANTILE_CONT(days_to_second_purchase, 0.25)           AS p25_days,
    QUANTILE_CONT(days_to_second_purchase, 0.50)           AS median_days,
    QUANTILE_CONT(days_to_second_purchase, 0.75)           AS p75_days,
    ROUND(AVG((days_to_second_purchase <= 30)::INT), 4)    AS share_within_30d,
    ROUND(AVG((days_to_second_purchase <= 90)::INT), 4)    AS share_within_90d
FROM customer_cohort
WHERE in_cohort_window
  AND second_purchase_date <= cutoff_date;

-- Why "~3% repeat" and 1.3% are both right: the share shrinks as each rule of
-- this file is applied. Rows are cumulative (each adds one rule to the previous).
-- @query: repeat_definition_reconciliation
WITH all_orders AS (
    SELECT c.customer_unique_id, COUNT(*) AS n_orders
    FROM orders o JOIN customers c USING (customer_id)
    GROUP BY 1
),
steps AS (
    SELECT 1 AS step, 'customers with >= 2 orders, any status, all data' AS definition,
           COUNT(*) FILTER (WHERE n_orders >= 2) AS n_repeat, COUNT(*) AS n_customers
    FROM all_orders
    UNION ALL
    SELECT 2, '+ valid orders only',
           COUNT(*) FILTER (WHERE n_valid_orders_all_data >= 2), COUNT(*)
    FROM customer_cohort
    UNION ALL
    SELECT 3, '+ same-day orders = one purchase (>= 2 purchase days)',
           COUNT(*) FILTER (WHERE n_purchase_days_all_data >= 2), COUNT(*)
    FROM customer_cohort
    UNION ALL
    SELECT 4, '+ first purchase in 2017-01..2018-08, repeat on or before cutoff',
           COUNT(*) FILTER (WHERE second_purchase_date <= cutoff_date), COUNT(*)
    FROM customer_cohort WHERE in_cohort_window
    UNION ALL
    SELECT 5, '+ repeat within 90 days, customers observable for 90 days',
           COUNT(*) FILTER (WHERE repeat_90), COUNT(*)
    FROM customer_cohort WHERE in_cohort_window AND eligible_90
)
SELECT step, definition, n_repeat, n_customers,
       ROUND(n_repeat / n_customers, 4) AS repeat_share
FROM steps
ORDER BY step;
