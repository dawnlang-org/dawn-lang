# graphql

Pure-Dawn, zero-dependency GraphQL (October 2021 Specification) lexer, Executable Document and Schema Definition Language (SDL) AST parser, static validator, query depth/field complexity estimator, canonical pretty printer, and minifier.

## Overview

`graphql/graphql` operates cleanly with zero external dependencies and zero C FFI, producing identical results across Native, ASan/UBSan, and JVM targets:

- **Specification-Compliant Lexer**: handles insignificant commas, whitespace, UTF-8 BOM, `#` comments, all punctuators (`!`, `$`, `&`, `(`, `)`, `...`, `:`, `=`, `@`, `[`, `]`, `{`, `}`, `|`), `Name`, `IntValue`, `FloatValue`, `StringValue` (including `\uXXXX` surrogate pairs and October 2021 `\u{...}` escapes), and `BlockString` (`"""..."""` with section 2.9.4 common-indentation stripping, `\"""` unescaping, and blank-line trimming). Every error reports exact 1-based `line:col`.
- **Full Executable + SDL Parser (`parse_document`)**:
  - `ParseLimits` (`max_depth`, `max_tokens`, `max_nodes`) and `default_limits()` protecting against deep-nesting and token-flood DoS queries.
  - Executable definitions: `OperationDef` (`query`, `mutation`, `subscription`, and anonymous shorthand `{ ... }`), `VariableDef`, `Selection` (`SelField`, `SelFragSpread`, `SelInlineFrag`), and `FragmentDef`.
  - SDL definitions: `DefSchema`, `DefScalar`, `DefObject` (`implements A & B`), `DefInterface`, `DefUnion`, `DefEnum`, `DefInputObject`, and `DefDirective` (`repeatable` and directive locations), all with optional descriptions and directives.
  - Complete `Value` literals (`VVar`, `VInt`, `VFloat`, `VStr`, `VBool`, `VNull`, `VEnum`, `VList`, `VObj` rejecting duplicate keys).
- **Static Validator (`validate_document`)**: enforces GraphQL section 5 rules: unique operation names, lone anonymous operation, unique/known/used fragment names, cycle-free fragment spreads (direct and transitive DFS), unique/defined/used variables (including transitive usage through fragment spreads), unique field/directive arguments, and unique input object fields.
- **Complexity & Formatting**: `query_depth`, `field_count`, canonical 2-space `print_document`, and whitespace-minimal `minify_document` (both preserving exact AST round-trip fidelity).

## Example

```dawn
use graphql/graphql

let src = "query User($id: ID!) { user(id: $id) { ...Fields } } fragment Fields on User { id name }"
let doc = graphql.parse_document(src)
```
