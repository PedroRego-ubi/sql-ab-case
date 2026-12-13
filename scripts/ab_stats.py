"""Statistics shared by aa_simulation.py and power_simulation.py.

These mirror the pre-registered tests in sql/03_ab_test.sql (docs/ab_test_plan.md,
section 6), so the simulations apply exactly the test the experiment would use.
"""

import hashlib
import math

Z_975 = 1.959964


def assign_bucket(customer_key: str, salt: str) -> int:
    """Same as the SQL macro ab_bucket: md5(salt:key), first 8 hex digits, mod 2."""
    digest = hashlib.md5(f"{salt}:{customer_key}".encode("utf-8")).hexdigest()
    return int(digest[:8], 16) % 2


def norm_sf2(z: float) -> float:
    """Two-sided p-value of a standard normal statistic."""
    return math.erfc(abs(z) / math.sqrt(2))


def two_prop_test(x_c, n_c, x_t, n_t):
    """diff = t - c; z with pooled SE; 95% CI with unpooled SE. Returns (diff, z, p, lo, hi)."""
    p_c, p_t = x_c / n_c, x_t / n_t
    pooled = (x_c + x_t) / (n_c + n_t)
    se_pooled = math.sqrt(pooled * (1 - pooled) * (1 / n_c + 1 / n_t))
    se_unpooled = math.sqrt(p_c * (1 - p_c) / n_c + p_t * (1 - p_t) / n_t)
    diff = p_t - p_c
    z = diff / se_pooled
    return diff, z, norm_sf2(z), diff - Z_975 * se_unpooled, diff + Z_975 * se_unpooled


def srm_p(n_c, n_t):
    """Chi-square goodness of fit vs 50/50 (1 df). Returns (chi2, p)."""
    expected = (n_c + n_t) / 2
    chi2 = (n_c - expected) ** 2 / expected + (n_t - expected) ** 2 / expected
    return chi2, norm_sf2(math.sqrt(chi2))


def chi2_sf_wilson_hilferty(stat: float, df: int) -> float:
    """Upper tail of chi-square via the Wilson-Hilferty normal approximation."""
    z = ((stat / df) ** (1 / 3) - (1 - 2 / (9 * df))) / math.sqrt(2 / (9 * df))
    return 0.5 * math.erfc(z / math.sqrt(2))


def wilson(x, n, z=Z_975):
    """95% Wilson score interval for x successes in n trials."""
    p = x / n
    centre = (p + z * z / (2 * n)) / (1 + z * z / n)
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n)
    return centre - half, centre + half
