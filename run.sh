#!/usr/bin/env bash
# Reproduce Phase 1 from scratch: download -> load -> data-quality checks -> funnel.
#
#   ./run.sh              # reuse data/raw/ CSVs if present, rebuild olist.duckdb
#   ./run.sh --redownload # also delete data/raw/ and download again from Kaggle
#
# Requirements: Python 3.10+, `pip install -r requirements.txt`.
set -euo pipefail
cd "$(dirname "$0")"

PYTHON="${PYTHON:-$(command -v python || command -v python3)}"
DB="olist.duckdb"
RAW_DIR="data/raw"
export PYTHONIOENCODING=utf-8   # DuckDB output contains Portuguese text

if [[ "${1:-}" == "--redownload" ]]; then
  echo "[run] removing $RAW_DIR"
  rm -rf "$RAW_DIR"
fi

echo "== 1/4 download =="
KAGGLE="$PYTHON -m kaggle" bash scripts/download_data.sh "$RAW_DIR"

echo "== 2/4 load (fresh database) =="
rm -f "$DB" "$DB.wal"
"$PYTHON" scripts/load_data.py --raw-dir "$RAW_DIR" --db "$DB"

echo "== 3/4 data-quality checks =="
"$PYTHON" scripts/run_sql.py sql/00_data_quality.sql --db "$DB" > /dev/null

echo "== 4/4 funnel =="
"$PYTHON" scripts/run_sql.py sql/01_funnel.sql --db "$DB" > /dev/null

echo
echo "[run] done. Results: results/00_data_quality.md, results/01_funnel.md"
