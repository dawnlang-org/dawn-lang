# R2-S1：内嵌清单（`embed/manifest.dawn`）与 `share/dawn` 整树校验设计

> 状态：**current**

## 1. 背景与目标

当前自举编译器将 `std/` 全部源码与 `runtime/c/` 全部 C/H 源码以字符串常量形式编译进 `selfhost/src/embed/stdsrc.dawn` 与 `selfhost/src/embed/rtsrc.dawn`（合计约 1.71 MB Dawn 源码），导致每次自举重建都要重新词法分析、类型检查、Core 降级、C 发射与编译这两份静态大表。

彻底卸载 `stdsrc.dawn` / `rtsrc.dawn` 必须分两阶段推进，避免破坏现行单文件 `dawnc` 二进制与既定 `v0.110.0` 双链自举种子：

- **Stage 1（R2-S1，本文）**：
  1. 引入确定性生成器 [scripts/gen-embed-manifest.py](../scripts/gen-embed-manifest.py)（支持 `--check` 与 `--print-hashes`），生成轻量级校验清单 [selfhost/src/embed/manifest.dawn](../selfhost/src/embed/manifest.dawn)（实测约 5.3 KB，记录 `std/` 全部 33 个受管文件与 `runtime/c/` 全部 11 个受管文件的规范相对路径、逐文件 SHA-256、整树 SHA-256 与联合 bundle SHA-256）。
  2. 在驱动层新增 [selfhost/src/driver/share.dawn](../selfhost/src/driver/share.dawn)，实现 `<bin>/../share/dawn/{std,runtime/c}` 与显式 `DAWN_SHARE_DIR` 的发现及严格 fail-closed 整树 SHA-256 校验。
  3. 保留 `stdsrc.dawn` 与 `rtsrc.dawn` 完好：当未设置 `DAWN_SHARE_DIR` 且 `<bin>/../share/dawn` 不存在时，无损回退既有嵌入副本；一旦 `DAWN_SHARE_DIR` 被显式指定或 `<bin>/../share/dawn` 存在，即进入严格校验模式，绝不静默回退读残树或吞错回退嵌入副本。
- **Stage 2（R2-S2，后续工作）**：发布归档与安装器稳定下发 `<prefix>/share/dawn/{std,runtime/c}` 并完成新一轮种子晋级后，再移除 `stdsrc.dawn` 与 `rtsrc.dawn`。

## 2. 清单格式与密码学边界

`scripts/gen-embed-manifest.py` 覆盖的受管文件集与既有构建闭包严格一致：

- `std/`：`VERSION`、`modules.txt` 及 `std/modules.txt` 所列全部 `<mod>.dawn`（含 `int/*.dawn` 子目录），按 POSIX 相对路径字典序排列；排除纯人类文档 `std/CHANGELOG.md`。
- `runtime/c/`：与 `scripts/gen-rtsrc.py` 的 `FILES` 列表完全一致的 11 个文件，按字典序排列。

整树与联合摘要计算公式在 Python 生成器与 Dawn 校验器 `driver/share.dawn` 中逐字节一致：

```text
dawn-embed-tree-v1\n
tree=<std|runtime/c>\n
<rel_path>\t<sha256_hex>\n
...
```

```text
dawn-embed-bundle-v1\n
std=<std_tree_sha256>\n
runtime/c=<rt_tree_sha256>\n
```

## 3. 发现顺序与 fail-closed 规则

