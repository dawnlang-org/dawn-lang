# packages/noise 设计说明

> 状态：current。基于 `packages/sha2` 的纯 Dawn 零 C Noise Protocol Framework（Revision 34）加密握手与安全传输基础包设计。

## 定位与目标

`packages/noise` 直接复用主干 `packages/sha2` 提供的 X25519、ChaCha20-Poly1305、SHA-256 与 HMAC-SHA256，以零 C FFI、纯值 Sans-I/O 方式实现 Noise Protocol Framework Revision 34（套件 `25519_ChaChaPoly_SHA256`），面向 WireGuard 风格隧道、libp2p 节点认证、内网点对点加密信道与确定性安全协议测试：

1. **三层标准状态机（严格对齐 Noise Spec §5）**：
   - **`CipherState`**：维护 32 字节密钥 `k` 与单调递增 64 位 Nonce `n`，按 §4.1 构造 12 字节 `0x00000000 || LE64(n)` 调用 ChaCha20-Poly1305 执行 `encrypt_with_ad` / `decrypt_with_ad`（解密鉴权失败绝不递增 `n`，防止重放或伪造报文破坏同步）；按 §4.2 实现 `rekey()`（使用 `maxnonce = 2^64 - 1` 加密 32 个零字节并截取前 32 字节更新密钥，保留 `n` 不变）。
   - **`SymmetricState`**：实现 `initialize_symmetric`（协议名 `<= 32` 字节右侧补零，否则取 `SHA-256(protocol_name)`）、`mix_key`（2 输出 Noise HKDF）、`mix_hash`、`mix_key_and_hash`（3 输出 Noise HKDF 用于 PSK 混合）、`encrypt_and_hash`、`decrypt_and_hash` 与 `split()`。
   - **`HandshakeState` 与 `TransportSession`**：完整实现全部 12 种基本交互握手模式（`NN`、`NK`、`NX`、`KN`、`KK`、`KX`、`XN`、`XK`、`XX`、`IN`、`IK`、`IX`）以及预共享密钥模式 `IKpsk2`（WireGuard 同款）与 `XXpsk3`。
2. **严格 Fail-Closed 安全边界**：
   - 强制单消息上限 `MAX_MESSAGE_LEN = 65535`（含 16 字节 Poly1305 标签）。
   - 严格遵循 RFC 7748 §6.1 拒绝全零 X25519 共享密钥，阻断低阶点攻击。
   - 强制发起方/响应方轮次顺序，握手未完成禁止 `into_transport`，完成后禁止再调用握手收发；支持 `prologue` 绑定与 PSK 双向混入（含 Noise §9.2 规定的 PSK 模式在 `e` 令牌额外调用 `MixKey(e.public_key)`）。
   - 达到 Nonce 安全上限（`2^63 - 1`）即刻拒绝加密并要求上层重建会话，在有符号 64 位 `Int` 下杜绝整数溢出与 `maxnonce` 冲突。
3. **跨实现逐字节验真**：支持显式注入临时私钥 `e`，已与独立 Python `cryptography`（OpenSSL 后端 X25519 + ChaCha20Poly1305 + HMAC-SHA256）在 `NN`、`XX`、`IK`、`IKpsk2`、`XXpsk3` 上完成握手密文、`handshake_hash`、传输密文与 `rekey()` 后密文的逐字节对拍。

## 关键取舍

- **聚焦 `25519_ChaChaPoly_SHA256` 单一现代黄金套件**：该套件同时覆盖 WireGuard、libp2p 与绝大多数现代安全隧道，且 100% 复用 `packages/sha2` 中已经过 RFC 7748 / RFC 8439 / ASan+UBSan 验证的原语，无需引入 AES-GCM 或 BLAKE2s 额外依赖。
- **纯值不可变状态转换**：`write_message`、`read_message`、`transport_encrypt`、`transport_decrypt` 与 `rekey` 均返回新状态值，便于在 Dawn 无共享内存多核域与确定性单元测试中安全推进。
- **显式注入密钥而非隐藏 CSPRNG 副作用**：将密钥生成与随机源留在外层调用方，保证核心协议库零 OS 副作用且可 100% 重放官方测试向量。

## 不做的（理由）

- **不做网络传输分帧（如 2 字节大端长度前缀 TCP 读循环）与 UDP 滑动窗口防重放位图**：传输层帧定界与乱序容忍策略因 TCP/UDP/QUIC 载体而异，应由上层组合 `std/net` 与 `packages/noise` 实现。
- **不做 Noise Pipes / Fallback（`XXfallback`）与多密码套件协商（AESGCM / BLAKE2b / X448）**：首版聚焦 12 种基础交互模式与 `IKpsk2`/`XXpsk3` 核心 PSK 模式，保持状态机简洁与零额外密码依赖。
