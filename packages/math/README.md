# packages/math

Pure-Dawn zero-dependency arbitrary-precision mathematics package providing
`BigInt` (with cryptographic number-theory primitives), exact normalized
rationals (`BigRat`), and exact base-10 fixed-point `Decimal` arithmetic. Zero
external dependencies, zero C FFI, zero UBSan signed overflow, and identical
behavior across Native, JVM, and WASI backends.

## Features

- **Arbitrary-precision `BigInt` (base `2^30` unsigned limbs)**:
  - Constructors and codecs: `bi_from_int`, `bi_parse` (decimal and `0x` hex),
    `bi_to_string`, `bi_to_hex`, `bi_to_bytes_be`, `bi_from_bytes_be`.
  - Arithmetic and shifts: `bi_cmp`, `bi_abs`, `bi_neg`, `bi_add`, `bi_sub`,
    `bi_mul`, `bi_div_rem` (Knuth Algorithm D, fail-closed on division by
    zero), `bi_pow` (bounded exponent), `bi_shl`, `bi_shr`.
  - Number theory: `bi_gcd`, `bi_lcm`, `bi_ext_gcd` (Bezout identity),
    `bi_mod_pow` (256/512-bit modular exponentiation), `bi_mod_inv`
    (fail-closed when non-coprime), and deterministic 12-base Miller-Rabin
    `bi_is_probable_prime`.
- **Exact rationals `BigRat`**:
  - Always normalized with positive denominator and `gcd(|num|, den) == 1`:
    `rat_new`, `rat_from_int`, `rat_add`, `rat_sub`, `rat_mul`, `rat_div`,
    `rat_cmp`, `rat_to_string`.
- **Exact base-10 `Decimal`**:
  - Exact financial/billing arithmetic (`0.1 + 0.2 == 0.3`): `dec_parse`
    (decimal and scientific notation `1.25e-4`), `dec_to_string`, `dec_add`,
    `dec_sub`, `dec_mul`, `dec_div_scale`, `dec_round`, `dec_cmp`, and
    `RoundingMode` (`RoundHalfUp`, `RoundHalfEven`, `RoundTrunc`).

## Quick Example

```dawn
use math.{dec_parse, dec_add, dec_cmp, dec_to_string}

pub fn exact_sum() -> Result[Bool, math.MathError] = {
  let a = dec_parse("0.1")?
  let b = dec_parse("0.2")?
  let c = dec_parse("0.3")?
  Ok(dec_cmp(dec_add(a, b), c) == 0)
}
```
