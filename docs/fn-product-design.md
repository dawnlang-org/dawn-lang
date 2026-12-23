# 通用函数积协议 (`FnProduct[F]`)、关联类型约束、元组 `Product` 与 `TypeProxy[T]` 设计

> 状态: **current**。对应实现: `selfhost/src/front/{ast,parser,astdump}.dawn`、`selfhost/src/check/{capture,types,cx,passes,checker,trait_contract,scope_infer,identity,import_use}.dawn`、`selfhost/src/ir/lower.dawn`、`selfhost/src/lsp/{lspq,lsptok}.dawn`、`selfhost/src/main.dawn`、`selfhost/src/doc.dawn`。

## 1. 动机与问题背景

`derive Product` (`docs/derive-product-design.md`) 已经用 prelude 异构积链表 `HNil`/`HCons[H, T]` 和 `Product[R]` 解决了**具名记录**的泛型结构化遍历, 让 `packages/json`、`packages/sqlite`、`packages/web` 与 `packages/tileir` 发射端实现了零宏强类型映射。但当库需要把**任意元数的普通函数或闭包**提升为类型安全的 DSL 处理器、数据库行解包回调或 GPU 核录制体时, 语言层仍存在四个正交缺口:

1. **函数签名无法结构化**: 没有将任意 `fn(T0, T1, ..., Tk-1) -> R !E` 映射为异构参数链表 `HCons[T0, ... HNil]` 的协议, 库只能退回 `Entry1..Entry6` 固定元数样板或 `with_arg` 嵌套回调括号。
2. **无法约束关联类型**: 泛型函数或条件 `impl` 即使拥有 `[F: FnProduct]` 或 `[R: Product]`, 也无法要求 `F.Args` 或 `R.Repr` 实现递归处理 trait (例如 `[F: FnProduct, F.Args: ArgList]`), 也无法继续投影链式关联类型 (例如 `F.Args.LaunchList`)。
3. **元组缺少 `Product` 同构**: 元组 `(A, B, ...)` 没有名义 head, 用户写不出 `impl Product[(A, B)]`, 导致将规格元组或结果元组送入 `HCons` 递归管线时必须手工嵌套 `HCons`。
4. **类型级字段名查询需要构造占位值**: `Product.field_names(r: R)` 要求先有一个 `R` 实例, 迫使仅需按类型查询字段名的调用方 (如 JSON/Form/Query 提取器与 GPU 发射核对) 构造额外的 `Prototype` 占位值。

本设计补齐这四块**完全领域中立**的最小语言底座, 不引入变参泛型、高阶类型 (HKT)、过程宏或后端特化, 且全部降级为标准 Core IR, JVM 与 C 后端零改动。

## 2. 语法与核心设计

### 2.1 关联类型 trait 约束与链式投影 (`[T: Tr, T.Assoc: Bound]`)

Dawn 所有泛型约束统一写在声明头的方括号 `[...]` 内, 不引入 `where` 新关键字 (既不占用硬关键字, 也不增加 `docs/spec.md` §1.4 的上下文关键字表)。在 `fn` 与 `impl` 的类型参数列表中, 允许紧跟类型参数约束书写关联类型约束:

```dawn
fn run_all[F: FnProduct, F.Args: ArgList](f: F) -> F.Ret !F.FnCall = ...

impl[R: Product, R.Repr: Codec] Codec[Box[R]] { ... }
```

语法与静态规则:

