#!/usr/bin/env bash
# Download the Olist "Brazilian E-Commerce Public Dataset" from Kaggle into data/raw/.
# The dataset is public; recent Kaggle CLI versions (>= 2.x) download public datasets
# without credentials. If yours asks for them, run `kaggle auth login` or set
# KAGGLE_API_TOKEN (see https://www.kaggle.com/settings/api).
# Override the CLI command with KAGGLE="python -m kaggle" if `kaggle` is not on PATH.
set -euo pipefail

RAW_DIR="${1:-data/raw}"
DATASET="olistbr/brazilian-ecommerce"

mkdir -p "$RAW_DIR"
if ls "$RAW_DIR"/olist_orders_dataset.csv >/dev/null 2>&1; then
  echo "[download] CSVs already present in $RAW_DIR -- skipping download."
  exit 0
fi

echo "[download] Downloading $DATASET into $RAW_DIR ..."
${KAGGLE:-kaggle} datasets download -d "$DATASET" -p "$RAW_DIR" --unzip
ls -1 "$RAW_DIR"
