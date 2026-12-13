"""SIMULATED power analysis: inject the hypothesised effect into real data and test it.

Usage:
    python scripts/power_simulation.py [--db olist.duckdb] [--runs 1000] [--seed 20261213]

!! EVERY EFFECT PRODUCED BY THIS SCRIPT IS SIMULATED. !!
No customer ever saw a different delivery promise. The "treatment effect" below is
created by this script, so it says nothing about the real intervention. Its only
purpose is to check that the pre-registered design (docs/ab_test_plan.md) and its
test behave as planned: empirical power, bias and 95% CI coverage.

ASSUMPTIONS (the effect model -- read before using any number)
  1. Population: delivered orders with a review, purchased 2017-01..2018-08 (the
     primary-metric population of sql/03_ab_test.sql), with their real scores.
  2. Buffer B = 7 days (plan, section 2). Logistics do not change: an order's
     actual delivery date is the same in both arms.
  3. In TREATMENT only, an order delivered 1..B days after the current estimate
     becomes "on time", and its review score is RE-DRAWN at random from the real
     score distribution of on-time delivered orders (sql/03a_design_inputs.sql,
     `on_time_score_distribution`). All other orders keep their real score.
  4. Hence the injected population effect equals the deterministic counterfactual
     of 03a (`counterfactual_by_buffer`, B = 7). This is the plan's UPPER-BOUND
     mechanism: it assumes missing the promise, not the slow delivery, causes the
     bad review.
  5. A second scenario ("half") applies the re-draw to each affected order with
     probability 0.5, i.e. half the effect, to check the plan's power curve.

PROCEDURE (per run, numpy Generator with a fixed seed)
  * Shuffle customers; take customers in that order until the sample holds
    2 x n_per_group delivered reviewed orders (n_per_group = 7,448 from 03a).
  * Assign arms with the registered hash scheme and a per-run salt
    'power-sim/run-NNNN' (scripts/ab_stats.assign_bucket, identical to SQL).
  * Apply assumption 3 (or 5) to the treatment arm.
  * Run the pre-registered primary test (scripts/ab_stats.two_prop_test).

Outputs: results/03c_power_simulation.md,
         results/figures/power_simulation_estimates.png
"""

import argparse
import math
import sys
from pathlib import Path

import duckdb
import matplotlib
import numpy as np

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

sys.path.insert(0, str(Path(__file__).resolve().parent))
from ab_stats import Z_975, assign_bucket, two_prop_test, wilson  # noqa: E402
from run_sql import parse_blocks, to_markdown  # noqa: E402

BUFFER_DAYS = 7  # fixed by the pre-registered plan, section 2
DESIGN_FILE = Path("sql/03a_design_inputs.sql")

SERIES = "#257de0"
TEXT_PRIMARY = "#191919"
TEXT_SECONDARY = "#666666"
GRID = "#e6e6e6"
SURFACE = "#ffffff"

POPULATION_SQL = """
SELECT
    c.customer_unique_id,
    f.review_score,
    (NOT f.has_on_time AND f.days_late BETWEEN 1 AND ?) AS affected_by_buffer
FROM funnel_orders f
JOIN orders o USING (order_id)
JOIN customers c ON c.customer_id = o.customer_id
WHERE f.in_window AND f.has_delivered AND f.review_score IS NOT NULL
ORDER BY c.customer_unique_id, f.order_id
"""


