# GPU N15：融合混合精度 AdamW 优化器步（Fused Mixed-Precision AdamW）与三卡契约

> 状态：**current**。本文定义 Dawn GPU 端到端大模型训练闭环（`Forward -> Loss -> Backward -> Optimizer Step`）的优化器步算子家族：`adamw_step_record`（`trace6`，单趟完成 FP32 master weights、一阶矩 `m`、二阶矩 `v` 原地更新与低精度前向权重副本 `model_w` 同步写回）及其纯 FP32 无冗余副本伴生变体 `adamw_fp32_step_record`（`trace5`）。全套在零修改 `packages/tileir/`、`std/gpu.dawn`、`std/narrow.dawn`、`runtime/c/` 与 `.github/workflows/*.yml`、零 `atomicAdd`、100% 确定性前提下，实现 `sm_86` / `sm_90` / `sm_100` 全三卡 `LOCAL: 0, STACK: 0`、零重编动态超参、多步 FP64 Oracle、12 项设备负控、1 项域拒控与冷 L2 有效带宽对账契约。

## 1. 目标、零后端改动与端到端训练闭环

在 N1 至 N14 依次补齐前向与反向全部现代大模型核心算子后，混合精度 AdamW 优化器步是纯 Dawn Tile IR 端到端 GPU 训练循环的最后一块拼图。非融合实现（如逐张量调用多个 elementwise kernel 并单独执行 `model_w.copy_(master_w)`）每步需要 6 至 9 次全局内存往返，每参数搬运 80 至 112 字节；单趟融合将访存量直接压降至理论下界：

1. **混合精度 6 参融合核 `adamw_step_record`（`BF16` 模型权重 + `BF16` 梯度）**：读 `master_w`（4 B）+ `grad`（2 B）+ `exp_avg`（4 B）+ `exp_avg_sq`（4 B）= 14 B，写 `master_w`（4 B）+ `model_w`（2 B）+ `exp_avg`（4 B）+ `exp_avg_sq`（4 B）= 14 B，总流量精确 **28 B/param**（对比单次 `torch.optim.AdamW(fused=True)` 另加一次独立 `model_w.copy_(master_w)` 额外 6 B/param 与额外 launch，单核直出前向副本且彻底消除 stale weights）。
2. **纯 FP32 无冗余副本伴生核 `adamw_fp32_step_record`（`trace5`）**：当无独立低精度前向副本时，直接通过 `Out(F32, cells)` 原地读写 `master_w`，将 FP32 梯度的每参数流量从 6 参 `F32+F32` 的 32 B 压降至 **28 B/param**（读 16 B + 写 12 B，与 `torch.optim.AdamW(fused=True)` 流量齐平）；若传入 `BF16` 梯度则降至 **26 B/param**（读 14 B + 写 12 B）。
3. **零重编动态步级超参包 `hparams: In(F32, Whole)`**：将 8 个步级标量 `[lr, beta1, beta2, weight_decay, eps, inv_bc1, inv_bc2, grad_scale]` 打包入 32 字节设备缓冲，由宿主按 FP64 精确计算 `inv_bc1 = 1 / (1 - beta1^t)` 与 `inv_bc2 = 1 / (1 - beta2^t)` 后转 FP32 传入。Warmup、Cosine 学习率衰减、动态 loss scaling 与梯度裁剪系数变化均复用同一份静态 CUBIN，无需重新编译。
4. **库层多精度抽象与前端呈现约定**：库层参数化 `(model_dt, grad_dt)`，覆盖 `(BF16, BF16)`、`(F16, F16)`、`(BF16, F32)` 与 `(F32, F32)`；对外前端与基准主入口遵循 `fa-bf16-only` 默认呈现 `BF16`。既有 N1 至 N14 全部 golden、合约与台账逐字节保持不动。

## 2. 数学定义与参数槽位契约

