-- =============================================================================
-- 00_data_quality.sql -- data quality checks for the Olist dataset
-- =============================================================================
-- Run with:  python scripts/run_sql.py sql/00_data_quality.sql
-- Output:    results/00_data_quality.md
--
-- Block types (see scripts/run_sql.py):
--   @assert  -> must return zero rows; the pipeline FAILS otherwise. Used only for
--               properties the funnel depends on (primary keys, foreign keys).
--   @query   -> informational; anomalies are reported, never silently fixed.
--
-- Sections
--   1. Row counts
--   2. Primary-key uniqueness and referential integrity (asserts)
--   3. Nulls in key columns
--   4. Duplicates that are NOT primary-key violations (multiple reviews, etc.)
--   5. Date ranges and monthly coverage (used to choose the analysis window)
--   6. order_status distribution and status/timestamp consistency
--   7. Out-of-order timestamps
--   8. Funnel "skips" (a later stage present while an earlier one is missing)
--   9. Product / category coverage
-- =============================================================================


-- -----------------------------------------------------------------------------
-- 1. Row counts
-- -----------------------------------------------------------------------------

-- @query: row_counts
SELECT 'orders'               AS table_name, COUNT(*) AS n_rows FROM orders
UNION ALL SELECT 'order_items',          COUNT(*) FROM order_items
UNION ALL SELECT 'order_payments',       COUNT(*) FROM order_payments
UNION ALL SELECT 'order_reviews',        COUNT(*) FROM order_reviews
UNION ALL SELECT 'customers',            COUNT(*) FROM customers
UNION ALL SELECT 'products',             COUNT(*) FROM products
UNION ALL SELECT 'sellers',              COUNT(*) FROM sellers
UNION ALL SELECT 'geolocation',          COUNT(*) FROM geolocation
UNION ALL SELECT 'category_translation', COUNT(*) FROM category_translation;


-- -----------------------------------------------------------------------------
-- 2. Primary-key uniqueness and referential integrity
--    Every assert returns the offending keys; zero rows = pass.
-- -----------------------------------------------------------------------------

-- @assert: pk_orders_order_id_unique
SELECT order_id, COUNT(*) AS n FROM orders GROUP BY order_id HAVING COUNT(*) > 1;

-- @assert: pk_customers_customer_id_unique
SELECT customer_id, COUNT(*) AS n FROM customers GROUP BY customer_id HAVING COUNT(*) > 1;

-- @assert: pk_products_product_id_unique
SELECT product_id, COUNT(*) AS n FROM products GROUP BY product_id HAVING COUNT(*) > 1;

-- @assert: pk_sellers_seller_id_unique
SELECT seller_id, COUNT(*) AS n FROM sellers GROUP BY seller_id HAVING COUNT(*) > 1;

-- @assert: pk_order_items_order_id_order_item_id_unique
SELECT order_id, order_item_id, COUNT(*) AS n
FROM order_items GROUP BY order_id, order_item_id HAVING COUNT(*) > 1;

-- @assert: pk_order_payments_order_id_payment_sequential_unique
SELECT order_id, payment_sequential, COUNT(*) AS n
FROM order_payments GROUP BY order_id, payment_sequential HAVING COUNT(*) > 1;

-- review_id alone is NOT unique (see section 4); (review_id, order_id) is.
-- @assert: pk_order_reviews_review_id_order_id_unique
SELECT review_id, order_id, COUNT(*) AS n
FROM order_reviews GROUP BY review_id, order_id HAVING COUNT(*) > 1;

-- @assert: fk_orders_customer_id_exists
SELECT o.order_id FROM orders o
LEFT JOIN customers c USING (customer_id) WHERE c.customer_id IS NULL;

-- @assert: fk_order_items_order_id_exists
SELECT i.order_id FROM order_items i
LEFT JOIN orders o USING (order_id) WHERE o.order_id IS NULL;

-- @assert: fk_order_items_product_id_exists
SELECT i.product_id FROM order_items i
LEFT JOIN products p USING (product_id) WHERE p.product_id IS NULL;

-- @assert: fk_order_items_seller_id_exists
SELECT i.seller_id FROM order_items i
LEFT JOIN sellers s USING (seller_id) WHERE s.seller_id IS NULL;

