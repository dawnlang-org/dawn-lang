# http2

Pure-Dawn, zero-dependency Sans-I/O implementation of RFC 9113 HTTP/2 binary
framing, RFC 7541 HPACK header compression, and connection/stream flow-control
state machines.

## Highlights

- **Sans-I/O architecture**: zero socket, TLS, or OS dependencies. Feed decoded
  bytes in and receive typed `H2Event` values and outbound `Frame` payloads,
  ready to plug into `std/net`, `packages/tls`, or deterministic unit tests.
- **Complete RFC 7541 HPACK**:
  - Full 61-entry static table (Appendix A) and FIFO dynamic table with 32-byte
    entry overhead accounting and strict dynamic table size update checks.
  - Arbitrary prefix-bit integer codec (section 5.1) with overflow guards.
  - Full 256-symbol canonical Huffman encoder and decoder (section 5.2 and
    Appendix B) rejecting EOS symbols, >7-bit padding, and non-1 padding bits.
  - All four header representations (Indexed, Incremental, Without Indexing,
    Never Indexed) plus anti-compression-bomb `max_header_list_size` limits.
- **Complete RFC 9113 binary framing**:
  - Client connection preface constant `CLIENT_PREFACE` and incremental checker.
  - All 10 standard frame types (`DATA`, `HEADERS`, `PRIORITY`, `RST_STREAM`,
    `SETTINGS`, `PUSH_PROMISE`, `PING`, `GOAWAY`, `WINDOW_UPDATE`,
    `CONTINUATION`) plus unknown extension frame preservation and incremental
    stream buffer splitting (`decode_frame` / `decode_frames`).
- **Connection and stream state machine**:
  - Strict stream state transitions (`Idle`, `Open`, `HalfClosedLocal`,
    `HalfClosedRemote`, `Closed`), stream ID monotonicity and parity checks,
    `HEADERS + CONTINUATION` interleaving refusal, RFC 9113 pseudo-header and
    lowercase header-name enforcement, and connection/stream flow-control
    window tracking with 2^31-1 overflow refusal.

## Quick Example

```dawn
use std/bytes
use http2/http2

fn roundtrip_ping() -> Result[Bool, http2.H2Error] = {
  let payload = http2.encode_frame(
    http2.Frame {
      stream_id = 0,
      payload = http2.PingFrame(opaque_data = bytes.utf8("12345678"), ack = false),
    },
  )
  match payload {
    Err(e) -> Err(e)
    Ok(wire) ->
      match http2.decode_frame(wire) {
        Ok(http2.Decoded(frame, consumed)) -> Ok(consumed == 17 && frame.stream_id == 0)
        Ok(http2.Incomplete(_)) -> Ok(false)
        Err(e) -> Err(e)
      }
  }
}
```