### 2.1 单元素 FP32 更新方程（对齐 Loshchilov & Hutter 2019 与 PyTorch `AdamW`）

对每个有效参数下标 `i in [0, n)`，由 32 字节 `hparams[0..7]` 取出 8 个超参：

- `hp[0] = lr`（当前步学习率 `>= 0.0`）
- `hp[1] = beta1`（一阶动量衰减 `0.0 <= beta1 < 1.0`）
- `hp[2] = beta2`（二阶动量衰减 `0.0 <= beta2 < 1.0`）
- `hp[3] = weight_decay`（解耦权重衰减系数 `>= 0.0`）
- `hp[4] = eps`（数值稳定常数 `> 0.0`，典型 `1e-8`）
- `hp[5] = inv_bc1 = 1.0 / (1.0 - beta1^t)`（一阶偏差校正倒数；关闭时传 `1.0`）
- `hp[6] = inv_bc2 = 1.0 / (1.0 - beta2^t)`（二阶偏差校正倒数；关闭时传 `1.0`）
- `hp[7] = grad_scale`（梯度反缩放或全局裁剪系数，典型 `1.0` 或 `clip_coef / loss_scale`）

设备端全部算术在 FP32 中完成：

1. **梯度升精度与缩放**：`g = float32(grad[i]) * grad_scale`
2. **解耦权重衰减**：`w_dec = fma(-lr * weight_decay, master_w[i], master_w[i])`（`weight_decay == 0.0` 时位级保持原 `master_w[i]`，且与耦合 L2 正则严格区分：`g == 0` 时不污染一阶/二阶矩 `m`/`v`）
3. **一阶矩更新**：`m_new = fma(1.0 - beta1, g, beta1 * exp_avg[i])`
4. **二阶矩更新**：`v_new = fma(1.0 - beta2, g * g, beta2 * exp_avg_sq[i])`
5. **偏差校正与权重更新**：
   - `step_size = lr * inv_bc1`
   - `denom = sqrt(v_new * inv_bc2) + eps`（将 `inv_bc2` 留在 `sqrt(...)` 内部，等价于 `sqrt(v_new) / sqrt(1 - beta2^t) + eps`，避免一次额外除法与次正规数早下溢）
   - `w_new = w_dec - step_size * (m_new / denom)`
6. **状态与前向副本回写**：写回 `master_w[i] = w_new`、`exp_avg[i] = m_new`、`exp_avg_sq[i] = v_new`；6 参核同步写回 `model_w[i] = cast(w_new, model_dt)`（就近偶数舍入 RNE）。

### 2.2 核入口与参数槽位表

| 核入口 | `trace` | 参数槽位清单 | 启动网格 | 理论流量 |
| --- | --- | --- | --- | --- |
| `adamw_step_record` | `trace6` | `0: master_w Shared(F32)`, `1: model_w Out(M, cells([n], [bn]))`, `2: grad In(G, cells([n], [bn], PadZero))`, `3: exp_avg Shared(F32)`, `4: exp_avg_sq Shared(F32)`, `5: hparams In(F32, Whole)` | `[ceil_div(n, bn), 1, 1]` | `(BF16, BF16)` 28 B/param；`(BF16, F32)` 30 B/param；`(F32, F32)` 32 B/param |
| `adamw_fp32_step_record` | `trace5` | `0: master_w Out(F32, cells([n], [bn], PadZero))`, `1: grad In(G, cells([n], [bn], PadZero))`, `2: exp_avg Shared(F32)`, `3: exp_avg_sq Shared(F32)`, `4: hparams In(F32, Whole)` | `[ceil_div(n, bn), 1, 1]` | `(F32)` 28 B/param；`(BF16)` 26 B/param |

### 2.3 域守卫、32 位下标防溢出与非对齐尾块保护