-- @assert: fk_order_payments_order_id_exists
SELECT p.order_id FROM order_payments p
LEFT JOIN orders o USING (order_id) WHERE o.order_id IS NULL;

-- @assert: fk_order_reviews_order_id_exists
SELECT r.order_id FROM order_reviews r
LEFT JOIN orders o USING (order_id) WHERE o.order_id IS NULL;


-- -----------------------------------------------------------------------------
-- 3. Nulls in key columns
-- -----------------------------------------------------------------------------

-- @query: nulls_orders
SELECT
    COUNT(*)                                         AS n_orders,
    COUNT(*) - COUNT(order_id)                       AS null_order_id,
    COUNT(*) - COUNT(customer_id)                    AS null_customer_id,
    COUNT(*) - COUNT(order_status)                   AS null_order_status,
    COUNT(*) - COUNT(order_purchase_timestamp)       AS null_purchase_ts,
    COUNT(*) - COUNT(order_approved_at)              AS null_approved_at,
    COUNT(*) - COUNT(order_delivered_carrier_date)   AS null_delivered_carrier,
    COUNT(*) - COUNT(order_delivered_customer_date)  AS null_delivered_customer,
    COUNT(*) - COUNT(order_estimated_delivery_date)  AS null_estimated_delivery
FROM orders;

-- @query: nulls_other_tables
WITH checks AS (
    SELECT 'order_items'    AS table_name, 'order_id'                AS column_name, COUNT(*) - COUNT(order_id)                AS n_null, COUNT(*) AS n_rows FROM order_items
    UNION ALL SELECT 'order_items',    'product_id',              COUNT(*) - COUNT(product_id),              COUNT(*) FROM order_items
    UNION ALL SELECT 'order_items',    'seller_id',               COUNT(*) - COUNT(seller_id),               COUNT(*) FROM order_items
    UNION ALL SELECT 'order_items',    'price',                   COUNT(*) - COUNT(price),                   COUNT(*) FROM order_items
    UNION ALL SELECT 'order_payments', 'order_id',                COUNT(*) - COUNT(order_id),                COUNT(*) FROM order_payments
    UNION ALL SELECT 'order_payments', 'payment_value',           COUNT(*) - COUNT(payment_value),           COUNT(*) FROM order_payments
    UNION ALL SELECT 'order_reviews',  'review_id',               COUNT(*) - COUNT(review_id),               COUNT(*) FROM order_reviews
    UNION ALL SELECT 'order_reviews',  'order_id',                COUNT(*) - COUNT(order_id),                COUNT(*) FROM order_reviews
    UNION ALL SELECT 'order_reviews',  'review_score',            COUNT(*) - COUNT(review_score),            COUNT(*) FROM order_reviews
    UNION ALL SELECT 'order_reviews',  'review_creation_date',    COUNT(*) - COUNT(review_creation_date),    COUNT(*) FROM order_reviews
    UNION ALL SELECT 'order_reviews',  'review_answer_timestamp', COUNT(*) - COUNT(review_answer_timestamp), COUNT(*) FROM order_reviews
    UNION ALL SELECT 'order_reviews',  'review_comment_message',  COUNT(*) - COUNT(review_comment_message),  COUNT(*) FROM order_reviews
    UNION ALL SELECT 'customers',      'customer_unique_id',      COUNT(*) - COUNT(customer_unique_id),      COUNT(*) FROM customers
    UNION ALL SELECT 'customers',      'customer_state',          COUNT(*) - COUNT(customer_state),          COUNT(*) FROM customers
    UNION ALL SELECT 'products',       'product_category_name',   COUNT(*) - COUNT(product_category_name),   COUNT(*) FROM products
)
SELECT table_name, column_name, n_null, n_rows,
       ROUND(n_null / n_rows, 4) AS share_null
FROM checks
ORDER BY table_name, column_name;


-- -----------------------------------------------------------------------------
-- 4. Duplicates that are not primary-key violations
-- -----------------------------------------------------------------------------

