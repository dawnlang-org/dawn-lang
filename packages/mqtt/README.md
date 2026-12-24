# mqtt

Pure-Dawn, zero-dependency Sans-I/O implementation of the OASIS MQTT 3.1.1 and
MQTT 5.0 wire protocol, section 4.7 topic wildcard routing engine, and
QoS 0/1/2 client session state machine.

## Why Sans-I/O

Keeping wire framing, topic matching, and QoS state transitions pure functions
over `Bytes` and immutable values decouples MQTT protocol logic from any
specific transport (`std/net`, `packages/tls`, WebSocket tunnels, in-memory
test harnesses, or JVM/native runtimes). Both backends execute identical code
with zero external C or Java dependencies.

## Features

- **All 14 control packets (MQTT 3.1.1 and 5.0)**: `Connect` (with Clean
  Session / Clean Start, KeepAlive, Will message, Username/Password, and
  MQTT 5.0 properties), `ConnAck`, `Publish`, `PubAck`, `PubRec`, `PubRel`,
  `PubComp`, `Subscribe`, `SubAck`, `Unsubscribe`, `UnsubAck`, `PingReq`,
  `PingResp`, and `Disconnect`.
- **Fail-closed streaming framing**: `encode_packet`, `decode_packet`
  (`Decoded` / `Incomplete` / `Invalid`), and `decode_all_packets` handle
  byte-by-byte fragmented feeds and sticky multi-packet buffers while enforcing
  configurable `MqttLimits` (`max_packet_bytes`, `max_subscriptions`,
  `max_properties`), minimal variable byte integer encoding (up to 4 bytes,
  max `268,435,455`), strict fixed-header flags, and NUL-free UTF-8 strings.
- **OASIS section 4.7 topic validation and trie router**: `validate_topic_name`,
  `validate_topic_filter`, `topic_matches` (including `$SYS` isolation, zero-level
  `#` parent matching, leading `/`, and empty levels), and `TopicRouter`
  (`router_new`, `router_subscribe`, `router_unsubscribe`, `router_match`).
- **Sans-I/O QoS 0/1/2 session state machine**: `MqttSession` allocates
  non-zero wrapping packet IDs (`1..65535`) skipping in-flight IDs, tracks
  outbound QoS 1 and QoS 2 4-step handshakes, deduplicates inbound QoS 2
  retransmissions, and builds deterministic retransmission packets with
  `dup = true`.

## Usage

```dawn
use mqtt/mqtt
use std/bytes

let limits = mqtt.default_limits()
let pkt = mqtt.Publish(mqtt.PublishPacket {
  dup = false,
  qos = mqtt.AtLeastOnce,
  retain = false,
  topic = "sensors/lab/temp",
  packet_id = Some(1),
  payload = bytes.utf8("23.5"),
  properties = [],
})
match mqtt.encode_packet(mqtt.Mqtt50, pkt) {
  Ok(wire) -> match mqtt.decode_packet(mqtt.Mqtt50, wire, 0, limits) {
    mqtt.Decoded(_, next_off) -> next_off
    _ -> 0
  }
  Err(_) -> 0
}
```
