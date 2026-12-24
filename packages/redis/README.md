# redis

Pure-Dawn, zero-dependency Sans-I/O Redis RESP2 and RESP3 wire protocol codec,
streaming pipeline framer, inline command parser, and typed command builders.
Runs identically on both the Native and JVM backends with zero C FFI and no
socket or runtime coupling.

## Capabilities

- **Full RESP2 & RESP3 Data Model (`RespValue`)**: Supports all 7 RESP2 types
  (`SimpleString`, `SimpleError`, `Integer`, `BulkString`, `NullBulk`, `Array`,
  `NullArray`) and all 10 RESP3 extensions (`Null`, `Boolean`, `Double`,
  `BigNumber`, `BulkError`, `VerbatimString`, `Map`, `Set`, `Push`,
  `Attributed`).
- **Incremental Streaming & Pipeline Framing (`decode_one`,
  `decode_all_complete`, `decode_inline_command`)**: Distinguishes
  `Decoded(value, next_offset)`, `Incomplete` (byte-by-byte chunk safe), and
  fail-closed `Invalid(RespError)`. Enforces `RespLimits` (`max_depth`,
  `max_bulk_bytes`, `max_aggregate_len`) against stack and allocation bombs,
  and blocks CRLF injection in `encode_value`.
- **Command Builders & Dual-Protocol Extractors**: Wire encoders
  (`encode_command`, `encode_command_str`, `encode_pipeline`, `cmd_hello`,
  `cmd_auth`, `cmd_ping`, `cmd_get`, `cmd_set`, `cmd_del`, `cmd_mget`,
  `cmd_incr_by`, `cmd_hset`, `cmd_hgetall`, `cmd_lpush`, `cmd_lrange`,
  `cmd_zadd`, `cmd_publish`, `cmd_subscribe`, `cmd_multi`, `cmd_exec`) and
  response extractors (`as_ok`, `as_bytes`, `as_string`, `as_int`, `as_array`,
  `as_map_pairs` unifying RESP2 flat `HGETALL` arrays and RESP3 maps).

## Example

```dawn
use redis/redis
use std/bytes

let wire = redis.cmd_set("session:1", bytes.utf8("active"), Some(300))
let step = redis.decode_one(bytes.utf8("+OK\r\n"), 0, redis.default_limits())
```