-- Orders with more than one review row, and review_ids shared by several orders.
-- @query: reviews_duplication_summary
WITH reviews_per_order AS (
    SELECT order_id, COUNT(*) AS n_reviews
    FROM order_reviews
    GROUP BY order_id
),
orders_per_review AS (
    SELECT review_id, COUNT(DISTINCT order_id) AS n_orders
    FROM order_reviews
    GROUP BY review_id
)
SELECT
    (SELECT COUNT(*) FROM order_reviews)                           AS review_rows,
    (SELECT COUNT(*) FROM reviews_per_order)                       AS orders_with_review,
    (SELECT COUNT(*) FROM reviews_per_order WHERE n_reviews > 1)   AS orders_with_more_than_one_review,
    (SELECT MAX(n_reviews) FROM reviews_per_order)                 AS max_reviews_per_order,
    (SELECT COUNT(*) FROM orders_per_review WHERE n_orders > 1)    AS review_ids_shared_by_several_orders,
    (SELECT MAX(n_orders) FROM orders_per_review)                  AS max_orders_per_review_id;

-- When an order has several reviews, do the scores disagree?
-- @query: multi_review_orders_score_disagreement
WITH multi AS (
    SELECT order_id,
           COUNT(*)                      AS n_reviews,
           COUNT(DISTINCT review_score)  AS n_distinct_scores
    FROM order_reviews
    GROUP BY order_id
    HAVING COUNT(*) > 1
)
SELECT n_reviews,
       COUNT(*)                                   AS n_orders,
       COUNT(*) FILTER (WHERE n_distinct_scores > 1) AS n_orders_with_conflicting_scores
FROM multi
GROUP BY n_reviews
ORDER BY n_reviews;

-- customer_id is one per order; customer_unique_id identifies the person.
-- Not a defect, but it matters for any customer-level metric (Phase 2 cohorts).
-- @query: customer_id_vs_customer_unique_id
SELECT
    COUNT(DISTINCT customer_id)        AS distinct_customer_id,
    COUNT(DISTINCT customer_unique_id) AS distinct_customer_unique_id
FROM customers;


-- -----------------------------------------------------------------------------
-- 5. Date ranges and monthly coverage
-- -----------------------------------------------------------------------------

-- @query: date_ranges
SELECT 'order_purchase_timestamp' AS column_name, MIN(order_purchase_timestamp) AS min_ts, MAX(order_purchase_timestamp) AS max_ts FROM orders
UNION ALL SELECT 'order_approved_at',             MIN(order_approved_at),             MAX(order_approved_at)             FROM orders
UNION ALL SELECT 'order_delivered_carrier_date',  MIN(order_delivered_carrier_date),  MAX(order_delivered_carrier_date)  FROM orders
UNION ALL SELECT 'order_delivered_customer_date', MIN(order_delivered_customer_date), MAX(order_delivered_customer_date) FROM orders
UNION ALL SELECT 'order_estimated_delivery_date', MIN(order_estimated_delivery_date), MAX(order_estimated_delivery_date) FROM orders
UNION ALL SELECT 'review_creation_date',          MIN(review_creation_date),          MAX(review_creation_date)          FROM order_reviews
UNION ALL SELECT 'review_answer_timestamp',       MIN(review_answer_timestamp),       MAX(review_answer_timestamp)       FROM order_reviews;

-- Monthly order volume and share of orders that reached each event, by purchase month.
-- A gap or a collapse in a rate at the edges indicates incomplete months.
-- @query: monthly_coverage
WITH reviewed AS (
    SELECT DISTINCT order_id FROM order_reviews
),
orders_month AS (
    SELECT
        DATE_TRUNC('month', o.order_purchase_timestamp)::DATE AS purchase_month,
        o.order_approved_at,
        o.order_delivered_carrier_date,
        o.order_delivered_customer_date,
        r.order_id IS NOT NULL AS has_review
    FROM orders o
    LEFT JOIN reviewed r USING (order_id)
)
SELECT
    purchase_month,
    COUNT(*)                                                      AS n_orders,
    ROUND(COUNT(order_approved_at)             / COUNT(*), 4)     AS share_approved,
    ROUND(COUNT(order_delivered_carrier_date)  / COUNT(*), 4)     AS share_shipped,
    ROUND(COUNT(order_delivered_customer_date) / COUNT(*), 4)     AS share_delivered,
    ROUND(AVG(has_review::INT), 4)                                AS share_reviewed
FROM orders_month
GROUP BY purchase_month
ORDER BY purchase_month;

