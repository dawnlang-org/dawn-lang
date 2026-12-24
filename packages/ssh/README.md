# ssh

Pure-Dawn, zero-C OpenSSH key, `SSHSIG` signature, and RFC 4251 / RFC 4253
SSH-2.0 Sans-I/O wire protocol package built directly on `packages/sha2`.

## Highlights

- **RFC 4251 Binary Wire Types (`SshWriter` / `SshReader`)**:
  - Bounds-checked `byte`, `boolean`, `uint32`, `uint64`, `string`, canonical
    two's-complement `mpint` (section 5), and ASCII `name-list`.
- **OpenSSH `ssh-ed25519` Keys, Fingerprints, `authorized_keys`, and `known_hosts`**:
  - Binary key blob (`string "ssh-ed25519" || string pub32`), single-line
    `ssh-ed25519 <base64> [comment]` codec, and exact OpenSSH
    `SHA256:<unpadded-base64>` fingerprint matching `ssh-keygen -lf`.
  - `parse_authorized_keys` (comments, blank lines, optional key options) and
    `parse_known_hosts` / `match_known_host` (comma-separated hosts and
    `[host]:port`).
- **OpenSSH `SSHSIG` (`PROTOCOL.sshsig` v1)**:
  - `sign_sshsig_ed25519` and `verify_sshsig_ed25519` (supporting `sha512` and
    `sha256` message hashes) with 70-column PEM armor, verified bidirectionally
    against OpenSSH `ssh-keygen -Y sign` and `ssh-keygen -Y verify`.
- **RFC 4253 SSH-2.0 Sans-I/O Framing & `curve25519-sha256` Key Derivation**:
  - Version banner exchange (`SSH-2.0-...` with server prelude skipping and
    255-byte limit), incremental plaintext binary packet framing (4-byte
    minimum padding, block alignment, chunked `Incomplete` decoding), `KexInit`
    codec + algorithm negotiation, and RFC 4253 section 7.2 SHA-256 session key
    derivation (`'A'..'F'`).

## Quick Example

```dawn
use std/bytes
use ssh/ssh

fn sign_and_verify() -> Result[Bool, ssh.SshError] = {
  let seed = match bytes.from_hex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60") {
    None -> { return Err(ssh.SshError { kind = ssh.InvalidKey, message = "invalid hex" }) }
    Some(b) -> b
  }
  let pk = match ssh.ed25519_public_key_from_seed(seed) {
    Err(e) -> { return Err(e) }
    Ok(k) -> k
  }
  let msg = bytes.utf8("hello sshsig\n")
  let armored = match ssh.sign_sshsig_ed25519(seed, "dawn-test", msg) {
    Err(e) -> { return Err(e) }
    Ok(s) -> s
  }
  match ssh.verify_sshsig_ed25519(armored, pk, "dawn-test", msg) {
    Err(e) -> Err(e)
    Ok(_) -> Ok(true)
  }
}
```