def run_named_query(con, name):
    for kind, block_name, sql in parse_blocks(DESIGN_FILE.read_text(encoding="utf-8")):
        if kind == "query" and block_name == name:
            cur = con.execute(sql)
            cols = [d[0] for d in cur.description]
            return [dict(zip(cols, r)) for r in cur.fetchall()]
    raise KeyError(name)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--db", default="olist.duckdb")
    parser.add_argument("--runs", type=int, default=1000)
    parser.add_argument("--seed", type=int, default=20261213)
    parser.add_argument("--out", default="results/03c_power_simulation.md", type=Path)
    parser.add_argument("--fig", default="results/figures/power_simulation_estimates.png", type=Path)
    args = parser.parse_args()

    con = duckdb.connect(args.db, read_only=True)
    # design numbers come from the versioned design file, never typed in here
    size_row = next(r for r in run_named_query(con, "sample_size_by_buffer")
                    if int(r["buffer_days"]) == BUFFER_DAYS)
    cf_row = next(r for r in run_named_query(con, "counterfactual_by_buffer")
                  if int(r["buffer_days"]) == BUFFER_DAYS)
    planned_power = {float(r["fraction_of_counterfactual_effect"]): float(r["power"])
                     for r in run_named_query(con, "power_if_effect_is_smaller")
                     if int(r["buffer_days"]) == BUFFER_DAYS}
    dist = run_named_query(con, "on_time_score_distribution")
    pop = con.execute(POPULATION_SQL, [BUFFER_DAYS]).fetchall()
    con.close()

    n_per_group = int(size_row["n_per_group"])
    # exact (unrounded) population effect of the counterfactual, recomputed from the
    # same population the simulation uses, then checked against 03a
    scores_all = np.array([r[1] for r in pop], dtype=np.int8)
    affected_all = np.array([bool(r[2]) for r in pop])
    on_time_scores = np.array([int(r["review_score"]) for r in dist], dtype=np.int8)
    on_time_counts = np.array([int(r["n_orders"]) for r in dist], dtype=float)
    on_time_probs = on_time_counts / on_time_counts.sum()
    p12_on_time = on_time_probs[on_time_scores <= 2].sum()
    n_all = len(scores_all)
    p12_control_pop = (scores_all <= 2).mean()
    injected_full = (affected_all.sum() * p12_on_time - ((scores_all <= 2) & affected_all).sum()) / n_all
    if abs(round(injected_full, 4) - float(cf_row["expected_abs_effect_p12"])) > 1e-4:
        raise SystemExit(f"[power] injected effect {injected_full} != 03a {cf_row['expected_abs_effect_p12']}")

    # customer -> order index ranges (population is sorted by customer)
    customers, starts = [], []
    prev = None
    for i, r in enumerate(pop):
        if r[0] != prev:
            customers.append(r[0])
            starts.append(i)
            prev = r[0]
    starts.append(n_all)
    starts = np.array(starts)
    sizes = np.diff(starts)

    rng = np.random.default_rng(args.seed)
    scenarios = {"full": 1.0, "half": 0.5}
    runs = {name: [] for name in scenarios}

    for run in range(args.runs):
        order = rng.permutation(len(customers))
        take = order[: int(np.searchsorted(np.cumsum(sizes[order]), 2 * n_per_group)) + 1]
        salt = f"power-sim/run-{run:04d}"
        arm_of_customer = np.array([assign_bucket(customers[c], salt) for c in take], dtype=np.int8)
        idx = np.concatenate([np.arange(starts[c], starts[c + 1]) for c in take])
        arm = np.repeat(arm_of_customer, sizes[take])
        base_scores = scores_all[idx]
        affected = affected_all[idx] & (arm == 1)

        for name, prob in scenarios.items():
            scores = base_scores.copy()
            redraw = affected & (rng.random(len(scores)) < prob)
            scores[redraw] = rng.choice(on_time_scores, size=int(redraw.sum()), p=on_time_probs)
            bad = scores <= 2
            n_c, n_t = int((arm == 0).sum()), int((arm == 1).sum())
            x_c, x_t = int(bad[arm == 0].sum()), int(bad[arm == 1].sum())
            diff, z, p, lo, hi = two_prop_test(x_c, n_c, x_t, n_t)
            runs[name].append((diff, p, lo, hi, n_c, n_t))

    summary_rows = []
    for name, prob in scenarios.items():
        res = np.array(runs[name])
        diff, p, lo, hi = res[:, 0], res[:, 1], res[:, 2], res[:, 3]
        injected = injected_full * prob
        k = len(res)
        power_hits = int(((p < 0.05) & (diff < 0)).sum())
        pw_lo, pw_hi = wilson(power_hits, k)
        mean_se = float(np.mean((hi - lo) / (2 * Z_975)))
        summary_rows.append({
            "scenario": f"{name} effect (SIMULATED)",
            "runs": k,
            "injected_effect": float(injected),
            "mean_estimate": float(diff.mean()),
            "bias": float(diff.mean() - injected),
            # Monte Carlo standard error of the mean estimate: |bias| below ~2x this is noise
            "mc_se_of_mean": float(diff.std(ddof=1) / math.sqrt(k)),
            "relative_bias": float((diff.mean() - injected) / injected),
            "empirical_power": power_hits / k,
            "power_ci": f"{pw_lo:.4f} - {pw_hi:.4f}",
            "planned_power": planned_power[prob],
            "sd_of_estimates": float(diff.std(ddof=1)),
            "mean_reported_se": mean_se,
            "ci95_coverage": float(((lo <= injected) & (injected <= hi)).mean()),
            "mean_n_control": float(res[:, 4].mean()),
            "mean_n_treatment": float(res[:, 5].mean()),
        })

    cols = list(summary_rows[0].keys())
    fmt = lambda v: f"{v:.6f}" if isinstance(v, float) else v  # noqa: E731
    md = [
        "# Results of `scripts/power_simulation.py` -- SIMULATED",
        "",
        "Auto-generated -- do not edit by hand.",
        "",
        "> **SIMULATED.** The treatment effect below was injected by the script into real data",
        "> (assumptions at the top of `scripts/power_simulation.py`). It is not a measured effect of",
        "> the intervention and must never be reported as one.",
        "",
        f"Seed {args.seed}; buffer B = {BUFFER_DAYS} days; n per group planned = {n_per_group:,}"
        f" (from `sql/03a_design_inputs.sql -> sample_size_by_buffer`).",
        f"Population: {n_all:,} delivered reviewed orders, {len(customers):,} customers;"
        f" control share of 1-2 reviews {p12_control_pop:.5f}; 1-2 share of on-time orders"
        f" {p12_on_time:.5f}.",
        "",
        "Definitions: empirical power = share of runs with p < 0.05 AND an estimated decrease;"
        " bias = mean estimate - injected effect; coverage = share of runs whose 95% CI contains"
        " the injected effect.",
        "",
        to_markdown(cols, [[fmt(r[c]) for c in cols] for r in summary_rows]),
        "",
    ]
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text("\n".join(md), encoding="utf-8", newline="\n")
    for r in summary_rows:
        print({c: fmt(r[c]) for c in cols})

    # ---- figure: distribution of estimates, full scenario --------------------
    full = np.array(runs["full"])[:, 0] * 100
    fig, ax = plt.subplots(figsize=(7.2, 4.2), dpi=200)
    fig.patch.set_facecolor(SURFACE)
    ax.set_facecolor(SURFACE)
    ax.hist(full, bins=30, color=SERIES, edgecolor=SURFACE, linewidth=1.5, zorder=2)
    ymax = ax.get_ylim()[1]
    # reference lines stop at the top of the bars; labels sit above them, clear of the lines
    ax.vlines(injected_full * 100, 0, ymax, color=TEXT_PRIMARY, linewidth=1.2, zorder=3)
    ax.text(injected_full * 100, ymax * 1.02, f"injected {injected_full * 100:.2f} pp",
            ha="center", va="bottom", fontsize=8.5, color=TEXT_PRIMARY)
    ax.vlines(0, 0, ymax, color=TEXT_SECONDARY, linewidth=1, linestyle=(0, (4, 3)), zorder=3)
    ax.text(0, ymax * 1.02, "no effect", ha="center", va="bottom", fontsize=8, color=TEXT_SECONDARY)
    ax.set_ylim(0, ymax * 1.12)
    ax.set_xlabel("Estimated difference in share of 1-2 reviews, treatment - control (pp)",
                  fontsize=9, color=TEXT_SECONDARY)
    ax.set_ylabel("Number of simulated experiments", fontsize=9, color=TEXT_SECONDARY)
    ax.yaxis.grid(True, color=GRID, linewidth=0.8, zorder=0)
    ax.tick_params(labelsize=8, colors=TEXT_SECONDARY, length=0)
    for side in ("top", "right", "left"):
        ax.spines[side].set_visible(False)
    ax.spines["bottom"].set_color(GRID)
    full_row = summary_rows[0]
    ax.set_title("SIMULATED: estimates over 1,000 experiments with an injected effect",
                 fontsize=11, color=TEXT_PRIMARY, loc="left", pad=22)
    fig.text(0.01, 0.01,
             f"SIMULATED effect injected into real data (B = {BUFFER_DAYS} days, {n_per_group:,} orders per group). "
             f"Empirical power {full_row['empirical_power']:.1%} vs planned {full_row['planned_power']:.0%}.\n"
             "Not a measured effect of the intervention. Source: scripts/power_simulation.py.",
             fontsize=6.5, color=TEXT_SECONDARY, ha="left", va="bottom")
    fig.tight_layout(rect=(0, 0.07, 1, 1))
    args.fig.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(args.fig, facecolor=SURFACE, metadata={"Software": None})
    print(f"[power] wrote {args.out.as_posix()} and {args.fig.as_posix()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
