# pgwire

Pure-Dawn, zero-C Sans-I/O PostgreSQL Frontend/Backend Protocol v3.0 wire codec and RFC 5802 / RFC 7677 SCRAM-SHA-256 authentication state machine built on `packages/sha2`.

## Overview

`pgwire/pgwire` encodes all PostgreSQL v3.0 frontend messages, incrementally decodes sticky or chunked backend streams under explicit resource limits, and executes constant-time SCRAM-SHA-256 mutual authentication with identical output across Native, ASan/UBSan, and JVM targets:

- **Frontend Encoders (Frontend -> Backend)**:
  - Untagged startup/control frames: `encode_startup` (protocol `196608 = 0x00030000`), `encode_ssl_request` (`80877103`), `encode_cancel_request` (`80877102`).
  - Simple & Extended Query protocol: `encode_query` (`'Q'`), `encode_parse` (`'P'`), `encode_bind` (`'B'`, encoding `None` as `Int32(-1)`), `encode_describe_stmt` / `encode_describe_portal` (`'D'`), `encode_execute` (`'E'`), `encode_sync` (`'S'`), `encode_flush` (`'H'`), `encode_close_stmt` / `encode_close_portal` (`'C'`).
  - Authentication & termination: `encode_password` (`'p'`), `encode_sasl_initial_response` (`'p'`), `encode_sasl_response` (`'p'`), `encode_terminate` (`'X'`).
- **Incremental Backend Decoder (Backend -> Frontend)**:
  - `PgLimits` (`max_message_bytes`, `max_columns`), `default_limits`, `DecodeResult` (`DecodeOk(msg, next_offset)`, `DecodeIncomplete`, `DecodeInvalid(err)`), `decode_backend_msg`, and `decode_all_backend_msgs`.
  - `BackendMsg`: `AuthOk`, `AuthCleartext`, `AuthMd5`, `AuthSasl`, `AuthSaslContinue`, `AuthSaslFinal`, `ParameterStatus`, `BackendKeyData`, `ReadyForQuery` (`TxIdle`/`TxInTx`/`TxFailedTx`), `RowDescription` (`ColumnDesc`), `DataRow`, `ParseComplete`, `BindComplete`, `CloseComplete`, `NoData`, `EmptyQueryResponse`, `CommandComplete`, `ErrorResponse` / `NoticeResponse` (`PgDiagFields` covering `S`/`V`/`C`/`M`/`D`/`H`/`P`/`W`), `NotificationResponse`, and `UnknownMsg`.
- **RFC 5802 / RFC 7677 SCRAM-SHA-256 Authentication**:
  - `ScramState`, `scram_client_first`, `scram_handle_server_first`, `scram_verify_server_final`.
  - Uses `sha2/aead.pbkdf2_hmac_sha256`, `sha2/hmac.hmac_sha256`, `sha2/sha256.digest`, and constant-time `sha2/hmac.equal` to verify server proof `v=`.

## Safety & Resource Bounds

- `decode_backend_msg` rejects message lengths `< 4`, payloads exceeding `max_message_bytes`, column counts exceeding `max_columns`, negative/truncated column lengths, and missing NUL terminators before allocating.
- SCRAM-SHA-256 validates that `server_nonce` strictly extends `client_nonce`, enforces `min_iterations` (default `4096`) and an upper DoS ceiling (`1_000_000`), and verifies the server signature in constant time to prevent downgrade or spoofing.

## Example

```dawn
use pgwire/pgwire

let startup = pgwire.encode_startup("postgres", "appdb", [("application_name", "dawn")])
let (st1, c_first) = pgwire.scram_client_first("rOprNGfwEbeRWgbNEkqO", "user").expect("scram")
let sasl_init = pgwire.encode_sasl_initial_response("SCRAM-SHA-256", c_first)
```
