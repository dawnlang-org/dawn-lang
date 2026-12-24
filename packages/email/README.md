# email

Pure-Dawn, zero-dependency RFC 5322 / RFC 2045 / RFC 2047 MIME email encoder and parser plus Sans-I/O RFC 5321 SMTP protocol primitives with strict CRLF header-injection defense.

## Overview

`email/email` operates with zero external dependencies and zero C FFI, producing byte-identical outputs across Native, ASan/UBSan, and JVM targets:

- **RFC 5322 Addresses & Headers**: `Mailbox`, `Header`, `validate_addr_spec`, `parse_mailbox`, `parse_mailbox_list`, `format_mailbox`, `encode_header_value` (RFC 2047 `=?UTF-8?B?...?=` / `=?UTF-8?Q?...?=` encoding and 78-column folding), and `decode_rfc2047` (both `B` and `Q` encoded-words). Rejects any raw `\r` or `\n` in header names, header values, or addresses to block header-injection attacks.
- **RFC 2045 Transfer Encodings & MIME Trees**: `encode_qp` / `decode_qp` (76-byte soft line breaks `=\r\n` and trailing space/tab `=20`/`=09` escaping), `encode_mime_base64` / `decode_mime_base64` (76-column CRLF folding), `Attachment`, `EmailMessage`, `ParsedEmail`, `MimePart`, `build_message(msg, boundary_seed)` (automatically emits single `text/plain`, `multipart/alternative`, or `multipart/mixed` without ever leaking `Bcc` headers), and depth-bounded `parse_message(raw, max_depth)`.
- **Sans-I/O RFC 5321 SMTP Primitives**:
  - Transparency dot-stuffing (section 4.5.2): `smtp_dot_stuff` and `smtp_dot_unstuff`.
  - Incremental multi-line reply parser: `SmtpReply`, `SmtpReplyDecode`, `parse_smtp_reply(buf, offset)` (distinguishing `250-` continuation lines from `250 ` terminal lines), and `parse_ehlo_capabilities(reply)` (`SmtpCapabilities` for `STARTTLS`, `SIZE`, `8BITMIME`, `SMTPUTF8`, and `AUTH` mechanisms).
  - Injection-safe command encoders: `smtp_cmd_ehlo`, `smtp_cmd_starttls`, `smtp_cmd_auth_plain` (RFC 4616 `\0user\0pass` Base64), `smtp_cmd_mail_from`, `smtp_cmd_rcpt_to`, `smtp_cmd_data`, `smtp_cmd_rset`, `smtp_cmd_quit`.

## Quick Example

```dawn
use email/email
use std/bytes

let sender = email.Mailbox { display_name = Some("Dawn Bot"), addr_spec = "bot@example.org" }
let recipient = email.Mailbox { display_name = Some("Alice"), addr_spec = "alice@example.org" }
let msg = email.EmailMessage {
  from = sender,
  to = [recipient],
  cc = [],
  bcc = [],
  reply_to = None,
  subject = "Hello from Dawn",
  date = Some("Thu, 24 Dec 2026 10:00:00 +0000"),
  message_id = Some("<msg-1@example.org>"),
  extra_headers = [],
  text_body = Some("Plain text body."),
  html_body = Some("<p>HTML body.</p>"),
  attachments = [],
}
let raw = email.build_message(msg, "boundary-001")
```
