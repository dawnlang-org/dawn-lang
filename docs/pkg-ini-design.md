# packages/ini 设计文档

> 状态：current（2026-12-24，纯 Dawn 零外部依赖 INI、systemd、.gitconfig 与 Java .properties 配置解析与序列化包）

## 1. 目标与边界

`packages/ini`（模块路径 `ini/ini`）是纯 Dawn 零外部依赖的配置文件解析与规范写出包，覆盖标准 INI、systemd 单元文件（多值重复键）、`.gitconfig` 带引号子节、`.editorconfig` 以及 Java `.properties`（含完整 `\uXXXX` 与代理对解码），在 Native、JVM 与 WASI 三后端逐位一致。

## 2. 语法与安全设计

- **INI / systemd / `.gitconfig` 模型**：
  - `IniConfig` 保留节声明顺序与每节内的键值对列表（`ini_get` 取末值匹配多数配置加载语义，`ini_get_all` 按声明序返回全部值以原生支持 systemd 多行 `ExecStart=`/`Environment=`）。
  - `IniOptions` 显式控制 `allow_duplicate_keys`、`case_sensitive_keys`、`allow_colon_separator` 与 `parse_inline_comments`；支持顶层无节键（节名为 `""`）、`[section]` 与 `[section "subsection"]`（`.gitconfig` 子节规范合并为 `section "subsection"` 并支持内部转义引号）、`;`/`#` 注释、单/双引号值、行尾 `\` 续行与 UTF-8 BOM 剥离。
  - 所有语法错误（未闭合 `[section`、未闭合引号、空键名、缺失分隔符、非法续行或重复键拒收）均返回带精确 1-based 行号的 `IniError`。
  - `ini_get_int` 与 `ini_get_bool`（不区分大小写识别 `true/yes/on/1` 与 `false/no/off/0`）提供强类型读取；`emit_ini` 按规范写出并自动对含空白/注释符/引号/换行的取值加引号转义，保证往返一致。
- **Java `.properties` 编解码**：
  - `parse_properties` 完整实现 Java `Properties.load` 词法：剥离逻辑行前导空白、忽略 `#`/`!` 注释行、支持 `=` / `:` / 空白分隔、处理反斜杠续行（吃掉续行后的前导空白）、解码 `\n`/`\r`/`\t`/`\f`/`\\`/`\=`/`\:` 与 `\uXXXX` 码点及 UTF-16 高低代理对（孤立代理与非法十六进制 fail-closed）。
  - `emit_properties` 自动转义键内空白/`=`/`:` 与值内前导空白、控制字符及非 ASCII 码点（`\uXXXX`），保证 ASCII 安全无损往返。

## 3. 不做的（理由）

- 不实现变量展开（如 `${HOME}` 插值）或外部文件 `include`：配置展开与文件系统访问应由调用方在显式 `!Fs`/`!Env` 边界完成，保持 `packages/ini` 纯函数零副作用。
- 不保留原始注释与空白做无损编辑（CST）：本包面向可靠读取与规范写出，注释保留编辑器属于独立工具范畴。
