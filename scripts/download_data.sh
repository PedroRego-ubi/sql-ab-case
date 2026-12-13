#!/usr/bin/env bash
# Download the Olist "Brazilian E-Commerce Public Dataset" from Kaggle into data/raw/.
# The dataset is public; recent Kaggle CLI versions (>= 2.x) download public datasets
# without credentials. If your CLI asks for credentials, put kaggle.json in ~/.kaggle/.
set -euo pipefail

RAW_DIR="${1:-data/raw}"
DATASET="olistbr/brazilian-ecommerce"

mkdir -p "$RAW_DIR"
if ls "$RAW_DIR"/olist_orders_dataset.csv >/dev/null 2>&1; then
  echo "[download] CSVs already present in $RAW_DIR -- skipping download."
  exit 0
fi

echo "[download] Downloading $DATASET into $RAW_DIR ..."
kaggle datasets download -d "$DATASET" -p "$RAW_DIR" --unzip
ls -1 "$RAW_DIR"
