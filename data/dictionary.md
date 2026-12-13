# Data dictionary

Source: [Brazilian E-Commerce Public Dataset by Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce)
(Kaggle `olistbr/brazilian-ecommerce`, license CC BY-NC-SA 4.0). Around 100k orders placed on
the Olist marketplace between 2016-09 and 2018-10. Customer, seller and product identifiers
are anonymized hashes.

Tables are created by `scripts/load_data.py` with explicit types. Row counts and every
quality figure quoted here come from `sql/00_data_quality.sql`
(output: [`results/00_data_quality.md`](../results/00_data_quality.md)).

## Entity-relationship overview

```
customers 1 ──── 1 orders 1 ──── 0..n order_items n ──── 1 products n ──── 0..1 category_translation
   │ customer_id        │                    │                                  (product_category_name)
   │                    │                    └── n ──── 1 sellers (seller_id)
   │                    ├── 0..n order_payments
   │                    └── 0..n order_reviews
   │
   └── customer_zip_code_prefix ···· geolocation_zip_code_prefix (n:n, not a key)
```

- `orders.customer_id` -> `customers.customer_id` is **1:1**: Olist issues a new
  `customer_id` per order. The person is `customers.customer_unique_id`
  (99,441 `customer_id` vs 96,096 `customer_unique_id`).
- `order_items`, `order_payments` and `order_reviews` all hang off `orders.order_id`.
  Joining more than one of them to `orders` at the same time multiplies rows -- aggregate
  each to order level first (this is what `sql/01_funnel.sql` does).
- All foreign keys listed below are checked by `@assert` blocks in
  `sql/00_data_quality.sql` (zero orphans).

## Tables

### `orders` -- 99,441 rows
Grain: one row per order. **PK** `order_id`. **FK** `customer_id` -> `customers`.

| Column | Type | Description / notes |
|---|---|---|
| `order_id` | VARCHAR | Order identifier. |
| `customer_id` | VARCHAR | Per-order customer key (see note on `customer_unique_id`). |
| `order_status` | VARCHAR | `delivered`, `shipped`, `canceled`, `unavailable`, `invoiced`, `processing`, `created`, `approved`. |
| `order_purchase_timestamp` | TIMESTAMP | When the order was placed. Never NULL. Funnel stage 1. |
| `order_approved_at` | TIMESTAMP | Payment approval. 160 NULLs. Funnel stage 2. |
| `order_delivered_carrier_date` | TIMESTAMP | Hand-off to the logistics carrier. 1,783 NULLs. Funnel stage 3. |
| `order_delivered_customer_date` | TIMESTAMP | Delivery to the customer. 2,965 NULLs. Funnel stage 4. |
| `order_estimated_delivery_date` | TIMESTAMP | Delivery date promised at purchase (date only, time 00:00:00). |

### `order_items` -- 112,650 rows
Grain: one row per item within an order. **PK** (`order_id`, `order_item_id`).
**FK** `order_id` -> `orders`, `product_id` -> `products`, `seller_id` -> `sellers`.
775 orders have no item rows (603 of them `unavailable`, 164 `canceled`).

| Column | Type | Description / notes |
|---|---|---|
| `order_id` | VARCHAR | Order. |
| `order_item_id` | INTEGER | Sequential item number inside the order (1, 2, ...). A quantity of 3 of the same product is 3 rows. |
| `product_id` | VARCHAR | Product. |
| `seller_id` | VARCHAR | Seller fulfilling this item. An order can have several sellers. |
| `shipping_limit_date` | TIMESTAMP | Deadline for the seller to hand the item to the carrier. |
| `price` | DECIMAL(12,2) | Item price (BRL). |
| `freight_value` | DECIMAL(12,2) | Freight allocated to the item (BRL). |

### `order_payments` -- 103,886 rows
Grain: one row per payment method used on an order. **PK** (`order_id`, `payment_sequential`).
**FK** `order_id` -> `orders`. 1 order has no payment row.

| Column | Type | Description / notes |
|---|---|---|
| `order_id` | VARCHAR | Order. |
| `payment_sequential` | INTEGER | Sequence when several methods/vouchers are combined. |
| `payment_type` | VARCHAR | `credit_card`, `boleto`, `voucher`, `debit_card`, `not_defined` (3 rows). |
| `payment_installments` | INTEGER | Number of installments (2 rows with 0). |
| `payment_value` | DECIMAL(12,2) | Amount paid with this method (BRL; 9 rows with 0). |

### `order_reviews` -- 99,224 rows
Grain: one row per (review, order). **PK** (`review_id`, `order_id`) -- `review_id` alone is
**not** unique (789 `review_id`s are attached to 2-3 orders). **FK** `order_id` -> `orders`.
547 orders have 2-3 review rows (scores disagree in 202 of them).

| Column | Type | Description / notes |
|---|---|---|
| `review_id` | VARCHAR | Review identifier. |
| `order_id` | VARCHAR | Order reviewed. |
| `review_score` | INTEGER | 1-5 satisfaction score. Never NULL. |
| `review_comment_title` | VARCHAR | Optional, mostly NULL. |
| `review_comment_message` | VARCHAR | Optional free text (58.7% NULL; may contain line breaks). |
| `review_creation_date` | TIMESTAMP | Date the satisfaction survey was sent (date only). Last value 2018-08-31. |
| `review_answer_timestamp` | TIMESTAMP | When the customer answered. Never NULL. Funnel stage 5. |

### `customers` -- 99,441 rows
Grain: one row per `customer_id` (= per order). **PK** `customer_id`.

