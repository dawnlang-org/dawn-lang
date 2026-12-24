# 数学、科学计算与数据分析包设计索引

> 状态：**current**

| 文档 | 生命周期 | 说明 |
|---|---|---|
| [pkg-math-design.md](../pkg-math-design.md) | current | 纯 Dawn 零依赖任意精度数学包 `packages/math`（`math/math`）：采用基数 $2^{30}$ 无符号小端 limb 布局（零 UBSan 有符号溢出、Native/JVM/WASI 逐位一致），提供 `BigInt`（十进制与十六进制编解码、大端字节互转、Knuth Algorithm D 除余、有界幂、位移、`gcd`/`lcm`/`ext_gcd`、256/512 位 `mod_pow`/`mod_inv` 与 12 基确定性 Miller-Rabin 素性检验）、自动约分正分母有理数 `BigRat` 与精确十进制定点数 `Decimal`（科学计数法解析与 `RoundHalfUp`/`RoundHalfEven`/`RoundTrunc` 舍入，保证 `0.1 + 0.2 == 0.3`），Native/JVM/ASan 全绿。 |
