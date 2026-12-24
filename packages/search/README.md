# packages/search

Pure-Dawn embedded full-text search engine with multi-field weighted inverted
indexing, Porter stemming, CJK bigram tokenization, boolean/phrase/prefix/field
query parsing, Okapi BM25 ranking, and UTF-8-safe keyword snippet highlighting.
Zero external dependencies, zero C FFI, and deterministic ranking across Native,
JVM, and WASI backends.

## Features

- **Configurable Text Analyzer (`tokenize`, `porter_stem`)**:
  - `AnalyzerConfig` (`lowercase`, `use_stemmer`, `filter_stopwords`, `cjk_bigrams`) and `default_analyzer_config()`.
  - `Token(term, position, byte_start, byte_end)` recording exact UTF-8 byte offsets for highlighting and exact token positions for phrase matching.
  - Full 5-step Martin Porter English stemmer (`porter_stem`: `running -> run`, `compilers -> compil`, `generalizations -> gener`), English stopword filtering (preserving position increments), and overlapping CJK bigram tokenization.
- **Multi-Field Weighted Inverted Index (`SearchIndex`)**:
  - `FieldSpec(name, weight)`, `Document(id, fields)`, `Bm25Config(k1, b)`, `SearchHit(doc_id, score, matched_terms)`, and opaque `SearchIndex`.
  - `new_index`, `index_upsert` (overwriting existing document IDs cleanly while maintaining exact document count, per-field average length, and term document frequencies), `index_remove`, `index_doc_count`, and `index_term_count`.
- **Query Language & Okapi BM25 Ranking (`parse_query`, `search`, `search_query`)**:
  - Supports single terms (`dawn`), field qualifiers (`title:compiler`), prefixes (`comp*`), exact position-checked phrases (`"native backend"`), negation (`-java`, `NOT java`), explicit and implicit `AND`, `OR`, and parenthesized grouping (`(gpu OR cuda) AND title:dawn`).
  - Fail-closed diagnostics for empty queries, unclosed quotes, unmatched parentheses, invalid operators, unknown fields, and invalid BM25 or limit parameters.
  - Multi-field weighted Okapi BM25 scoring with deterministic lexicographical `doc_id` tie-breaking.
- **UTF-8-Safe Snippet Highlighting (`build_snippet`)**:
  - Selects the highest-density matching window within `max_chars` Unicode scalar values, merges overlapping hit spans (including CJK bigrams), never splits multi-byte UTF-8 characters, and wraps hits in caller-supplied `open_tag`/`close_tag`.

## Quick Example

```dawn
use search.{
  Document, FieldSpec, build_snippet, default_analyzer_config,
  default_bm25_config, index_upsert, new_index, search,
}

pub fn demo() -> Result[(List[search.SearchHit], String), search.SearchError] = {
  let idx0 = new_index(
    [FieldSpec { name = "title", weight = 2.0 }, FieldSpec { name = "body", weight = 1.0 }],
    default_analyzer_config(),
    default_bm25_config(),
  )?
  let idx = index_upsert(idx0, Document {
    id = "doc-1",
    fields = [("title", "Dawn Native Compiler"), ("body", "Fast native backend and GPU kernels.")],
  })
  let hits = search(idx, "title:dawn AND \"native backend\"", 10)?
  let snip = build_snippet("Fast native backend and GPU kernels.", ["native", "backend"], 32, "<mark>", "</mark>")
  Ok((hits, snip))
}
```
