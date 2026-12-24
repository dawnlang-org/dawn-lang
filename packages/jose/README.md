# jose

Pure-Dawn, zero-C implementation of the JOSE authentication suite built on
`packages/json` and `packages/sha2`: RFC 4648 unpadded Base64URL, RFC 7515 JWS
Compact Serialization (`HS256`, `HS512`, `EdDSA`), RFC 7517 JWK/JWKS, RFC 7638
JWK SHA-256 Thumbprints, RFC 7519 JWT claims signing and verification, and
RFC 8037 Ed25519 signing.

Why this package exists. JWT/JWS verification is notorious for critical
authentication bypass vulnerabilities (`alg: "none"`, HMAC/asymmetric key
confusion, missing `crit` enforcement, non-canonical Base64URL padding, and
accidental private-key leakage). `packages/jose` enforces explicit algorithm
allowlists, strict key-type pinning, duplicate-key-rejecting JSON header
parsing, and constant-time MAC verification in 100% pure Dawn with identical
behavior across Native, JVM, and WASI targets.

## Security Guarantees

- **No `alg: "none"`**: `JwsAlg` only models `AlgHs256`, `AlgHs512`, and
  `AlgEdDsa`. Any token carrying `"alg": "none"` or an unknown algorithm is
  unconditionally rejected.
- **Zero Algorithm Confusion**: Callers must pass an explicit `allowed_alg` (or
  `allowed_algs` for JWKS). `AlgEdDsa` only accepts `OkpEd25519Key`, while
  `AlgHs256`/`AlgHs512` only accept `OctKey`. Attempting to verify an `HS256`
  token with an `Ed25519` public key fails closed immediately.
- **RFC 7515 Section 4.1.11 `crit` Guard**: Tokens containing unrecognized
  critical header extensions are rejected fail-closed.
- **RFC 8037 Compliance**: Verified byte-for-byte against RFC 8037 Appendix
  A.1-A.5 (Ed25519 JWK parsing, SHA-256 Thumbprint, and Compact JWS signature).

## Quick Example

```dawn
use std/bytes
use jose/jose.{
  AlgEdDsa,
  JoseError,
  JwtClaims,
  JwtValidation,
  OkpEd25519Key,
  empty_claims,
  jwk_thumbprint_sha256,
  jwt_sign,
  jwt_verify,
}
use sha2/ed25519

pub fn jwt_eddsa_demo() -> Result[String, JoseError] = {
  let seed = bytes.utf8("0123456789abcdef0123456789abcdef")
  let pub_key = match ed25519.ed25519_public_key(seed) {
    Ok(pk) -> pk
    Err(_) -> return Err(JoseError { message = "invalid seed" })
  }
  let jwk = OkpEd25519Key(x_pub = pub_key, d_priv = Some(seed), kid = Some("k1"))
  let claims = JwtClaims { ..empty_claims(), iss = Some("dawn"), sub = Some("alice"), aud = ["api"], exp = Some(2000) }
  let token = jwt_sign(AlgEdDsa, jwk, Some("k1"), claims)?
  let val = JwtValidation {
    now_unix = 1500,
    leeway_secs = 30,
    expected_iss = Some("dawn"),
    expected_aud = Some("api"),
    require_exp = true,
  }
  let verified = jwt_verify(token, AlgEdDsa, jwk, val)?
  Ok(verified.claims.sub.unwrap_or("") ++ ":" ++ jwk_thumbprint_sha256(jwk))
}
```

## Non-Goals

RFC 7516 JWE encryption (key wrapping / content encryption) and RSA/ECDSA JWS
algorithms (`RS256`/`ES256`) are intentionally excluded from this package so it
stays tightly scoped to `packages/sha2` (`HS256`, `HS512`, `EdDSA`) with zero
extra dependencies.