1. **静态域守卫**：
   - `n > 0`；
   - `bn` 必须属于 `{128, 256, 512, 1024}`；
   - `n <= 2_147_483_647 - (bn - 1)`：精确守住 `I32` 偏移上限，确保末块最大 lane 索引 `block_id(0) * bn + (bn - 1)` 永不发生有符号 32 位整型回绕，同时支持超过 21 亿单张量参数（> 8.5 GB FP32 权重）。
2. **尾块掩码与金丝雀防护**：
   - 当 `n % bn != 0` 时，所有 `Shared(F32)` 缓冲（`master_w`、`exp_avg`、`exp_avg_sq`）均以 `valid = lt_i(lanes(base, [bn]), i_const(n))` 保护 `load(..., mask = Some(valid), pad = Some(zero))` 与 `store(..., mask = Some(valid))`，确保越界尾槽既不读脏数据、也绝不覆盖缓冲尾后的相邻内存；
   - `grad` 与 `model_w`（以及 5 参核的 `master_w`）通过 `cells([n], [bn])` 的 `PartitionView` 硬件谓词自动补零与截断。

## 3. 三卡分块计划与寄存器预算

| 架构 | 6 参融合核默认 `bn` | 5 参纯 FP32 核默认 `bn` | 实测设计与寄存器考量 |
| --- | --- | --- | --- |
| `Sm100` | `512` | `512` | 每 CTA 512 元素 F32 瓦片（2 KiB），高访存并发且实测 `LOCAL: 0, STACK: 0` |
| `Sm90` | `256` | `512` | 经 H200 冷 L2 实卡扫频：`fused6` 在 `bn = 256` 仅占 32 寄存器（100% 满占有率），`bf16_128m` 达 `4,138.3 GB/s`（优于 `bn = 512` 的 `3,900.5 GB/s` / 51 regs 与 `bn = 1024` 的 `3,849.8 GB/s` / 66 regs）；`fp32_5` 因 `master_w` 走 `PartitionView` / TMA，在 `bn = 512`（48 regs）以 2 KiB TMA 事务达 `4,186.8 GB/s`（优于 `bn = 256` 的 `3,995.5 GB/s`） |
| `Sm86` / `Generic` | `256` | `256` | 控制 Ampere 单 CTA 寄存器占用（32 至 38 regs），确保全三卡 `LOCAL: 0, STACK: 0` |

## 4. 8 组 Golden、独立 FP64 Oracle 与 12 项设备负控

### 4.1 8 组新 Golden（三架构 `LOCAL: 0, STACK: 0`，零变动既有 Golden）

| # | Golden 名称 | 核入口 | 参数量 `n` | 精度 `(model_dt, grad_dt)` | 覆盖目标 |
| --- | --- | --- | --- | --- | --- |
| G1 | `adamw_f32_n256` | `adamw_step_record` | `256` | `(F32, F32)` | FP32 整块精确锚点 + 首步强偏差校正 |
| G2 | `adamw_bf16_n1024` | `adamw_step_record` | `1024` | `(BF16, BF16)` | 标准 LLM 混合精度（整块多 CTA） |
| G3 | `adamw_bf16_tail_n777` | `adamw_step_record` | `777` | `(BF16, BF16)` | 非 2 次幂尾块 + `valid` 写掩码与 `grad_scale` |
| G4 | `adamw_bf16_f32g_n513` | `adamw_step_record` | `513` | `(BF16, F32)` | FP32 梯度累积 + BF16 权重副本 + 单元素尾块 |
| G5 | `adamw_f16_n512` | `adamw_step_record` | `512` | `(F16, F16)` | 库层 `F16` 抽象覆盖 |
| G6 | `adamw_bf16_sm90_n16384` | `adamw_step_record` | `16384` | `(BF16, BF16)` | `Sm90` 默认 `bn = 256`（32 寄存器满占有率）计划与大张量 |
| G7 | `adamw_fp32_5arg_n1024` | `adamw_fp32_step_record` | `1024` | `F32`（5 参） | 纯 FP32 无冗余副本写回（28 B/param） |
| G8 | `adamw_fp32_5arg_tail_n777` | `adamw_fp32_step_record` | `777` | `BF16`（5 参） | 5 参核 `BF16` 梯度 + 非对齐尾块（26 B/param） |

