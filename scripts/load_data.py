"""Load the raw Olist CSVs into a local DuckDB database with explicit types.

Usage:
    python scripts/load_data.py [--raw-dir data/raw] [--db olist.duckdb]

Every table is rebuilt from scratch (CREATE OR REPLACE), so the script is idempotent.
Column names are kept exactly as in the source CSVs (including the source typos
`product_name_lenght` / `product_description_lenght`) so that they match the
Kaggle documentation. Python is used only for loading; all analysis lives in sql/.
"""

import argparse
from pathlib import Path

import duckdb

# table name -> (csv file, ordered {column: DuckDB type})
# Zip-code prefixes are VARCHAR on purpose: they have meaningful leading zeros.
TABLES = {
    "customers": ("olist_customers_dataset.csv", {
        "customer_id": "VARCHAR",
        "customer_unique_id": "VARCHAR",
        "customer_zip_code_prefix": "VARCHAR",
        "customer_city": "VARCHAR",
        "customer_state": "VARCHAR",
    }),
    "geolocation": ("olist_geolocation_dataset.csv", {
        "geolocation_zip_code_prefix": "VARCHAR",
        "geolocation_lat": "DOUBLE",
        "geolocation_lng": "DOUBLE",
        "geolocation_city": "VARCHAR",
        "geolocation_state": "VARCHAR",
    }),
    "orders": ("olist_orders_dataset.csv", {
        "order_id": "VARCHAR",
        "customer_id": "VARCHAR",
        "order_status": "VARCHAR",
        "order_purchase_timestamp": "TIMESTAMP",
        "order_approved_at": "TIMESTAMP",
        "order_delivered_carrier_date": "TIMESTAMP",
        "order_delivered_customer_date": "TIMESTAMP",
        "order_estimated_delivery_date": "TIMESTAMP",
    }),
    "order_items": ("olist_order_items_dataset.csv", {
        "order_id": "VARCHAR",
        "order_item_id": "INTEGER",
        "product_id": "VARCHAR",
        "seller_id": "VARCHAR",
        "shipping_limit_date": "TIMESTAMP",
        "price": "DECIMAL(12,2)",
        "freight_value": "DECIMAL(12,2)",
    }),
    "order_payments": ("olist_order_payments_dataset.csv", {
        "order_id": "VARCHAR",
        "payment_sequential": "INTEGER",
        "payment_type": "VARCHAR",
        "payment_installments": "INTEGER",
        "payment_value": "DECIMAL(12,2)",
    }),
    "order_reviews": ("olist_order_reviews_dataset.csv", {
        "review_id": "VARCHAR",
        "order_id": "VARCHAR",
        "review_score": "INTEGER",
        "review_comment_title": "VARCHAR",
        "review_comment_message": "VARCHAR",
        "review_creation_date": "TIMESTAMP",
        "review_answer_timestamp": "TIMESTAMP",
    }),
    "products": ("olist_products_dataset.csv", {
        "product_id": "VARCHAR",
        "product_category_name": "VARCHAR",
        "product_name_lenght": "INTEGER",
        "product_description_lenght": "INTEGER",
        "product_photos_qty": "INTEGER",
        "product_weight_g": "INTEGER",
        "product_length_cm": "INTEGER",
        "product_height_cm": "INTEGER",
        "product_width_cm": "INTEGER",
    }),
    "sellers": ("olist_sellers_dataset.csv", {
        "seller_id": "VARCHAR",
        "seller_zip_code_prefix": "VARCHAR",
        "seller_city": "VARCHAR",
        "seller_state": "VARCHAR",
    }),
    "category_translation": ("product_category_name_translation.csv", {
        "product_category_name": "VARCHAR",
        "product_category_name_english": "VARCHAR",
    }),
}


def sql_struct(columns: dict) -> str:
    """Render a Python dict as a DuckDB struct literal for read_csv(columns=...)."""
    return "{" + ", ".join(f"'{name}': '{dtype}'" for name, dtype in columns.items()) + "}"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--raw-dir", default="data/raw", type=Path)
    parser.add_argument("--db", default="olist.duckdb", type=Path)
    args = parser.parse_args()

    con = duckdb.connect(str(args.db))
    for table, (filename, columns) in TABLES.items():
        path = args.raw_dir / filename
        if not path.exists():
            raise FileNotFoundError(f"{path} not found -- run scripts/download_data.sh first")

        # header=true + explicit columns: DuckDB fails loudly if a value cannot be cast,
        # instead of silently falling back to VARCHAR.
        con.execute(f"""
            CREATE OR REPLACE TABLE {table} AS
            SELECT * FROM read_csv(
                '{path.as_posix()}',
                header = true,
                delim = ',',
                quote = '"',
                escape = '"',
                columns = {sql_struct(columns)},
                timestampformat = '%Y-%m-%d %H:%M:%S'
            )
        """)
        n_rows = con.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]
        print(f"[load] {table:<22} {n_rows:>9,} rows  <- {filename}")

    con.close()


if __name__ == "__main__":
    main()
