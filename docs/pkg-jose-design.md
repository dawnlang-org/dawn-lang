# `packages/jose` 纯 Dawn 零 C JOSE (JWS/JWK/JWKS/JWT/EdDSA) 包设计

> 状态：current（2026-12-24）

包名：`packages/jose`（导入路径 `jose/jose`），纯 Dawn 实现（Native / JVM / WASI 一致，零 C FFI，仅依赖同仓 `packages/json` 与 `packages/sha2`）。

## 1. 背景与目标

现代 API 网关、微服务鉴权与 OIDC 身份体系广泛依赖 JOSE 规范族（RFC 7515 JWS、RFC 7517 JWK/JWKS、RFC 7519 JWT、RFC 7638 Thumbprint 与 RFC 8037 EdDSA）。然而历史上大量 JWT 库因信任未验签头部中的 `alg` 字段而曝出高危漏洞（`alg: "none"` 绕过、拿非对称公钥伪造 `HS256` 算法混淆、重复键头分裂解析、未校验 `crit` 扩展等）。

`packages/jose` 复用主干纯 Dawn `packages/json` 与 `packages/sha2`（含 SHA-256、HMAC-SHA256/512、Ed25519），达成以下安全目标：

1. **彻底消除 `alg: "none"` 与算法混淆**：`JwsAlg` 仅包含 `AlgHs256`、`AlgHs512` 与 `AlgEdDsa`；所有验签入口强制调用方显式声明 `allowed_alg` / `allowed_algs`；算法与密钥类型强绑定（`HS256`/`HS512` 仅接受 `OctKey`，`EdDSA` 仅接受 `OkpEd25519Key`），MAC 验签全程使用常数时间 `hmac.equal`。
2. **严格规范编码与解析**：`base64url_decode` 严格拒绝 `=` 填充、空白、标准 Base64 `+`/`/` 及非零尾比特；受保护头与载荷均以 `parser.Reject` 重复键拒绝模式解析；按 RFC 7515 §4.1.11 拒收一切未识别 `crit` 扩展。
3. **完整 JWK / JWKS / RFC 7638 / RFC 8037 覆盖**：支持 `oct` 与 `OKP/Ed25519` JWK 解析（含 `d` 时自动派生公钥并校验与 `x` 一致）、防泄密公钥导出 `jwk_to_public_json`、JWKS 按 `kid` 轮换查找，以及与 RFC 8037 Appendix A.1-A.5 逐字符一致的 SHA-256 Thumbprint 与 Compact JWS 签名。
4. **标准 JWT Claims 校验**：完整支持 `iss`、`sub`、`aud`（单字符串与字符串数组双形态）、`exp`、`nbf`、`iat`、`jti`、额外声明与非负时钟宽容 `leeway_secs`。

## 2. 架构与关键取舍

### 2.1 受保护头双层校验与密钥类型钉死

`jws_verify_compact` 在解码三段紧凑串后先解析受保护头并验证 `hdr.alg == allowed_alg` 与 `crit` 为空，再按 `allowed_alg` 与 `Jwk` 变体做精确匹配分派。即便攻击者把 Ed25519 公钥字节当作 HMAC 密钥签出合法 `HS256` 令牌，调用方用 `OkpEd25519Key` 验签时也会在算法/密钥类型检查处立即 fail-closed。

### 2.2 公钥导出安全边界

`jwk_to_public_json` 对 `OkpEd25519Key` 剥离 `d_priv` 后序列化，对对称密钥 `OctKey` 直接返回 `Err`，防止调用方在构造对外公开 `/.well-known/jwks.json` 时意外泄露 HMAC 密钥。

## 3. 公开 API 概览（`jose/jose`）

- 编码：`JoseError`、`base64url_encode`、`base64url_decode`
- JWK / JWKS / Thumbprint：`Jwk`、`Jwks`、`jwk_kid`、`jwk_from_json`、`jwk_from_json_str`、`jwk_to_json`、`jwk_to_public_json`、`jwks_from_json`、`jwks_from_json_str`、`jwks_find_by_kid`、`jwk_thumbprint_sha256`
- JWS：`JwsAlg`、`JwsHeader`、`jws_header`、`VerifiedJws`、`jws_sign_compact`、`jws_verify_compact`、`jws_verify_with_jwks`
- JWT：`JwtClaims`、`empty_claims`、`JwtValidation`、`VerifiedJwt`、`jwt_sign`、`jwt_verify`、`jwt_verify_with_jwks`

## 4. 不做的（理由）

1. **不做 RFC 7516 JWE 加密**：JWE 涉及多种密钥包装与内容加密套件，超出认证签名与令牌校验边界。
2. **不做 RSA / ECDSA JWS（`RS256` / `ES256`）**：保持 `packages/jose` 仅依赖主干已合入的 `packages/json` 与 `packages/sha2`（`HS256`/`HS512`/`EdDSA`），零未合入依赖、零 C FFI。