-- Daily order volume vs. its trailing 28-day mean. Isolated dips happen (Christmas,
-- late May 2018) but volume recovers; from 2018-08-23 on it never again reaches 60%
-- of the trailing mean, i.e. order capture is incomplete from that day. The data
-- cutoff used for cohort censoring (sql/02_cohorts.sql, view data_cutoff) is the
-- day before the first day (from 2018-06-01) that starts 7 consecutive days below
-- 60% of the trailing 28-day mean: 2018-08-22.
-- @query: daily_volume_tail
WITH daily AS (
    SELECT order_purchase_timestamp::DATE AS purchase_date, COUNT(*) AS n_orders
    FROM orders
    GROUP BY 1
),
calendar AS (
    SELECT UNNEST(GENERATE_SERIES(DATE '2017-01-01', DATE '2018-09-10', INTERVAL 1 DAY))::DATE AS purchase_date
),
filled AS (
    SELECT c.purchase_date, COALESCE(d.n_orders, 0) AS n_orders
    FROM calendar c LEFT JOIN daily d USING (purchase_date)
),
with_trailing AS (
    SELECT
        purchase_date,
        n_orders,
        AVG(n_orders) OVER (ORDER BY purchase_date
                            ROWS BETWEEN 28 PRECEDING AND 1 PRECEDING) AS trailing_28d_mean
    FROM filled
)
SELECT
    purchase_date,
    DAYNAME(purchase_date)                        AS weekday,
    n_orders,
    ROUND(trailing_28d_mean, 1)                   AS trailing_28d_mean,
    ROUND(n_orders / trailing_28d_mean, 2)        AS ratio_to_trailing_mean
FROM with_trailing
WHERE purchase_date BETWEEN DATE '2018-08-13' AND DATE '2018-09-10'
ORDER BY purchase_date;

-- Calendar months with no orders at all inside the observed range.
-- @query: months_without_orders
WITH bounds AS (
    SELECT DATE_TRUNC('month', MIN(order_purchase_timestamp)) AS first_month,
           DATE_TRUNC('month', MAX(order_purchase_timestamp)) AS last_month
    FROM orders
),
calendar AS (
    SELECT UNNEST(GENERATE_SERIES(first_month, last_month, INTERVAL 1 MONTH))::DATE AS month
    FROM bounds
),
observed AS (
    SELECT DISTINCT DATE_TRUNC('month', order_purchase_timestamp)::DATE AS month FROM orders
)
SELECT c.month AS month_without_orders
FROM calendar c
LEFT JOIN observed o USING (month)
WHERE o.month IS NULL
ORDER BY 1;


-- -----------------------------------------------------------------------------
-- 6. order_status distribution and status/timestamp consistency
-- -----------------------------------------------------------------------------

-- @query: order_status_distribution
SELECT
    order_status,
    COUNT(*)                                  AS n_orders,
    ROUND(COUNT(*) / SUM(COUNT(*)) OVER (), 4) AS share,
    COUNT(order_approved_at)                  AS with_approved_at,
    COUNT(order_delivered_carrier_date)       AS with_carrier_date,
    COUNT(order_delivered_customer_date)      AS with_customer_date
FROM orders
GROUP BY order_status
ORDER BY n_orders DESC, order_status;

-- Status that contradicts the timestamps.
-- @query: status_timestamp_inconsistencies
WITH flags AS (
    SELECT
        order_status = 'delivered' AND order_delivered_customer_date IS NULL
            AS delivered_status_without_delivery_date,
        order_status <> 'delivered' AND order_delivered_customer_date IS NOT NULL
            AS delivery_date_but_status_not_delivered,
        order_status = 'canceled' AND order_delivered_customer_date IS NOT NULL
            AS canceled_but_delivered,
        order_status = 'delivered' AND order_approved_at IS NULL
            AS delivered_status_without_approval
    FROM orders
)
SELECT
    COUNT(*) FILTER (WHERE delivered_status_without_delivery_date) AS delivered_status_without_delivery_date,
    COUNT(*) FILTER (WHERE delivery_date_but_status_not_delivered) AS delivery_date_but_status_not_delivered,
    COUNT(*) FILTER (WHERE canceled_but_delivered)                 AS canceled_but_delivered,
    COUNT(*) FILTER (WHERE delivered_status_without_approval)      AS delivered_status_without_approval
FROM flags;