| Column | Type | Description / notes |
|---|---|---|
| `customer_id` | VARCHAR | Per-order key, joins to `orders`. |
| `customer_unique_id` | VARCHAR | Person-level key; use it for repeat-purchase and cohort analysis. |
| `customer_zip_code_prefix` | VARCHAR | First 5 digits of the zip code (kept as text: leading zeros). |
| `customer_city` | VARCHAR | City (lower-case, unaccented). |
| `customer_state` | VARCHAR | Two-letter state code (27 values). Funnel segment. |

### `products` -- 32,951 rows
Grain: one row per product. **PK** `product_id`.
**FK** (soft) `product_category_name` -> `category_translation`.

| Column | Type | Description / notes |
|---|---|---|
| `product_id` | VARCHAR | Product. |
| `product_category_name` | VARCHAR | Category in Portuguese. 610 NULLs (1.85%). |
| `product_name_lenght` | INTEGER | Characters in the product name. Column name misspelled in the source; kept as-is. |
| `product_description_lenght` | INTEGER | Characters in the description. Misspelled in the source; kept as-is. |
| `product_photos_qty` | INTEGER | Number of photos. |
| `product_weight_g`, `product_length_cm`, `product_height_cm`, `product_width_cm` | INTEGER | Package dimensions. |

### `sellers` -- 3,095 rows
Grain: one row per seller. **PK** `seller_id`.

| Column | Type | Description / notes |
|---|---|---|
| `seller_id` | VARCHAR | Seller. |
| `seller_zip_code_prefix` | VARCHAR | Zip prefix (text). |
| `seller_city` | VARCHAR | City. |
| `seller_state` | VARCHAR | State. |

### `category_translation` -- 71 rows
Grain: one row per Portuguese category name. **PK** `product_category_name`.
2 categories used in `products` have no translation (`pc_gamer`,
`portateis_cozinha_e_preparadores_de_alimentos`); the funnel keeps their Portuguese name.

| Column | Type | Description / notes |
|---|---|---|
| `product_category_name` | VARCHAR | Portuguese name (joins to `products`). |
| `product_category_name_english` | VARCHAR | English name. |

### `geolocation` -- 1,000,163 rows
Grain: one row per observed (zip prefix, lat, lng) point -- **no primary key**; a zip prefix
has many rows. Not used in Phase 1. Joining it to customers/sellers by zip prefix without
aggregating first would multiply rows.

| Column | Type | Description / notes |
|---|---|---|
| `geolocation_zip_code_prefix` | VARCHAR | Zip prefix (text). |
| `geolocation_lat`, `geolocation_lng` | DOUBLE | Coordinates. |
| `geolocation_city`, `geolocation_state` | VARCHAR | City and state. |

## Derived objects (created by the SQL files, in run order)

| Object | Created in | Grain | Purpose |
|---|---|---|---|
| macros `wilson_low`, `wilson_high` | `sql/01_funnel.sql` | -- | 95% Wilson score interval for a proportion. |
| view `funnel_orders` | `sql/01_funnel.sql` | one row per order (all 99,441) | Strict stage flags (placed -> approved -> shipped -> delivered -> on time), `delivery_outcome`, `days_late`, latest `review_score`, primary category, customer state, `in_window`. |
| view `funnel_segment_summary` | `sql/01_funnel.sql` | one row per segment | Counts, step and cumulative conversion and Wilson CIs for `total`, `total_with_items`, `customer_state`, `category` (funnel window only). |
| view `data_cutoff` | `sql/02_cohorts.sql` | one row | `cutoff_date` (2018-08-22): last day before order capture collapses. |
| view `customer_purchase_days` | `sql/02_cohorts.sql` | one row per (`customer_unique_id`, purchase date), valid orders, all data | Purchase-day number, first purchase date, previous purchase date (window functions). |
| view `customer_cohort` | `sql/02_cohorts.sql` | one row per `customer_unique_id` with a valid order | Cohort month, first order, second purchase, 30/60/90-day eligibility and repeat flags. |
| view `first_purchase_experience` | `sql/02b_repeat_drivers.sql` | one row per 90-day-eligible customer | Attributes of the first order (delivery outcome, review, state, category, freight share quartile) and `repeat_90`. |
| view `repeat90_by_factor` | `sql/02b_repeat_drivers.sql` | one row per (factor, level) | 90-day repeat rate with Wilson CI and ratio to the overall rate. |
| macro `norm_cdf` | `sql/03a_design_inputs.sql` | -- | Standard normal CDF (Zelen & Severo approximation, error < 7.5e-8; checked by an assert). |
| view `buffer_counterfactual` | `sql/03a_design_inputs.sql` | one row per buffer B = 1..7 | Late orders recovered, on-time share and expected primary metric under a B-day promise buffer. |
| view `weekly_volume` | `sql/03a_design_inputs.sql` | one row per week, 2018-01-01 .. 2018-08-19 | Orders, customers and delivered reviewed orders per purchase week. |
| view `design_effect` | `sql/03a_design_inputs.sql` | one row | Cluster-robust vs naive variance of the primary metric (customers as clusters). |
| macro `ab_bucket` | `sql/03_ab_test.sql` | -- | Deterministic arm: md5(salt:customer_unique_id), first 8 hex digits, mod 2. |
| view `ab_orders` | `sql/03_ab_test.sql` | one row per order in the window | Arm (registered salt) and outcome flags for the A/B analysis. |
| view `ab_metrics_by_arm` | `sql/03_ab_test.sql` | one row per (metric, arm) | Primary, secondary, guardrail and exploratory metrics by arm. |
