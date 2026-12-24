# kv

Pure-Dawn, zero-C-FFI crash-safe embedded key-value store built on `!Fs` and
`inflate/crc32`. Works identically on both the Native and JVM backends with
no SQLite or native library dependencies.

## Capabilities

- **CRC-32 framed append-only WAL**: Magic `"DWNK"` + format version `1`,
  followed by frames `[crc32: u32 LE][op: u8][payload_len: u32 LE][payload]`
  where CRC-32 covers the opcode, payload length, and payload bytes.
- **Atomic `WriteBatch` (`kv_write_batch`)**: Packs multiple `BatchPut` /
  `BatchDelete` mutations into a single CRC-32 protected frame so a crash
  never leaves a half-applied batch.
- **Crash recovery vs mid-file corruption**: `kv_open` replays all valid
  frames, automatically truncating incomplete or CRC-damaged torn tail
  records (recording `KvStats.recovered_truncated_bytes`), while failing
  closed on corrupt headers, unsupported versions, oversized payloads, or
  mid-file corruption.
- **Ordered queries & online compaction**: Deterministic unsigned-byte
  lexicographic `kv_keys_sorted`, `kv_scan_prefix`, `kv_scan_prefix_str`,
  and atomic verified `kv_compact` to reclaim superseded and deleted records.

## Example

```dawn
use kv/kv
use std/io

io.with_fs_real(() => {
  let store = match kv.kv_open("/tmp/app.wal") {
    Ok(s) -> s
    Err(e) -> panic("${e}")
  }
  let _ = kv.kv_put_str(store, "user:1", "alice")
})
```