1. **写法**: `T.Member: Trait1 + Trait2` 或链式 `T.A.B: Trait[c]`, 支持 `+` 组合多个 trait 约束与捕获参数, 允许多个关联类型约束并列; 同时支持关联类型相等约束 (`T.Assoc = Ty` / `T.Assoc = U.Assoc`, 例如 `F.Ret = Unit`、`F.Args = S.Repr.Params`) 与关联效果上界约束 (`T.Eff <= !Row`, 例如 `F.FnCall <= !Dev`、`F.FnCall <= !io`), 函数体内定向归约并允许 `with handle` 直接消去上界效果行, 调用点在实例化后严格校验相等与子集包含关系; `type` 与 `alias` 声明继续拒绝一切 trait、相等与效果约束。
2. **链式类型投影**: 类型位置允许 `F.Args.LaunchList` 这类多跳投影。解析时按链逐跳查作用域内既有约束 (先查 `T` 的 trait 约束, 再查已声明的关联类型约束及其 supertrait 闭包), 要求每一跳恰有一个 trait 声明该关联类型名。
3. **字典布局与调用点解算**: 每个关联类型约束对应一个擦除字典参数, 紧排在全部类型参数字典之后 (与 `Sig.constraints` 尾段对齐, 保证 JVM 签名描述符 `sig_desc_with_dicts` 与 Core IR `CFun.dicts` 严格一致)。调用点先完成类型参数推断与类型参数约束解算, 再将关联类型投影替换为实参类型并经 `reduce_assoc` 急切归约 (例如 `F.Args` 归约为 `HCons[Int, HCons[String, HNil]]`), 最后沿既有 `resolve_application` 解算目标见证; 若投影主体仍为刚性类型参数, 则转发外层作用域内的关联类型字典。
4. **重复与孤儿/未绑定检查**: 若 `T` 未在当前参数表声明、或路径上某段关联类型不存在或有歧义、或出现重复约束, 注册阶段直接报错并给出修复提示。

### 2.2 Prelude `trait FnProduct[F]`

新增 prelude trait `FnProduct[F]` (`FN_PRODUCT_ID = 28`), 方法名 `apply_product` 注入 prelude 函数命名空间 (可被模块局部声明遮蔽):

```dawn
trait FnProduct[F] {
  type Args
  type Ret
  effect FnCall = !()
  fn apply_product(f: F, args: F.Args) -> F.Ret !F.FnCall
}
```

语义与边界:

1. **按需编译器合成**: 任意闭合函数类型 `fn(T0, ..., Tk-1) -> R !E` (`k >= 0`, 含 0 参、1 参、多参、13+ 参函数值与捕获普通堆/标量值的闭包) 自动满足 `FnProduct`, 无需也不可手写 `impl FnProduct[...]` (函数类型无名义 head):
   - `F.Args` 急切归约为 `HCons[T0, HCons[T1, ... HNil]]` (`k = 0` 时归约为 `HNil`);
   - `F.Ret` 急切归约为 `R`;
   - `F.FnCall` 急切归约为 `E` (直接复用既有 `EffAssoc` 关联效果归约与单一证据包 ABI, 纯函数、!io、具名效果与效果变量均可无损转发)。
2. **捕获边界**: `FnProduct[F]` 与 `Product[R]` 同样为闭合 `^{}` trait, 接受一切捕获普通值 (`Int`、`String`、`List`、记录、ADT 等) 的闭包与顶层函数, 仅拒绝捕获 `@s` 局部栈缓冲 (`I64Buf[s]`/`F64Buf[s]`) 或带 rank-2 `@s` 作用域多态的 `fn[@s](...)` 函数值, 保持内存安全捕获不变式。
3. **不暴露 `param_names`**: `TyFn` 按结构等价且不携带形参名, `FnProduct` 刻意不提供参数名查询; 需要具名字段的场景使用具名 Record 配合 `Product.field_names` / `Product.type_field_names`。
4. **零后端改动 Core IR 降级**: `lower.dawn` 的 `prim_relation` 在 `FN_PRODUCT_ID` 分支先求值 `f` 保存至临时局部变量, 按 `k` 步展开 `HCons` 链的 `head`/`tail` 字段 (0 参时丢弃 `HNil`), 最后将唯一证据包与实参拼为标准 `CCall(CDynamic(f), unpacked ++ [ev], ret, CNoSite)`。同时将函数值显式参数上限 (`types.fn_max_params()`) 由 8 提升至 16 (覆盖 13 参 GPU 融合核等真实多参闭包; JVM 保持基础 `Fn0..Fn9` 表零变动, 由既有 `main.scoped_fn_interfaces` 按需生成 `Fn10..Fn17`; 普通效果操作维持 8 参、`ctl` 效果操作维持 7 参以对齐 C 运行时 `DAWN_CTL_MAX_ARGS`), JVM 与 C 后端均零改动。

