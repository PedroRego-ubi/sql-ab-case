# Results of `scripts/power_simulation.py` -- SIMULATED

Auto-generated -- do not edit by hand.

> **SIMULATED.** The treatment effect below was injected by the script into real data
> (assumptions at the top of `scripts/power_simulation.py`). It is not a measured effect of
> the intervention and must never be reported as one.

Seed 20261213; buffer B = 7 days; n per group planned = 7,448 (from `sql/03a_design_inputs.sql -> sample_size_by_buffer`).
Population: 95,561 delivered reviewed orders, 92,497 customers; control share of 1-2 reviews 0.12796; 1-2 share of on-time orders 0.09247.

Definitions: empirical power = share of runs with p < 0.05 AND an estimated decrease; bias = mean estimate - injected effect; coverage = share of runs whose 95% CI contains the injected effect.

| scenario | runs | injected_effect | mean_estimate | bias | mc_se_of_mean | relative_bias | empirical_power | power_ci | planned_power | sd_of_estimates | mean_reported_se | ci95_coverage | mean_n_control | mean_n_treatment |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| full effect (SIMULATED) | 1,000 | -0.015123 | -0.014976 | 0.000147 | 0.000166 | -0.009748 | 0.809000 | 0.7835 - 0.8322 | 0.800000 | 0.005241 | 0.005329 | 0.955000 | 7451.259000 | 7444.773000 |
| half effect (SIMULATED) | 1,000 | -0.007562 | -0.007375 | 0.000186 | 0.000166 | -0.024631 | 0.267000 | 0.2405 - 0.2953 | 0.281700 | 0.005241 | 0.005402 | 0.956000 | 7451.259000 | 7444.773000 |
