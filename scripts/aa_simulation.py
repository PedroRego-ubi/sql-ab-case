"""A/A validation at scale: re-randomise the REAL data with 1,000 different salts.

Usage:
    python scripts/aa_simulation.py [--db olist.duckdb] [--runs 1000]

What it does (plan: docs/ab_test_plan.md, section 8)
  * No treatment is applied: outcomes are the real, unchanged historical outcomes.
  * For each salt 'aa-validation/salt-0000' .. 'aa-validation/salt-0999' customers
    are assigned exactly as in sql/03_ab_test.sql (md5 of salt || ':' || customer,
    first 8 hex digits, mod 2). The salts are a fixed list, so the run is fully
    deterministic (no random seed is involved).
  * Per salt: SRM chi-square on customers, and the pre-registered primary test
    (two-proportion z-test, pooled SE) on the share of 1-2 reviews.
  * Expected: ~5% of primary tests with p < 0.05, ~0.1% SRM alarms at p < 0.001,
    and a uniform p-value histogram.

Cross-check: the registered salt is recomputed here and must match the output of
`ab_test_results` / `srm_check` in sql/03_ab_test.sql (run that file first).

Outputs: results/03b_aa_simulation.md, results/figures/aa_pvalue_histogram.png
"""

import argparse
import math
import sys
from pathlib import Path

import duckdb
import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

sys.path.insert(0, str(Path(__file__).resolve().parent))
from run_sql import parse_blocks, to_markdown  # noqa: E402

REGISTERED_SALT = "sql-ab-case/phase3/delivery-buffer/v1"
N_BINS = 20

# Reference palette (dataviz skill)
SERIES = "#257de0"
TEXT_PRIMARY = "#191919"
TEXT_SECONDARY = "#666666"
GRID = "#e6e6e6"
SURFACE = "#ffffff"

# Customer-level totals of the primary metric; one row per customer in the A/A
# population (orders in the funnel window). Built from the view in 03_ab_test.sql.
CUSTOMER_TOTALS_SQL = """
CREATE OR REPLACE TEMP TABLE aa_customers AS
SELECT
    customer_unique_id,
    COUNT(*) FILTER (WHERE in_primary_population)                  AS m,
    COUNT(*) FILTER (WHERE in_primary_population AND is_score_1_2) AS y
FROM ab_orders
GROUP BY customer_unique_id
"""

# One pass over (salt x customer); aggregated per salt and bucket.
PER_SALT_SQL = """
WITH salts AS (
    SELECT i AS run_id,
           CASE WHEN i < 0 THEN ? ELSE 'aa-validation/salt-' || LPAD(i::VARCHAR, 4, '0') END AS salt
    FROM RANGE(-1, ?) t(i)
)
SELECT
    s.run_id,
    ab_bucket(c.customer_unique_id, s.salt) AS bucket,
    COUNT(*)  AS customers,
    SUM(c.m)  AS n,
    SUM(c.y)  AS x
FROM salts s CROSS JOIN aa_customers c
GROUP BY 1, 2
ORDER BY 1, 2
"""


def norm_sf2(z: float) -> float:
    """Two-sided p-value of a standard normal statistic."""
    return math.erfc(abs(z) / math.sqrt(2))


def two_prop_test(x_c, n_c, x_t, n_t):
    """Pre-registered primary test: diff = t - c, pooled-SE z, unpooled-SE 95% CI."""
    p_c, p_t = x_c / n_c, x_t / n_t
    pooled = (x_c + x_t) / (n_c + n_t)
    se_pooled = math.sqrt(pooled * (1 - pooled) * (1 / n_c + 1 / n_t))
    se_unpooled = math.sqrt(p_c * (1 - p_c) / n_c + p_t * (1 - p_t) / n_t)
    diff = p_t - p_c
    z = diff / se_pooled
    return diff, z, norm_sf2(z), diff - 1.959964 * se_unpooled, diff + 1.959964 * se_unpooled


def srm_p(n_c, n_t):
    expected = (n_c + n_t) / 2
    chi2 = (n_c - expected) ** 2 / expected + (n_t - expected) ** 2 / expected
    return chi2, norm_sf2(math.sqrt(chi2))  # 1 df: P(chi2 > c) = 2 * (1 - Phi(sqrt(c)))


def chi2_sf_wilson_hilferty(stat: float, df: int) -> float:
    """Upper tail of chi-square via the Wilson-Hilferty normal approximation."""
    z = ((stat / df) ** (1 / 3) - (1 - 2 / (9 * df))) / math.sqrt(2 / (9 * df))
    return 0.5 * math.erfc(z / math.sqrt(2))


def wilson(x, n, z=1.959964):
    p = x / n
    centre = (p + z * z / (2 * n)) / (1 + z * z / n)
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n)
    return centre - half, centre + half