### 2.3 元组 `Product` 合成

元组 `(T0, T1, ..., Tk-1)` (`k >= 2`) 与 `Ord`/`Show` 同轨由编译器按需合成 `Product`:

- `Repr` 归约为 `HCons[T0, HCons[T1, ... HNil]]`;
- 不要求元组元素实现 `Product` (零子目标, 见证为 `WConcrete`);
- `to_product` 通过 `CTupleGet` 读取各槽并打包为 `HCons` 链;
- `from_product` 拆解 `HCons` 链并构造 `CTuple`;
- `field_names` 与 `type_field_names` 返回按位置编号的字符串列表 `["0", "1", ..., "${k - 1}"]`。

### 2.4 Prelude `TypeProxy[T]` 与 `Product.type_field_names`

新增 prelude 零载荷幻影类型 `TypeProxy[T]` (`PROXY_ID = 5`, 单无参构造器 `TypeProxy`, 自带结构化 `Eq`/`Hash` 与 prelude `Ord`/`Show`, 受 prelude 类型重定义保护; 选用 `TypeProxy` 而非裸 `Proxy`, 既与 `type_field_names` 语义对称, 又避免与既有 `packages/sqlite/src/codec.dawn` 及网络代理领域的用户 `Proxy` 类型冲突), 并在 `Product[R]` 中新增方法:

```dawn
fn type_field_names(p: TypeProxy[R]) -> List[String]
```

- 保留既有 `field_names(r: R) -> List[String]` 原样不变, 现有调用方零破坏;
- `type_field_names` 注入 prelude 函数命名空间, 经 `prim_relation` 丢弃 `TypeProxy` 实参并直接产出与 `field_names` 相同的常量字符串列表 `CListLit`, 无需构造 `R` 的占位实例。

## 3. 与 `v0.108.0` 种子及门禁的兼容边界

- `selfhost/src/` 全部用既有 `v0.108.0` 语言特性书写, 自身不消费新增特性, 可由当前 `v0.108.0` `seq4` 种子直接自举达到 `B == C` 固定点。
- 新增 prelude 类型 `TypeProxy` 与 trait `FnProduct` 以及 `Product` 的 `type_field_names` 仅扩展 prelude 命名表与 `dawn doc` 摘要, 不改变既有程序代码生成。

## 4. 不做的 (理由)

- **不在本刀修改任何 `packages/*` (`tileir`、`llm_gpu`、`web`、`sqlite`)**: 按三刀切分纪律, 本刀只交付纯编译器底座与中英文规范, 下游生态消费在后续独立切片完成。
- **不引入 `where` 关键字、高阶类型 (HKT) 或变参泛型**: `[T: Tr, T.Assoc: Bound, F.Args = S.Repr.Params, F.FnCall <= !Dev]` 与现有单括号约束语法完全一致且零关键字冲击, 保持类型系统小而正交。
- **不在 `TyFn` 中携带参数名或反射元数据**: 保持函数类型的结构等价性, 避免因形参改名破坏高阶函数类型兼容性。
- **不为 `Unit` 合成 `Product` 或为 `fn[@s](...)` 作用域多态函数合成 `FnProduct`**: `Unit` 不是元组, 0 参函数已经由 `FnProduct` 映射至 `HNil`; rank-2 `@s` 绑定无法装入单态 `HCons` 链表, 明确拒收比隐式退化更安全。