### 4.2 独立 FP64 Oracle（`scripts/tile-gpu-diff/adamw_diff.dawn`）

逐元素按 FP64 数学定义独立演进 `(master_w, exp_avg, exp_avg_sq, model_w)` 并核对全套输出缓冲与尾后 1024 元素哨兵金丝雀字节（覆盖全部合法 `bn <= 1024` 尾块）：

1. **首步强偏差校正与两趟位级确定性**（`a_f32_n256 step1-f32`）：`t=1, b1=0.9, b2=0.999`（`inv_bc1=10, inv_bc2=1000`），验证 FP32 `master_w`/`m`/`v`/`model_w` 误差 `<= 1e-5` 且两次独立运行逐比特一致。
2. **零梯度纯解耦衰减与防 `0/0` NaN**（`a_f32_n256 zero-grad-decay`）：`grad = 0, m = 0, v = 0, wd = 0.1`，验证 `w_new = w * (1 - lr * wd)`、`m_new = 0`、`v_new = 0` 且零 NaN。
3. **零权重衰减退化为标准 Adam**（`a_f32_n256 zero-wd-adam`）：`wd = 0.0`，验证衰减路径归零。
4. **单 CUBIN 连续 5 步动态超参演进**（`a_bf16_n1024 multistep-5`）：每步改变 `lr`（Cosine 退火）与 `inv_bc1`/`inv_bc2`，验证零重编复用、`Shared` 原地持久更新与多步误差不发散。
5. **极小梯度防 stale weights 连续 10 步累积**（`a_bf16_n1024 stale-weight-10`）：单步增量低于 `0.5 ULP(BF16)`，验证 FP32 `master_w` 忠实累积并在跨过 BF16 中点后精确翻转 `model_w`。
6. **非对齐尾块金丝雀 + `grad_scale = 0.25`**（`a_bf16_tail_n777 tail-gs025` 与 `a_bf16_f32g_n513 tail-plus1`）：在 4 个输出/原地缓冲尾后均填入 1024 个哨兵值，验证 0 个越界写。
7. **库层 `F16` 混合精度与 5 参纯 FP32 伴生核多步对账**（`a_f16_n512 f16-multistep-3` 与 `a_fp32_5arg_n777 fp32-5arg-tail`）。

### 4.3 12 项设备负控与 1 项静态域拒控

