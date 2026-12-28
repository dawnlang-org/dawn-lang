# JVM 后端冻结、归档与后缀 `!` 复审政策

> 状态：**current**（公开退役与归档边界政策，与 `docs/spec.md` §9 同步生效）。

本文档公布 Dawn JVM 后端、`use java` 互操作、`selfhost/src/jvm/`、Java 类型解析 LSP 与后缀 `!` 运算符的冻结边界、归档路径以及六道退出门槛。**本文档仅确立公开政策与退出门槛，本身不删除任何现有实现代码。**

---

## 1. 冻结与 `jvm-final` 归档范围

自 `v0.110.0` 起，Dawn 源码检出与默认发布通道均已运行在原生 C 后端与原生 `seq5` 自举链上，JVM 后端正式进入**冻结（Freeze）**阶段：

1. **停止新增特性**：`docs/spec.md` §9（Java 互操作）不再新增语法、类型映射、反射桥接或构建能力；期间仅修复影响现有门禁与发布的缺陷。
2. **永久归档标签 `jvm-final`**：当下文六道硬性门槛全部达标后，项目将切出最后一个双后端全绿发布版本，并在该提交打上不可变归档标签 `refs/tags/jvm-final`（复现与考古路径完全沿用最初 Kotlin 编译器归档标签 `kotlin-final` 的做法）。
3. **归档移出边界**：在 `jvm-final` 之后的正式退役批次中，将从主线移出：
   - 编译器 JVM 后端（`selfhost/src/jvm/`）及非 JVM 模块中的 `use java` / `TJavaCall` / `jsig` / `jreflect` 路径；
   - JVM 专用库包 `packages/web-jvm/`；
   - 语言服务（`selfhost/src/lsp/`）中的 Java 类型解析、Java 类补全与 `JsigLease` 路径（纯 Dawn 原生 `dawnc lsp` 全量保留，VS Code 扩展将在 `0.1.8` 移除 `DAWN_SEED_CHAIN=jar` 与 `java -jar` 推荐配置，统一转向原生 `dawnc lsp`）；
   - `docs/spec.md` §9 正文将整体移入 `docs/history/` 留档，并清理跨章残留引用。

---

## 2. 六道硬性退出门槛（未全部达成不摘除主线 JVM 后端）

在满足以下全部六道可验证门槛前，主线不删除 JVM 后端与双后端门禁：

| 门槛 | 要求 | 验收标准 |
|---|---|---|
| **Gate 1：Playground 零 JDK 原生化** | 在线 Playground 的 `/run`、`/check`、`/compile`（含 C、Core IR 与 Tile IR 视图）与部署工具完全脱离 JDK 与 JAR。 | 零 JDK 环境下全量 Playground 合约测试通过，线上服务以原生 `dawnc` 与原生 runner 稳定运行。 |
| **Gate 2：消费者与门禁清单去 JVM 化** | 清理 `scripts/seed-consumers.json` 中的非 JVM 专属默认 `DAWN_SEED_CHAIN=jar` 依赖，共享门禁、差分与工具脚本全部切至原生 `dawnc` 或独立无 JDK 基准。 | `seed-consumers.json` 仅余随 `selfhost/src/jvm/` 一同退场的纯 JVM 专属条目。 |
| **Gate 3：原生 `S -> A -> B -> C` 独立信任链与无 JDK 回滚演练** | 原生发布流水线不再依赖 JAR 参考链，具备完整校验、独立资格证明与无 JDK 回滚路径。 | 原生发布流与回滚演练在零 JDK 环境下闭环通过，并确立 `jvm-final` 归档标签流程。 |
| **Gate 4：双 C 编译器交叉验真替代双 JDK 验真** | 使用两套独立 C 编译器（固定 `clang-18` 与 `gcc-13`）对原生自举链执行四重数学等价校验：`B_clang == C_clang`、`B_gcc == C_gcc`、`emit_C(B_clang) == emit_C(B_gcc)` 以及跨编译器互编闭环（`clang(emit_C(B_gcc)) == B_clang` 且 `gcc(emit_C(B_clang)) == B_gcc`）。 | `scripts/dual-cc-fixpoint.sh` 在 `JAVA_HOME=/nonexistent` 下零字节差异全绿。 |
| **Gate 5：真实生产后端纯原生连续稳定运行** | 真实生产服务在纯原生 ELF 构建下连续稳定运行满 14 个自然日且无原生归因故障。 | 连续 14 天运行观察窗零崩溃、零内存异常回退记录。 |
| **Gate 6：公开政策公示与后缀 `!` 复审** | 冻结 `docs/spec.md` §9、发布本政策文档、同步中英文 `README` 公告，并公示后缀 `!` 进入 Dawn 1.0 去留复审。 | 文档检查门禁全绿，公告对外可查。 |

---

## 3. 后缀 `!`（`Option` 解包）进入 Dawn 1.0 移出复审

`docs/spec.md` §8.1 明确说明后缀 `!` 存在的历史理由是 §9.2 的 Java 引用空值包装：绝大多数 JDK 方法在类型上返回 `Option[T]` 却极少为 `null`，导致调用点需要频繁解包。

对全仓 `.dawn` 源码的静态盘点显示（排除 `selfhost/src/embed/`、字符串、注释、`!=` 与效果行 `!E`）：

- 全仓共 `150` 处后缀 `!`（分布在 `7` 个文件）；
- 其中 **`144 / 150`（`96.0%`）** 位于 JVM/Java 互操作专属代码（`packages/web-jvm/src/server.dawn` 占 `131` 处，`examples/interop/interop.dawn` 占 `13` 处）；
- 标准库（`std/`）、Playground 与全部其余 100+ 原生包的使用次数为 **`0`**（剩余 `6` 处为编译器 JVM/包命令内部及站点词法高亮测试）。

因此，后缀 `!` 自本政策发布起正式进入 **Dawn 1.0 移出复审期**，计划在 `jvm-final` 归档后、Dawn 1.0 冻结前正式移出语法，使 `!` 在全语言中严格专属于效果行（`!E`）与不等号（`!=`）。新代码与迁移代码请统一改用：

- 显式带说明的断言解包：`expr.expect("reason")`；
- 显式早退分支或模式匹配：`match expr { Some(x) -> ..., None -> ... }`（以及后续早退解构绑定 `let Some(x) = expr else { panic("reason") }`）。

---

## 4. 不做的事项

- **本政策阶段不删除任何 JVM 后端源码或门禁**：在 Gate 1 至 Gate 5 全部完成并验收前，主线继续保留双后端构建与测试。
- **不引入向后兼容的旧 `use java` 运行时垫片**：`jvm-final` 之后的纯原生编译器不再提供 JVM 桥接层；需要 Java 生态互操作的既有代码可长期固定在 `jvm-final` 标签版本构建。
