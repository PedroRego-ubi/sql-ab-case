#!/usr/bin/env bash
# Reproduce everything from scratch: download -> load -> data-quality checks ->
# funnel -> cohorts -> repeat drivers -> figure -> A/B design -> A/A test ->
# A/A at scale -> SIMULATED power analysis -> dashboard figures.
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

echo "== 1/12 download =="
KAGGLE="$PYTHON -m kaggle" bash scripts/download_data.sh "$RAW_DIR"

echo "== 2/12 load (fresh database) =="
rm -f "$DB" "$DB.wal"
"$PYTHON" scripts/load_data.py --raw-dir "$RAW_DIR" --db "$DB"

echo "== 3/12 data-quality checks =="
"$PYTHON" scripts/run_sql.py sql/00_data_quality.sql --db "$DB" > /dev/null

echo "== 4/12 funnel =="
"$PYTHON" scripts/run_sql.py sql/01_funnel.sql --db "$DB" > /dev/null

# 02 and 02b reuse views/macros created by 01 (and 02b uses 02): keep this order.
echo "== 5/12 cohorts =="
"$PYTHON" scripts/run_sql.py sql/02_cohorts.sql --db "$DB" > /dev/null

echo "== 6/12 repeat drivers + order value / freight baseline =="
"$PYTHON" scripts/run_sql.py sql/02b_repeat_drivers.sql --db "$DB" > /dev/null

echo "== 7/12 figure =="
"$PYTHON" scripts/plot_repeat_by_experience.py --db "$DB"

# Phase 3. 03a and 03 reuse views/macros from 01, 02 and 02b; the simulations
# reuse views from 03 (ab_orders) and 03a. Keep this order.
echo "== 8/12 A/B design inputs =="
"$PYTHON" scripts/run_sql.py sql/03a_design_inputs.sql --db "$DB" > /dev/null

echo "== 9/12 A/B pipeline, run as an A/A test on real data =="
"$PYTHON" scripts/run_sql.py sql/03_ab_test.sql --db "$DB" > /dev/null

echo "== 10/12 A/A over 1,000 salts (~1 min) =="
"$PYTHON" scripts/aa_simulation.py --db "$DB" > /dev/null

echo "== 11/12 SIMULATED power analysis (~1 min) =="
"$PYTHON" scripts/power_simulation.py --db "$DB" > /dev/null

echo "== 12/12 dashboard figures =="
"$PYTHON" scripts/plot_dashboard.py --db "$DB"

echo
echo "[run] done. Results in results/*.md and results/figures/"