def run_named_query(con, sql_file: Path, name: str):
    for kind, block_name, sql in parse_blocks(sql_file.read_text(encoding="utf-8")):
        if kind == "query" and block_name == name:
            cur = con.execute(sql)
            cols = [d[0] for d in cur.description]
            return [dict(zip(cols, r)) for r in cur.fetchall()]
    raise KeyError(name)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--db", default="olist.duckdb")
    parser.add_argument("--runs", type=int, default=1000)
    parser.add_argument("--out", default="results/03b_aa_simulation.md", type=Path)
    parser.add_argument("--fig", default="results/figures/aa_pvalue_histogram.png", type=Path)
    args = parser.parse_args()

    con = duckdb.connect(args.db)
    con.execute(CUSTOMER_TOTALS_SQL)
    rows = con.execute(PER_SALT_SQL, [REGISTERED_SALT, args.runs]).fetchall()

    per_run = {}
    for run_id, bucket, customers, n, x in rows:
        per_run.setdefault(run_id, {})[int(bucket)] = (customers, n, x)

    results = []
    for run_id in sorted(per_run):
        (cust_c, n_c, x_c), (cust_t, n_t, x_t) = per_run[run_id][0], per_run[run_id][1]
        diff, z, p, lo, hi = two_prop_test(x_c, n_c, x_t, n_t)
        _, p_srm = srm_p(cust_c, cust_t)
        results.append({"run_id": run_id, "diff": diff, "z": z, "p": p, "p_srm": p_srm,
                        "lo": lo, "hi": hi, "n_c": n_c, "n_t": n_t, "x_c": x_c, "x_t": x_t,
                        "cust_c": cust_c, "cust_t": cust_t})

    # ---- cross-check the registered salt against sql/03_ab_test.sql ----------
    reg = results[0]
    assert reg["run_id"] == -1
    sql_res = {r["metric"]: r for r in run_named_query(con, Path("sql/03_ab_test.sql"), "ab_test_results")}
    sql_srm = {r["unit"]: r for r in run_named_query(con, Path("sql/03_ab_test.sql"), "srm_check")}
    prim = sql_res["primary: share of 1-2 reviews"]
    checks = [
        ("primary n control", reg["n_c"], prim["n_c"]),
        ("primary n treatment", reg["n_t"], prim["n_t"]),
        ("customers control", reg["cust_c"], sql_srm["customers"]["n_control"]),
        ("customers treatment", reg["cust_t"], sql_srm["customers"]["n_treatment"]),
    ]
    for label, py, sq in checks:
        if int(py) != int(sq):
            raise SystemExit(f"[aa] cross-check failed: {label} python={py} sql={sq}")
    if abs(round(reg["diff"], 5) - float(prim["diff_t_minus_c"])) > 1e-5 or \
       abs(round(reg["p"], 4) - float(prim["p_value"])) > 2e-4:
        raise SystemExit(f"[aa] cross-check failed: diff/p python={reg['diff']},{reg['p']} sql={prim}")
    print("[aa] cross-check vs sql/03_ab_test.sql: PASS")
    con.close()

    # ---- summary over the 1,000 salts --------------------------------------
    sims = results[1:]
    n_runs = len(sims)
    n_fp = sum(r["p"] < 0.05 for r in sims)
    fp_lo, fp_hi = wilson(n_fp, n_runs)
    n_srm = sum(r["p_srm"] < 0.001 for r in sims)
    n_srm_05 = sum(r["p_srm"] < 0.05 for r in sims)
    counts = [0] * N_BINS
    for r in sims:
        counts[min(int(r["p"] * N_BINS), N_BINS - 1)] += 1
    expected = n_runs / N_BINS
    chi2_unif = sum((c - expected) ** 2 / expected for c in counts)
    p_unif = chi2_sf_wilson_hilferty(chi2_unif, N_BINS - 1)
    diffs = sorted(r["diff"] for r in sims)
    mean_diff = sum(diffs) / n_runs
    sd_diff = math.sqrt(sum((d - mean_diff) ** 2 for d in diffs) / (n_runs - 1))
    mean_se = sum((r["hi"] - r["lo"]) / (2 * 1.959964) for r in sims) / n_runs
    coverage0 = sum(r["lo"] <= 0 <= r["hi"] for r in sims) / n_runs

    summary = [
        ("runs (salts)", f"{n_runs:,}"),
        ("primary tests with p < 0.05 (false positives)", f"{n_fp} ({n_fp / n_runs:.2%})"),
        ("false-positive rate, 95% Wilson CI", f"{fp_lo:.2%} - {fp_hi:.2%}"),
        ("SRM alarms at p < 0.001 (customers)", f"{n_srm} ({n_srm / n_runs:.2%})"),
        ("SRM p < 0.05 (customers), for reference", f"{n_srm_05} ({n_srm_05 / n_runs:.2%})"),
        ("p-value uniformity: chi-square, 20 bins, 19 df", f"{chi2_unif:.2f}"),
        ("uniformity p-value (Wilson-Hilferty approx.)", f"{p_unif:.4f}"),
        ("mean A/A difference (should be ~0)", f"{mean_diff:+.6f}"),
        ("SD of A/A differences across salts", f"{sd_diff:.6f}"),
        ("mean standard error reported by the test", f"{mean_se:.6f}"),
        ("share of 95% CIs containing 0", f"{coverage0:.2%}"),
    ]
    reg_rows = [
        ("registered salt", REGISTERED_SALT),
        ("difference (treatment - control)", f"{reg['diff']:+.5f}"),
        ("95% CI", f"{reg['lo']:+.5f} to {reg['hi']:+.5f}"),
        ("p-value", f"{reg['p']:.4f}"),
        ("SRM p-value (customers)", f"{reg['p_srm']:.4f}"),
    ]

    md = [
        "# Results of `scripts/aa_simulation.py`",
        "",
        "Auto-generated -- do not edit by hand.",
        "",
        "**A/A test on REAL data: no treatment was applied, outcomes are the unchanged historical",
        "outcomes.** Each run re-assigns customers with a different salt and applies the pre-registered",
        "primary test (share of 1-2 reviews among delivered orders, two-proportion z-test, alpha 0.05).",
        "",
        "## Registered salt (cross-checked against `sql/03_ab_test.sql`)",
        "",
        to_markdown(["item", "value"], reg_rows),
        "",
        "## 1,000 salts",
        "",
        to_markdown(["item", "value"], summary),
        "",
        "## p-value histogram (20 bins of width 0.05; expected 50 per bin if uniform)",
        "",
        to_markdown(["bin", "count"], [(f"{i / N_BINS:.2f}-{(i + 1) / N_BINS:.2f}", c)
                                       for i, c in enumerate(counts)]),
        "",
    ]
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text("\n".join(md), encoding="utf-8", newline="\n")
    print("\n".join(f"{k}: {v}" for k, v in summary))

    # ---- figure ------------------------------------------------------------
    fig, ax = plt.subplots(figsize=(7.2, 4.2), dpi=200)
    fig.patch.set_facecolor(SURFACE)
    ax.set_facecolor(SURFACE)
    width = 1 / N_BINS
    ax.bar([i * width for i in range(N_BINS)], counts, width=width * 0.92, align="edge",
           color=SERIES, zorder=2)
    ax.axhline(expected, color=TEXT_SECONDARY, linewidth=1, linestyle=(0, (4, 3)), zorder=3)
    ax.text(1.0, max(counts) * 1.12, f"dashed line: uniform expectation, {expected:.0f} per bin",
            ha="right", va="top", fontsize=8, color=TEXT_SECONDARY)
    ax.axvline(0.05, color=TEXT_PRIMARY, linewidth=1, zorder=3)
    ax.text(0.06, max(counts) * 1.12, f"p < 0.05: {n_fp} of {n_runs:,} ({n_fp / n_runs:.1%})",
            ha="left", va="top", fontsize=8.5, color=TEXT_PRIMARY)
    ax.set_xlim(0, 1)
    ax.set_ylim(0, max(counts) * 1.2)
    ax.set_xlabel("p-value of the primary test", fontsize=9, color=TEXT_SECONDARY)
    ax.set_ylabel("Number of salts", fontsize=9, color=TEXT_SECONDARY)
    ax.yaxis.grid(True, color=GRID, linewidth=0.8, zorder=0)
    ax.tick_params(labelsize=8, colors=TEXT_SECONDARY, length=0)
    for side in ("top", "right", "left"):
        ax.spines[side].set_visible(False)
    ax.spines["bottom"].set_color(GRID)
    ax.set_title("A/A test: p-values over 1,000 re-randomisations of real data",
                 fontsize=11, color=TEXT_PRIMARY, loc="left", pad=12)
    fig.text(0.01, 0.01,
             "REAL data, NO treatment applied (A/A). Primary metric: share of 1-2 reviews among delivered orders;\n"
             "two-proportion z-test. Source: scripts/aa_simulation.py.",
             fontsize=6.5, color=TEXT_SECONDARY, ha="left", va="bottom")
    fig.tight_layout(rect=(0, 0.07, 1, 1))
    args.fig.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(args.fig, facecolor=SURFACE, metadata={"Software": None})
    print(f"[aa] wrote {args.out.as_posix()} and {args.fig.as_posix()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