-- Orders without any item / payment / review row.
-- @query: orders_missing_child_rows
WITH has_items    AS (SELECT DISTINCT order_id FROM order_items),
     has_payments AS (SELECT DISTINCT order_id FROM order_payments),
     has_reviews  AS (SELECT DISTINCT order_id FROM order_reviews)
SELECT
    o.order_status,
    COUNT(*) FILTER (WHERE i.order_id IS NULL) AS orders_without_items,
    COUNT(*) FILTER (WHERE p.order_id IS NULL) AS orders_without_payments,
    COUNT(*) FILTER (WHERE r.order_id IS NULL) AS orders_without_reviews
FROM orders o
LEFT JOIN has_items    i USING (order_id)
LEFT JOIN has_payments p USING (order_id)
LEFT JOIN has_reviews  r USING (order_id)
GROUP BY o.order_status
ORDER BY orders_without_items DESC, o.order_status;

-- Reviews exist for orders that were never delivered: the satisfaction survey is
-- not conditional on delivery. This drives the "strict funnel" rule in 01_funnel.sql.
-- @query: reviews_for_undelivered_orders
WITH reviewed AS (SELECT DISTINCT order_id FROM order_reviews)
SELECT
    o.order_delivered_customer_date IS NOT NULL AS was_delivered,
    COUNT(*)                                    AS n_orders,
    COUNT(r.order_id)                           AS n_with_review,
    ROUND(COUNT(r.order_id) / COUNT(*), 4)      AS share_with_review
FROM orders o
LEFT JOIN reviewed r USING (order_id)
GROUP BY 1
ORDER BY 1 DESC;


-- -----------------------------------------------------------------------------
-- 7. Out-of-order timestamps
--    Expected order: purchase <= approved <= carrier <= customer delivery.
--    A review answered before delivery is NOT necessarily an error (the survey can
--    be sent around the estimated delivery date), but it shows that the review
--    stage is not strictly sequential.
--    review_creation_date is a DATE (time always 00:00:00), so it is compared at
--    day grain.
-- -----------------------------------------------------------------------------

-- @query: out_of_order_timestamps
WITH first_review AS (
    SELECT order_id,
           MIN(review_creation_date)    AS first_review_creation_date,
           MIN(review_answer_timestamp) AS first_review_answer_ts
    FROM order_reviews
    GROUP BY order_id
),
o AS (
    SELECT orders.*, fr.first_review_creation_date, fr.first_review_answer_ts
    FROM orders
    LEFT JOIN first_review fr USING (order_id)
),
checks AS (
    SELECT 'approved_before_purchase'      AS check_name, COUNT(*) FILTER (WHERE order_approved_at < order_purchase_timestamp)                        AS n_orders FROM o
    UNION ALL SELECT 'carrier_before_purchase',          COUNT(*) FILTER (WHERE order_delivered_carrier_date < order_purchase_timestamp)              FROM o
    UNION ALL SELECT 'carrier_before_approved',          COUNT(*) FILTER (WHERE order_delivered_carrier_date < order_approved_at)                     FROM o
    UNION ALL SELECT 'delivered_before_purchase',        COUNT(*) FILTER (WHERE order_delivered_customer_date < order_purchase_timestamp)             FROM o
    UNION ALL SELECT 'delivered_before_approved',        COUNT(*) FILTER (WHERE order_delivered_customer_date < order_approved_at)                    FROM o
    UNION ALL SELECT 'delivered_before_carrier',         COUNT(*) FILTER (WHERE order_delivered_customer_date < order_delivered_carrier_date)         FROM o
    UNION ALL SELECT 'review_created_before_purchase_day', COUNT(*) FILTER (WHERE first_review_creation_date < DATE_TRUNC('day', order_purchase_timestamp)) FROM o
    UNION ALL SELECT 'review_answered_before_delivery',  COUNT(*) FILTER (WHERE first_review_answer_ts < order_delivered_customer_date)            FROM o
    UNION ALL SELECT 'review_answered_before_created',   (SELECT COUNT(*) FROM order_reviews WHERE review_answer_timestamp < review_creation_date)    FROM (SELECT 1)
)
SELECT check_name,
       n_orders,
       ROUND(n_orders / (SELECT COUNT(*) FROM orders), 4) AS share_of_all_orders