| # | 类别 | 负控名 | 注入故障 | 击杀机理 |
| --- | --- | --- | --- | --- |
| 1 | 衰减 | `adamw-drop-weight-decay` | 跳过 `fma(-lr*wd, w, w)` 直接返回 `w` | `wd > 0` 用例打红，`zero-wd-adam` 保持绿 |
| 2 | 衰减 | `adamw-coupled-l2` | 把 `wd * w` 混入梯度 `g`（耦合 L2 正则） | `zero-grad-decay` 与 `step1-f32` 打红，`zero-wd-adam` 绿 |
| 3 | 校正 | `adamw-drop-bc1` | 省略 `inv_bc1` 乘法 | `step1-f32`（`inv_bc1=10`）打红，`zero-grad-decay` 绿 |
| 4 | 校正 | `adamw-drop-bc2` | 省略 `inv_bc2` 乘法 | `step1-f32`（`inv_bc2=1000`）打红，`zero-grad-decay` 绿 |
| 5 | 分母 | `adamw-drop-sqrt` | 省略 `sqrt(...)` 直接用 `v_hat + eps` | `step1-f32` 与 `multistep-5` 打红，`zero-grad-decay` 绿 |
| 6 | 分母 | `adamw-drop-eps` | 分母省略 `+ eps` | `zero-grad-decay` 触发 `0/0` 非有限值打红 |
| 7 | 缩放 | `adamw-drop-grad-scale` | 忽略 `hparams[7]` (`grad_scale`) | `tail-gs025`（`gs=0.25`）打红，`step1-f32`（`gs=1.0`）绿 |
| 8 | 动量 | `adamw-swap-betas` | 互换 `beta1` 与 `beta2` | `step1-f32` 与 `multistep-5` 打红，`zero-grad-decay` 绿 |
| 9 | 状态 | `adamw-skip-m-store` | `exp_avg` 写回旧 `m` 而非 `m_new` | `step1-f32` 与 `multistep-5` 打红，`zero-grad-decay` 绿 |
| 10 | 状态 | `adamw-skip-v-store` | `exp_avg_sq` 写回旧 `v` 而非 `v_new` | `step1-f32` 与 `multistep-5` 打红，`zero-grad-decay` 绿 |
| 11 | 副本 | `adamw-skip-model-sync` | `model_w` 写回旧 `w` 而非 `w_new` | `multistep-5` 打红，5 参核 `fp32-5arg-tail` 保持绿 |
| 12 | 尾块 | `adamw-drop-tail-mask` | 移除 `Shared` 写掩码 `mask = Some(valid)` | `tail-gs025` 与 `tail-plus1` 尾后金丝雀遭篡改打红，整块 `multistep-5` 保持绿 |
| S1 | 静态 | `adamw-invalid-domain-reject` | `n <= 0`、`n` 触发 `I32` 尾块溢出、`bn` 非 `{128,256,512,1024}` | 录制期 panic 拒绝 |

## 5. 三卡实测台账与冷 L2 有效带宽

所有三卡均通过 L0-b 独立家族源 `scripts/tile-golden/families/adamw/kernels.dawn`（`family=19b187896d20`）完成增量录账，全部可运行工作负载均达到 `LOCAL_SIZE_BYTES = 0`（寄存器 `32` 至 `52` 个）。RTX 3080 (`sm_86`) 显存上限为 `10 GiB`，在多份对比缓冲并存下 `128M` 参数组超出物理显存，故通过 `--max-n 67108864` 诚实跳过两项 `128M` 用例，其余 5 项全量实测通过；H200 与 B200 全 7 项（含 `128M`）完整实测通过。

| 设备 | 架构 | 驱动 / `tileiras` | 台账结果 | 12 项设备负控 | 峰值冷 L2 有效带宽与相对 PyTorch 加速（`rounds=15`） |
| --- | --- | --- | --- | --- | --- |
| NVIDIA RTX 3080 | `sm_86` | `617.42` / `13.5.37` | `pass` (`9/9 cases`, `base=75752c9e1b43`, `family=19b187896d20`) | `12/12` 硬红（0 SKIP） | `fp32_5arg_16m` 达 `819.2 GB/s`（`1.03x` fused / `3.15x` eager）；`bf16_64m` 达 `814.8 GB/s`（`1.65x` fused / `3.94x` eager）；`128M` 因 `10 GiB` 显存上限跳过 |
| NVIDIA H200 | `sm_90` | `580.95.05` / `13.5.37` | `pass` (`9/9 cases`, `base=0515d76db3ef`, `family=19b187896d20`) | `12/12` 硬红（0 SKIP） | `fp32_5arg_128m` 达 `4,188.9 GB/s`（`1.24x` fused / `3.08x` eager）；`bf16_128m` 达 `4,136.5 GB/s`（`1.81x` fused / `3.66x` eager）；`bf16_1m` 达 `6.00x` fused |
| NVIDIA B200 | `sm_100` | `580.159.04` / `13.5.37` | `pass` (`9/9 cases`, `base=d07db2cbb5df`, `family=19b187896d20`) | `12/12` 硬红（0 SKIP） | `fp32_5arg_128m` 达 `6,241.5 GB/s`（`1.37x` fused / `2.83x` eager）；`bf16_128m` 达 `6,086.6 GB/s`（`2.09x` fused / `3.51x` eager）；`bf16_1m` 达 `4.22x` fused |

