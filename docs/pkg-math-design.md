# `packages/math` 纯 Dawn 零依赖任意精度大整数、精确有理数与十进制定点数设计

> 状态：current（2026-12-24）

## 1. 背景与目标

密码学数论运算（RSA/DH 模幂、模逆元、Miller-Rabin 素性检验）、金融计费（彻底消除二进制浮点 `0.1 + 0.2 != 0.3` 舍入误差）与精确符号计算均需要任意精度算术基础包。此前仓库仅有 64 位整数与 IEEE-754 浮点标准库。

`packages/math`（模块 `math/math`）以 100% 纯 Dawn、零外部依赖、零 C FFI 提供 `BigInt`、`BigRat` 与 `Decimal`，在 Native、JVM 与 WASI 三端语义一致且 UBSan 零溢出。

## 2. 核心设计

### 2.1 基数 `2^30` 任意精度 `BigInt` 与数论原语

- **零溢出肢体布局**：采用小端无符号 30 位肢体（基数 `2^30 = 1,073,741,824`），任意两肢体乘积加进位严格小于 `2^61 < 2^63 - 1`，在 Dawn 有符号 64 位 `Int` 上天然零 UBSan 有符号溢出，同时让移位、大端字节序编解码与十六进制互转保持高效。
- **Knuth Algorithm D 除法**：单肢体除数走 O(N) 快速路径，多肢体除数采用归一化 30 位 Knuth Algorithm D（工作区以 `Map[Int, Int]` 维护 O(1) 索引更新），除零 fail-closed 返回 `DivisionByZero`；`bi_pow` 校验非负指数与上限以防内存炸弹。
- **数论与素性检验**：提供 `bi_gcd`、`bi_lcm`、迭代扩展欧几里得 `bi_ext_gcd`（满足 `a*x + b*y == g`）、二进制平方乘 `bi_mod_pow`（轻松支持 256/512 位 RSA/DH 级运算）、`bi_mod_inv` 以及 12 素基确定性 Miller-Rabin `bi_is_probable_prime`（精确覆盖全部 64 位整数与大素数，精准拦截 Carmichael 伪素数）。

### 2.2 精确有理数 `BigRat`

- 所有构造与算术运算后自动按 `bi_gcd` 约分并保持分母严格为正（零值规范为 `0/1`），提供 `rat_new`、`rat_from_int`、`rat_add`、`rat_sub`、`rat_mul`、`rat_div`、`rat_cmp` 与 `rat_to_string`。

### 2.3 金融级十进制定点数 `Decimal`

- 以 `(unscaled: BigInt, scale: Int)`（`scale >= 0`）无损表示任意精度十进制小数。
- `dec_parse` 支持正负号、小数点与科学计数法（如 `1.25e-4`），对指数绝对值施加上限防炸弹；`dec_add`/`dec_sub`/`dec_mul` 精确对齐标度无损计算；`dec_div_scale` 与 `dec_round` 精确比较 `2 * |rem|` 与 `|den|` 实现 `RoundHalfUp`、`RoundHalfEven`（银行家舍入）与 `RoundTrunc`。

## 3. 验证概况

本包全部验证均在纯本机 CPU、零外部依赖与零 C FFI 下完成：

- Native `./bin/dawn test packages/math`、JVM `DAWN_SEED_CHAIN=jar ./bin/dawn test packages/math` 与 ASan+UBSan+LSan（`./scripts/native-asan-tests.sh packages/math`，0 泄漏 0 UB）全部通过，覆盖 `100!` 158 位精确验证、256 位 RSA 模幂加解密往返、贝祖等式与模逆、Carmichael 伪素数拒识、调和级数精确求和、`0.1 + 0.2 == 0.3` 与银行家舍入矩阵及全部负控；
- `./bin/dawn fmt packages/math --check`、`./bin/dawn test site`、`scripts/pub-doc-check.py`、`scripts/doc-check.py`、26 包清单锁（`site/java-metadata.lock.json` 与 `scripts/native-cli-contract/doc_metadata.py`）与 `scripts/tile-gpu-diff/inputs.py`（`8ee268ec8ce5` 零漂移）全部通过。

## 4. 不做的（理由）

- **不实现 Karatsuba / NTT 大数乘法**：基础包面向 256 至 4096 位密码学、有理数与金融计费场景，基数 `2^30` 教科书乘法已足够快且代码简洁易审；百万位级计算可留作独立扩展。
- **不引入无界精度十进制无限循环除法**：`Decimal` 除法要求显式传入目标小数位与舍入模式（`dec_div_scale`），避免如 `1 / 3` 隐式截断引入未声明精度损失。
- **不将 `BigInt` 暴露为恒定时间密码学大数引擎**：`bi_mod_pow` 等原语采用常规分支实现，面向通用数论、教学与协议原型，生产级防侧信道密钥运算应使用恒定时间原语。
