# packages/stats

Pure-Dawn zero-dependency numerical statistics, dense linear algebra, 1D
Radix-2 FFT/IFFT, and deterministic PRNG / probability distribution library.
Zero external dependencies, zero C FFI, zero UBSan undefined behavior, and
identical results across Native, JVM, and WASI backends.

## Features

- **Numerically stable descriptive statistics, correlation, and regression**:
  - `StatsError`, `Summary`, `LinearFit`.
  - Single-pass Welford `mean`, `variance_pop`, `variance_sample`,
    `stddev_pop`, `stddev_sample` (immune to catastrophic cancellation on
    large-offset data such as `1e9 + {1, 2, 3}`), R-7 linear interpolation
    `quantile`, `median`, `summary_stats`.
  - `covariance`, `pearson_corr`, `spearman_corr`, `ols_fit`, `ols_predict`,
    `welch_t_stat`, `rolling_mean`, `ema`, `z_scores`.
  - Fail-closed rejection of empty series, length mismatches, invalid quantile
    or window parameters, and `NaN` / infinite inputs.
- **Dense matrix arithmetic and linear solvers (`Matrix`)**:
  - `mat_new`, `mat_identity`, `mat_get`, `mat_transpose`, `mat_mul`.
  - Partial-pivoting Gaussian elimination / LU solver `mat_solve` and
    determinant `mat_det` (fail-closed `SingularMatrix`).
  - Symmetric positive-definite Cholesky factorization `mat_cholesky`
    (`L * L^T == A`, fail-closed on non-symmetric or non-PD matrices).
  - Least-squares polynomial regression `poly_fit(xs, ys, degree)`.
- **1D Radix-2 FFT / IFFT (`Complex`)**:
  - Iterative bit-reversal Cooley-Tukey `fft`, `ifft`, and `power_spectrum`
    (power-of-two length enforced fail-closed).
- **Deterministic PRNG and analytical distributions**:
  - SplitMix64-seeded `Xoshiro256**` (`Rng`) using explicit 16-bit-limb
    unsigned 64-bit arithmetic (zero signed overflow under UBSan, bit-exact
    Native == JVM): `rng_seed`, `rng_next_u64`, `rng_unit_f64`, `rng_uniform`,
    `rng_normal` (Box-Muller), `rng_exponential`, `rng_shuffle`, `rng_sample_k`.
  - Analytical distributions: `erf_approx`, `normal_pdf`, `normal_cdf`,
    `poisson_pmf`.

## Quick Example

```dawn
use stats.{summary_stats, ols_fit, rng_seed, rng_normal}

pub fn analyze(xs: List[Float]) -> Result[stats.Summary, stats.StatsError] =
  summary_stats(xs)
```
