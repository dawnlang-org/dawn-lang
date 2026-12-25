# 包设计文档分片索引规则

> 状态：**current** —— `docs/pkg-index/*.md` 分片索引规范，由 `scripts/doc-check.py` 自动扫描校验。

为避免多支独立新包分支或批次在合并队列中同时追加编辑 `docs/README.md` 同一张表的末尾而产生文本冲突，新增源码包的设计文档可以直接登记在各自独立的分片索引文件 `docs/pkg-index/<shard>.md` 中，无需修改 `docs/README.md`。

## 分片文件约束

每个分片文件（`docs/pkg-index/` 下除本 `README.md` 外的 `.md` 文件）均由 `scripts/doc-check.py` 自动发现并执行以下强制校验：

1. 文件前 12 行必须包含合法的 `> 状态：...` 声明（与 `docs/` 下所有文档一致）。
2. 至少包含一条生命周期表行，链接相对路径指向 `docs/` 下实际存在的文档（例如 `| [pkg-foo-design.md](../pkg-foo-design.md) | current | 简要说明。 |`）。
3. 分片正文中的所有 `.md` 相对文档链接都必须落在生命周期表格行内，禁止散文链接隐藏文档。
4. 表格中填写的生命周期（`normative` / `current` / `historical` / `proposed`）必须与目标文档自身状态头严格一致。
5. 同一篇文档只允许在一个索引位置登记，禁止在 `docs/README.md` 与分片之间、多个分片之间或同一分片内重复登记。
6. 任何既未被 `docs/README.md` 链接、也未被 `docs/pkg-index/*.md` 登记的 `docs/` 文档仍会被覆盖检查拦截。