1. **显式 `--std <dir>` / `DAWN_STD` 优先于 `share/dawn`**：`stdlib.load_chosen_std_with` 收到 `chosen == Some(dir)` 时保持既有目录加载语义，不探查 `share/dawn`；`cli_std_choice` 仍只读取 `DAWN_STD`。
2. **`DAWN_SHARE_DIR` 显式严格模式**：当 `DAWN_SHARE_DIR` 非空时，`driver/share.discover_share` 对该目录执行强制校验；即便目录不存在也直接返回 `Err(ShareMissingDir)`，不视为 `ShareAbsent`。
3. **`<bin>/../share/dawn` 相邻发现模式**：当 `DAWN_SHARE_DIR` 未设置时，经 `/proc/self/exe` 解析可执行文件路径，映射 `<prefix>/bin/<exe>` 至 `<prefix>/share/dawn`。若该路径不存在且非符号链接，返回 `Ok(ShareAbsent)` 并无损回退嵌入副本；若该路径存在（含符号链接或普通文件），执行整树校验。
4. **整树校验拒绝全部篡改面**：
   - 根目录、`std/`、`runtime/`、`runtime/c/` 或树内任意文件/子目录为符号链接 -> `ShareSymlinkRejected`；
   - 缺少目录或任意清单文件 -> `ShareMissingDir` / `ShareMissingFile`；
   - 存在任何未在清单登记的多余文件或多余子目录 -> `ShareExtraFile`；
   - 任意文件哪怕 1 字节被篡改 -> `ShareHashMismatch`；
   - 校验后重算整树与联合摘要不符 -> `ShareTreeHashMismatch` / `ShareBundleHashMismatch`。
5. **CLI 缓存防绕过**：`driver/cli_cache.std_fingerprint(None)` 调用 `share.discover_share()`。`ShareAbsent` 返回 `"embedded"`；`ShareVerified` 返回 `"share:<bundle_sha256>:<canon_root>"`；`Err(_)` 返回 `None` 强制穿透缓存，确保篡改 `share/dawn` 后不会命中旧的 `check` 缓存。
6. **原生 C 运行时消费**：`c/cdriver.runtime_source_from(rt_dir, name)` 与 `nmain.dawn` 在 `ShareVerified` 命中时直接从已校验的 `share/dawn/runtime/c` 读取 C/H 源文件；`ShareAbsent` 时回退 `rtsrc.dawn`；校验失败时以退出码 2 中止，绝不回退 `rtsrc.dawn`。

## 4. 验证覆盖

- `python3 -B scripts/gen-embed-manifest.py --check`：校验生成物未过期。
- `selfhost/src/driver/share.test.dawn`（双端 `dawn test selfhost` 执行）：
  - 工作树 round-trip 校验（`std/` 与 `runtime/c/` 改动若忘重跑生成器即红灯）；
  - `share_root_for_exe` 路径映射；
  - 合法 `share/dawn` 验证、std 加载、C 运行时读取与缓存指纹；
  - `std/str.dawn` 1 字节篡改、`runtime/c/dawn_rt.c` 1 字节篡改、缺文件、多文件、多余子目录、显式缺失 `DAWN_SHARE_DIR` 全部 fail-closed；
  - 可选目录缺失无损回退 `ShareAbsent`；显式 `--std` 绕过受损 `DAWN_SHARE_DIR`。
- 真实原生 `dawnc` 二进制端到端 CLI 验证：将编译出的 `dawnc` 置于 `<tmp>/bin/dawnc`，分别测试合法 `<tmp>/share/dawn`、`std/str.dawn` 1 字节篡改、`runtime/c/dawn_rt.c` 1 字节篡改、缺文件、多文件与删除 `<tmp>/share/dawn` 后无损回退嵌入副本。

## 5. 不做的（理由）

- **本阶段不删除 `stdsrc.dawn` 与 `rtsrc.dawn`**：现行发布归档与 `scripts/install-native.py` 仍分发单文件 `dawnc-linux-x86_64`，删除嵌入源码会破坏单文件部署与现役 `v0.110.0` 自举链；卸载工作留待 `R2-S2`。
- **不在 `share/dawn` 校验中允许符号链接或白名单放行额外文件**：符号链接与未登记文件可能造成 TOCTOU 路径逃逸或残留旧版本源码污染编译闭包，因此采取全集合精确匹配。
- **不把 `DAWN_SHARE_DIR` 塞进 `cli_std_choice`**：`cli_std_choice` 的契约测试明确钉死其只读取 `DAWN_STD`，将 `share/dawn` 发现独立在 `driver/share.dawn` 可保持现有契约零改动。
- **本阶段不改 `scripts/install-native.py` 与发布 Schema**：安装器打包 `share/dawn` 与发布资产扩充属于 `R2-S2` 的范围，避免与 `R5` 发布协议演进耦合。
