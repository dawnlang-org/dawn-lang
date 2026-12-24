# packages/net

Pure-Dawn zero-dependency IPv4/IPv6 address parsing and RFC 5952 canonical
formatting, `SocketAddr`, RFC 6890 address classification, CIDR arithmetic,
generic longest-prefix-match (LPM) routing tables (`RouteTable[T]`), and an
RFC 1035 DNS wire-protocol encoder/decoder with compression pointer loop
protection. Zero external dependencies, zero C FFI, and identical behavior
across Native, JVM, and WASI backends.

## Features

- **IPv4, IPv6, and `SocketAddr`**:
  - `Ipv4`, `Ipv6`, `IpAddr` (`V4` / `V6`), `SocketAddr`, `NetError`.
  - `parse_ipv4` (strictly rejecting leading zeros, overflow, and truncation),
    `format_ipv4`, `ipv4_to_u32`, `ipv4_from_u32`.
  - `parse_ipv6` (supporting `::` compression and embedded IPv4 such as
    `::ffff:192.0.2.1`) and RFC 5952 canonical `format_ipv6` (compressing the
    longest run of >= 2 zero hextets, breaking ties leftmost).
  - `parse_ip`, `format_ip`, `parse_socket_addr` (`127.0.0.1:8080`,
    `[2001:db8::1]:443`), `format_socket_addr`.
  - RFC 1918 / 4193 / 6598 / 6890 predicates: `is_loopback`, `is_private`,
    `is_link_local`, `is_multicast`, `is_unspecified`, `is_global`,
    `is_ipv4_mapped`, `to_ipv4_mapped`.
- **CIDR arithmetic and generic LPM routing table**:
  - `CidrV4`, `CidrV6`, `Cidr` (`Cidr4` / `Cidr6`), `parse_cidr`,
    `parse_cidr_strict` (requiring zero host bits), `format_cidr`,
    `cidr_network`, `cidr_broadcast_v4`, `cidr_contains`, `cidr_overlaps`,
    `cidr_supernet`, `cidr_split`.
  - `RouteTable[T]`: `new_route_table`, `route_insert`, `route_lookup`
    performing exact longest-prefix matching across `/0` through `/32` (IPv4)
    and `/0` through `/128` (IPv6).
- **RFC 1035 DNS wire-protocol codec**:
  - `DnsHeader`, `DnsQuestion`, `DnsRecord` (`RecA`, `RecAAAA`, `RecCNAME`,
    `RecTXT`, `RecMX`, `RecNS`, `RecPTR`, `RecRaw`), `DnsMessage`.
  - `encode_dns_message` (enforcing `<= 63` byte labels and `<= 255` byte
    names) and `decode_dns_message` (supporting RFC 1035 Section 4.1.4 name
    compression pointers with cycle detection and hop limits).

## Quick Example

```dawn
use net.{parse_cidr, parse_ip, new_route_table, route_insert, route_lookup}

pub fn match_route(ip_text: String) -> Result[Option[String], net.NetError] = {
  let c0 = parse_cidr("0.0.0.0/0")?
  let c1 = parse_cidr("10.20.0.0/16")?
  let tbl = route_insert(route_insert(new_route_table(), c0, "default"), c1, "corp")
  let ip = parse_ip(ip_text)?
  Ok(route_lookup(tbl, ip))
}
```
