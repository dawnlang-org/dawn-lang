# rpc

Pure-Dawn JSON-RPC 2.0 codec, Sans-I/O bidirectional framing (`Content-Length` for LSP/MCP and NDJSON), declarative method router, and client request correlator built on `packages/json` with zero C FFI.

## Overview

`rpc/rpc` implements strict JSON-RPC 2.0 wire semantics and transport-independent framing with identical behavior across Native, ASan/UBSan, and JVM backends:

- **Standard Error Codes & Message Model**: `ERR_PARSE_ERROR` (`-32700`), `ERR_INVALID_REQUEST` (`-32600`), `ERR_METHOD_NOT_FOUND` (`-32601`), `ERR_INVALID_PARAMS` (`-32602`), `ERR_INTERNAL_ERROR` (`-32603`), `ERR_REQUEST_CANCELLED` (`-32800`), `RpcId` (`IdInt`, `IdStr`, `IdNull`), `RpcRequest`, `RpcErrorObj`, `RpcResponse` (`OkResponse`, `ErrResponse`), `RpcBatchItem`, `RpcPayload`, `RpcReply` (`NoReply`, `SingleReply`, `BatchReply`), and `RpcResponsePayload`.
- **Strict JSON-RPC 2.0 Codecs**: `decode_request_payload`, `encode_request`, `encode_notification`, `decode_response_payload`, `encode_response`, and `encode_reply`. Enforces `jsonrpc == "2.0"`, rejects fractional/boolean/container IDs, rejects scalar `params`, rejects empty batches `[]` (`-32600`), isolates per-item `-32600` errors inside mixed batches, suppresses replies (`NoReply`) for pure notifications and notification-only batches, and enforces mutual exclusion of `result` and `error` on responses.
- **Sans-I/O Framing (`Content-Length` & NDJSON)**: `FrameLimits`, `default_limits`, `FrameError`, `FrameDecode`, `encode_content_length_frame`, `encode_content_length_text`, `decode_content_length_frame` (incremental chunked parsing, case-insensitive headers, `Content-Type` tolerance, exact UTF-8 byte lengths, duplicate `Content-Length` and size-bomb rejection), `encode_ndjson_frame`, and `decode_ndjson_frame` (`\n` and `\r\n`, blank-line skipping, line-length limits).
- **Declarative Router & Client Correlator**: `RpcRouter` (`router_new`, `router_register`, `router_register_notification`, `router_dispatch_text`, `router_dispatch_frame`) and `ClientCorrelator` (`correlator_new`, `correlator_next_request`, `correlator_register_id`, `correlator_match_response`, `correlator_cancel`, `correlator_pending_count`, `correlator_is_pending`).

## Safety & Resource Bounds

- `FrameLimits` bounds header size (`max_header_bytes`), payload size (`max_message_bytes`), and batch cardinality (`max_batch_size`) before decoding or allocating unbounded structures.
- Duplicate JSON object keys are rejected via `json/parser.Reject` to prevent request smuggling across proxies.
- Integer header lengths are parsed with strict ASCII digit checks and overflow bounds to prevent signed 64-bit overflow UB.

## Example

```dawn
use json/value.{Json, JArr, JInt}
use rpc/rpc

let r = rpc.router_register(rpc.router_new(), "subtract", params => match params {
  Some(JArr(xs)) -> if len(xs) == 2 {
    match (xs[0], xs[1]) {
      (JInt(a), JInt(b)) -> Ok(JInt(a - b))
      _ -> Err(rpc.err_invalid_params("expected two integers"))
    }
  } else {
    Err(rpc.err_invalid_params("expected 2 arguments"))
  }
  _ -> Err(rpc.err_invalid_params("expected positional array"))
})

let reply = rpc.router_dispatch_text(r, "{\"jsonrpc\":\"2.0\",\"method\":\"subtract\",\"params\":[42,23],\"id\":1}")
```
