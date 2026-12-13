"""Plot the 90-day repeat rate by first-purchase delivery outcome (bars + 95% CI).

Usage:
    python scripts/plot_repeat_by_experience.py [--db olist.duckdb]
        [--out results/figures/repeat90_by_delivery_outcome.png]

No number is typed in here: the script executes two named queries from
sql/02b_repeat_drivers.sql (`repeat90_by_delivery_outcome`, `baseline_repeat_90`)
and plots what they return. Run it after run_sql.py has executed 01, 02 and 02b
(they create the views these queries read).
"""

import argparse
import sys
from pathlib import Path

import duckdb
import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

sys.path.insert(0, str(Path(__file__).resolve().parent))
from run_sql import parse_blocks  # noqa: E402

SQL_FILE = Path("sql/02b_repeat_drivers.sql")

# Reference palette (dataviz skill): one series -> categorical slot 1; text inks.
SERIES = "#257de0"
TEXT_PRIMARY = "#191919"
TEXT_SECONDARY = "#666666"
GRID = "#e6e6e6"
SURFACE = "#ffffff"

LABELS = {"on_time": "On time", "late": "Late", "not_delivered": "Not delivered"}


def run_named_query(con, name: str):
    for kind, block_name, sql in parse_blocks(SQL_FILE.read_text(encoding="utf-8")):
        if kind == "query" and block_name == name:
            cur = con.execute(sql)
            cols = [d[0] for d in cur.description]
            return [dict(zip(cols, row)) for row in cur.fetchall()]
    raise KeyError(f"@query {name} not found in {SQL_FILE}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--db", default="olist.duckdb")
    parser.add_argument("--out", default="results/figures/repeat90_by_delivery_outcome.png", type=Path)
    args = parser.parse_args()

    con = duckdb.connect(args.db, read_only=True)
    rows = run_named_query(con, "repeat90_by_delivery_outcome")
    overall = run_named_query(con, "baseline_repeat_90")[0]
    cutoff = con.execute("SELECT cutoff_date FROM data_cutoff").fetchone()[0]  # view from 02_cohorts.sql
    con.close()

    pct = lambda v: 100 * float(v)  # noqa: E731
    names = [LABELS.get(r["delivery_outcome"], r["delivery_outcome"]) for r in rows]
    rates = [pct(r["repeat_rate_90"]) for r in rows]
    lows = [pct(r["ci_low"]) for r in rows]
    highs = [pct(r["ci_high"]) for r in rows]
    ns = [int(r["n_customers"]) for r in rows]
    err = [[r - lo for r, lo in zip(rates, lows)], [hi - r for r, hi in zip(rates, highs)]]

    fig, ax = plt.subplots(figsize=(7.2, 4.4), dpi=200)
    fig.patch.set_facecolor(SURFACE)
    ax.set_facecolor(SURFACE)

    x = range(len(rows))
    ax.bar(x, rates, width=0.42, color=SERIES, zorder=2)
    ax.errorbar(x, rates, yerr=err, fmt="none", ecolor=TEXT_PRIMARY,
                elinewidth=1.2, capsize=5, capthick=1.2, zorder=3)

    # overall population rate as a recessive reference line
    overall_rate = pct(overall["repeat_rate_90"])
    ax.axhline(overall_rate, color=TEXT_SECONDARY, linewidth=1, linestyle=(0, (4, 3)), zorder=1)
    # label sits in the gap between the first two bars, clear of every mark
    ax.text(0.5, overall_rate + 0.03, f"all customers {overall_rate:.2f}%",
            ha="center", va="bottom", fontsize=8, color=TEXT_SECONDARY)

    # direct labels: rate, CI and n under each category
    for i, (r, lo, hi, n) in enumerate(zip(rates, lows, highs, ns)):
        ax.text(i, hi + 0.08, f"{r:.2f}%", ha="center", va="bottom",
                fontsize=10, fontweight="bold", color=TEXT_PRIMARY)
    ax.set_xticks(list(x))
    ax.set_xticklabels([f"{nm}\n(n = {n:,})" for nm, n in zip(names, ns)],
                       fontsize=9, color=TEXT_PRIMARY)

    ax.set_ylim(0, max(highs) * 1.25)
    ax.set_ylabel("Repeat purchase within 90 days (%)", fontsize=9, color=TEXT_SECONDARY)
    ax.yaxis.grid(True, color=GRID, linewidth=0.8, zorder=0)
    ax.tick_params(axis="y", labelsize=8, colors=TEXT_SECONDARY, length=0)
    ax.tick_params(axis="x", length=0)
    for side in ("top", "right", "left"):
        ax.spines[side].set_visible(False)
    ax.spines["bottom"].set_color(GRID)

    ax.set_title("90-day repeat rate by delivery outcome of the first order",
                 fontsize=11, color=TEXT_PRIMARY, loc="left", pad=14)
    fig.text(0.01, 0.01,
             "Bars: share of customers with a repeat purchase within 90 days; whiskers: 95% Wilson CI.\n"
             f"Customers with first purchase from 2017-01, observable for 90 days before the {cutoff:%Y-%m-%d} data cutoff.\n"
             "Source: sql/02b_repeat_drivers.sql -> repeat90_by_delivery_outcome. Association, not causation.",
             fontsize=6.5, color=TEXT_SECONDARY, ha="left", va="bottom")
    fig.tight_layout(rect=(0, 0.09, 1, 1))

    args.out.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(args.out, facecolor=SURFACE, metadata={"Software": None})
    print(f"[plot] wrote {args.out.as_posix()}")


if __name__ == "__main__":
    main()
