"""Draw the two dashboard figures from named queries in sql/01_funnel.sql.

Usage:
    python scripts/plot_dashboard.py [--db olist.duckdb] [--outdir results/figures]

No number is typed in here: the script executes `review_by_days_late`,
`funnel_by_state` and `funnel_total` from sql/01_funnel.sql and plots what they
return. Run it after run_sql.py has executed 01 (it creates the views they read).

Figures:
  dashboard_bad_reviews_by_delay.png  % of 1-2 reviews by delivery delay, 95% Wilson CI
  dashboard_on_time_by_state.png      cumulative on-time rate by customer state, 95% Wilson CI,
                                      RJ and the Northeast highlighted, total as a reference line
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

SQL_FILE = Path("sql/01_funnel.sql")

# Reference palette (dataviz skill): highlight = categorical slot 1; context = neutral gray.
SERIES = "#257de0"
CONTEXT = "#b8b8b8"
TEXT_PRIMARY = "#191919"
TEXT_SECONDARY = "#666666"
GRID = "#e6e6e6"
SURFACE = "#ffffff"

# Northeast region (IBGE): the nine states highlighted together with RJ
NORTHEAST = {"MA", "PI", "CE", "RN", "PB", "PE", "AL", "SE", "BA"}
HIGHLIGHT = NORTHEAST | {"RJ"}

DELAY_LABELS = {
    "1 on time (<= 0 days)": "On time",
    "2 late 1-3 days": "Late\n1-3 days",
    "3 late 4-7 days": "Late\n4-7 days",
    "4 late 8+ days": "Late\n8+ days",
    "5 not delivered": "Not\ndelivered",
}


def run_named_query(con, name: str):
    for kind, block_name, sql in parse_blocks(SQL_FILE.read_text(encoding="utf-8")):
        if kind == "query" and block_name == name:
            cur = con.execute(sql)
            cols = [d[0] for d in cur.description]
            return [dict(zip(cols, row)) for row in cur.fetchall()]
    raise KeyError(f"@query {name} not found in {SQL_FILE}")


def style_axes(ax, grid_axis):
    ax.set_facecolor(SURFACE)
    getattr(ax, f"{grid_axis}axis").grid(True, color=GRID, linewidth=0.8, zorder=0)
    ax.tick_params(labelsize=8, colors=TEXT_SECONDARY, length=0)
    for side in ("top", "right", "left", "bottom"):
        ax.spines[side].set_visible(False)


def plot_bad_reviews(rows, out: Path):
    pct = lambda v: 100 * float(v)  # noqa: E731
    names = [DELAY_LABELS[r["delay_bucket"]] for r in rows]
    vals = [pct(r["share_score_1_2"]) for r in rows]
    lows = [pct(r["share_1_2_ci_low"]) for r in rows]
    highs = [pct(r["share_1_2_ci_high"]) for r in rows]
    ns = [int(r["n_reviewed"]) for r in rows]
    err = [[v - lo for v, lo in zip(vals, lows)], [hi - v for v, hi in zip(vals, highs)]]

    fig, ax = plt.subplots(figsize=(7.2, 4.2), dpi=200)
    fig.patch.set_facecolor(SURFACE)
    style_axes(ax, "y")
    x = range(len(rows))
    ax.bar(x, vals, width=0.55, color=SERIES, zorder=2)
    ax.errorbar(x, vals, yerr=err, fmt="none", ecolor=TEXT_PRIMARY,
                elinewidth=1.1, capsize=4, capthick=1.1, zorder=3)
    for i, (v, hi) in enumerate(zip(vals, highs)):
        ax.text(i, hi + 1.5, f"{v:.2f}%", ha="center", va="bottom",
                fontsize=10, fontweight="bold", color=TEXT_PRIMARY)
    ax.set_xticks(list(x))
    ax.set_xticklabels([f"{nm}\n(n = {n:,})" for nm, n in zip(names, ns)],
                       fontsize=8.5, color=TEXT_PRIMARY)
    ax.set_ylim(0, 100)
    ax.set_ylabel("Reviews with score 1-2 (%)", fontsize=9, color=TEXT_SECONDARY)
    ax.set_title("Share of 1-2 star reviews by delivery delay",
                 fontsize=11, color=TEXT_PRIMARY, loc="left", pad=12)
    fig.text(0.01, 0.01,
             "Orders purchased 2017-01..2018-08 with a review (latest review per order); whiskers: 95% Wilson CI.\n"
             "Delay = delivered date - promised date. Source: sql/01_funnel.sql -> review_by_days_late.",
             fontsize=6.5, color=TEXT_SECONDARY, ha="left", va="bottom")
    fig.tight_layout(rect=(0, 0.07, 1, 1))
    fig.savefig(out, facecolor=SURFACE, metadata={"Software": None})


def plot_on_time_by_state(rows, total, out: Path):
    pct = lambda v: 100 * float(v)  # noqa: E731
    # sort ascending so the worst state is at the bottom; ties broken by state code
    rows = sorted(rows, key=lambda r: (float(r["cum_on_time"]), r["customer_state"]))
    states = [r["customer_state"] for r in rows]
    vals = [pct(r["cum_on_time"]) for r in rows]
    lows = [pct(r["cum_on_time_ci_low"]) for r in rows]
    highs = [pct(r["cum_on_time_ci_high"]) for r in rows]
    colors = [SERIES if s in HIGHLIGHT else CONTEXT for s in states]
    err = [[v - lo for v, lo in zip(vals, lows)], [hi - v for v, hi in zip(vals, highs)]]

    fig, ax = plt.subplots(figsize=(7.2, 7.6), dpi=200)
    fig.patch.set_facecolor(SURFACE)
    style_axes(ax, "x")
    y = range(len(rows))
    ax.barh(y, vals, height=0.68, color=colors, zorder=2)
    ax.errorbar(vals, y, xerr=err, fmt="none", ecolor=TEXT_PRIMARY,
                elinewidth=0.8, capsize=2, capthick=0.8, zorder=3)
    ax.set_yticks(list(y))
    ax.set_yticklabels(states, fontsize=8)
    for lbl, s in zip(ax.get_yticklabels(), states):
        lbl.set_color(TEXT_PRIMARY if s in HIGHLIGHT else TEXT_SECONDARY)
        if s in HIGHLIGHT:
            lbl.set_fontweight("bold")

    total_pct = pct(total)
    ax.axvline(total_pct, color=TEXT_PRIMARY, linewidth=1, linestyle=(0, (4, 3)), zorder=4)
    # label left of the line, in the empty band above the top bar
    ax.text(total_pct - 0.6, len(rows) - 0.25, f"all states {total_pct:.2f}%", ha="right", va="bottom",
            fontsize=8, color=TEXT_PRIMARY)
    ax.set_xlim(50, 100)
    ax.set_ylim(-0.7, len(rows) + 0.6)
    ax.set_xlabel("Orders delivered on time, cumulative (% of orders placed)",
                  fontsize=9, color=TEXT_SECONDARY)

    # legend for the two colours (identity is also carried by bold state labels)
    handles = [plt.Rectangle((0, 0), 1, 1, color=SERIES), plt.Rectangle((0, 0), 1, 1, color=CONTEXT)]
    ax.legend(handles, ["RJ + Northeast", "Other states"], loc="lower right", frameon=False,
              fontsize=8, labelcolor=TEXT_PRIMARY)
    ax.set_title("On-time delivery by customer state",
                 fontsize=11, color=TEXT_PRIMARY, loc="left", pad=12)
    fig.text(0.01, 0.01,
             "Orders purchased 2017-01..2018-08; whiskers: 95% Wilson CI (wide for small states such as RR, AP, AC).\n"
             "Northeast = MA, PI, CE, RN, PB, PE, AL, SE, BA. Source: sql/01_funnel.sql -> funnel_by_state, funnel_total.",
             fontsize=6.5, color=TEXT_SECONDARY, ha="left", va="bottom")
    fig.tight_layout(rect=(0, 0.04, 1, 1))
    fig.savefig(out, facecolor=SURFACE, metadata={"Software": None})


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--db", default="olist.duckdb")
    parser.add_argument("--outdir", default="results/figures", type=Path)
    args = parser.parse_args()

    con = duckdb.connect(args.db, read_only=True)
    delays = run_named_query(con, "review_by_days_late")
    states = run_named_query(con, "funnel_by_state")
    total = next(r for r in run_named_query(con, "funnel_total")
                 if r["stage"] == "delivered_on_time")["cumulative_conversion"]
    con.close()

    args.outdir.mkdir(parents=True, exist_ok=True)
    a = args.outdir / "dashboard_bad_reviews_by_delay.png"
    b = args.outdir / "dashboard_on_time_by_state.png"
    plot_bad_reviews(delays, a)
    plot_on_time_by_state(states, total, b)
    print(f"[plot] wrote {a.as_posix()} and {b.as_posix()}")


if __name__ == "__main__":
    main()