三卡全工作负载冷 L2 有效带宽实测明细（`28 B/param`，`LOCAL_SIZE_BYTES = 0`）：

| 工作负载 | RTX 3080 (`sm_86`, `bn=256`) | H200 (`sm_90`, `bn=256/512`) | B200 (`sm_100`, `bn=512`) |
| --- | --- | --- | --- |
| `bf16_1m` (`1M`) | `39.9 us` / `735.2 GB/s` (`1.79x` fused) | `13.4 us` / `2,189.7 GB/s` (`6.00x` fused) | `13.3 us` / `2,200.2 GB/s` (`4.22x` fused) |
| `bf16_16m` (`16M`) | `574.5 us` / `817.7 GB/s` (`1.48x` fused / `4.43x` eager) | `118.8 us` / `3,955.8 GB/s` (`1.73x` fused / `3.81x` eager) | `85.0 us` / `5,529.2 GB/s` (`1.71x` fused / `3.01x` eager) |
| `bf16_64m` (`64M`) | `2,306.1 us` / `814.8 GB/s` (`1.65x` fused / `3.94x` eager) | `456.4 us` / `4,117.0 GB/s` (`1.85x` fused / `3.68x` eager) | `310.3 us` / `6,056.1 GB/s` (`2.15x` fused / `3.55x` eager) |
| `bf16_128m` (`128M`) | 跳过（`10 GiB` 显存上限） | `908.5 us` / `4,136.5 GB/s` (`1.81x` fused / `3.66x` eager) | `617.4 us` / `6,086.6 GB/s` (`2.09x` fused / `3.51x` eager) |
| `fp32_5arg_16m` (`16M`) | `573.4 us` / `819.2 GB/s` (`1.03x` fused / `3.15x` eager) | `118.0 us` / `3,980.5 GB/s` (`1.30x` fused / `3.18x` eager) | `81.9 us` / `5,734.4 GB/s` (`1.06x` fused / `2.41x` eager) |
| `fp32_5arg_64m` (`64M`) | `2,306.1 us` / `814.8 GB/s` (`1.17x` fused / `3.49x` eager) | `449.6 us` / `4,179.1 GB/s` (`1.30x` fused / `3.11x` eager) | `305.1 us` / `6,157.7 GB/s` (`1.41x` fused / `2.85x` eager) |
| `fp32_5arg_128m` (`128M`) | 跳过（`10 GiB` 显存上限） | `897.1 us` / `4,188.9 GB/s` (`1.24x` fused / `3.08x` eager) | `602.1 us` / `6,241.5 GB/s` (`1.37x` fused / `2.83x` eager) |

## 6. 不做的（理由）

1. **不在 N15 引入 AMSGrad（`max_exp_avg_sq`）**：需额外占用第 7 个设备缓冲槽（超出 `trace6` 需扩 `trace7`），且现代 LLM 训练（Llama / Qwen / DeepSeek）几乎全部采用标准解耦 AdamW（`amsgrad=False`）。
2. **不在 N15 引入 Multi-Tensor 二级指针数组（foreach list-of-tensors）**：现代分布式训练（FSDP2 / Megatron-Core `DistributedOptimizer`）已将参数展平为连续扁平分桶（Flat Parameter Buffer），1D 连续大缓冲无需二级指针间接寻址即可吃满 HBM 带宽。
3. **不在 N15 引入随机舍入（Stochastic Rounding）或 8-bit 量化优化器状态**：随机舍入依赖设备端 PRNG 状态与种子契约，8-bit 状态属压缩优化器专项，留待 N18 之后独立立项，保持 N15 语义与标准 FP32-master AdamW 100% 精确对齐。