FROM checks
ORDER BY n_orders DESC, check_name;

-- How large are the "carrier before approved" gaps? (most common anomaly)
-- @query: carrier_before_approved_gap_distribution
WITH gaps AS (
    SELECT DATE_DIFF('hour', order_delivered_carrier_date, order_approved_at) AS hours_early
    FROM orders
    WHERE order_delivered_carrier_date < order_approved_at
)
SELECT
    COUNT(*)                                   AS n_orders,
    MIN(hours_early)                           AS min_hours,
    QUANTILE_CONT(hours_early, 0.5)            AS median_hours,
    QUANTILE_CONT(hours_early, 0.9)            AS p90_hours,
    MAX(hours_early)                           AS max_hours,
    COUNT(*) FILTER (WHERE hours_early < 24)   AS n_less_than_1_day
FROM gaps;


-- -----------------------------------------------------------------------------
-- 8. Funnel "skips": a later event is present while an earlier one is missing.
--    Under the strict funnel rule (01_funnel.sql) these orders stop at the first
--    missing event; this check quantifies how many orders that affects.
-- -----------------------------------------------------------------------------

-- @query: funnel_skips
WITH reviewed AS (
    SELECT DISTINCT order_id FROM order_reviews WHERE review_answer_timestamp IS NOT NULL
),
o AS (
    SELECT orders.*, r.order_id IS NOT NULL AS has_review
    FROM orders LEFT JOIN reviewed r USING (order_id)
)
SELECT
    COUNT(*) FILTER (WHERE order_approved_at IS NULL
                       AND (order_delivered_carrier_date IS NOT NULL OR order_delivered_customer_date IS NOT NULL))
        AS shipped_or_delivered_without_approval,
    COUNT(*) FILTER (WHERE order_delivered_carrier_date IS NULL AND order_delivered_customer_date IS NOT NULL)
        AS delivered_without_carrier_date,
    COUNT(*) FILTER (WHERE order_delivered_customer_date IS NULL AND has_review)
        AS reviewed_without_delivery
FROM o;


-- -----------------------------------------------------------------------------
-- 9. Product / category coverage
-- -----------------------------------------------------------------------------

-- @query: category_coverage
SELECT
    (SELECT COUNT(*) FROM products WHERE product_category_name IS NULL)
        AS products_without_category,
    (SELECT COUNT(DISTINCT product_category_name) FROM products)
        AS distinct_categories,
    (SELECT COUNT(DISTINCT p.product_category_name)
       FROM products p
       LEFT JOIN category_translation t USING (product_category_name)
      WHERE p.product_category_name IS NOT NULL AND t.product_category_name IS NULL)
        AS categories_missing_translation,
    (SELECT STRING_AGG(DISTINCT p.product_category_name, ', ' ORDER BY p.product_category_name)
       FROM products p
       LEFT JOIN category_translation t USING (product_category_name)
      WHERE p.product_category_name IS NOT NULL AND t.product_category_name IS NULL)
        AS untranslated_category_names,
    (SELECT COUNT(DISTINCT i.order_id)
       FROM order_items i JOIN products p USING (product_id)
      WHERE p.product_category_name IS NULL)
        AS orders_with_an_uncategorized_item;

-- How many orders span more than one product category? (drives the category rule)
-- @query: orders_by_number_of_categories
WITH order_categories AS (
    SELECT i.order_id,
           COUNT(DISTINCT COALESCE(p.product_category_name, '(unknown)')) AS n_categories,
           COUNT(*)                                                       AS n_items
    FROM order_items i
    JOIN products p USING (product_id)
    GROUP BY i.order_id
)
SELECT
    n_categories,
    COUNT(*)                                    AS n_orders,
    ROUND(COUNT(*) / SUM(COUNT(*)) OVER (), 4)  AS share_of_orders_with_items
FROM order_categories
GROUP BY n_categories
ORDER BY n_categories;

-- Payment edge cases.
-- @query: payment_edge_cases
SELECT
    COUNT(*) FILTER (WHERE payment_type = 'not_defined')   AS payment_type_not_defined,
    COUNT(*) FILTER (WHERE payment_value = 0)              AS zero_value_payments,
    COUNT(*) FILTER (WHERE payment_installments = 0)       AS zero_installments
FROM order_payments;
