# packages/xml

Pure-Dawn XML 1.0 parser, W3C Namespaces in XML 1.0 resolver, DOM query and
builder helpers, and canonical serializer. Zero external dependencies, zero C
FFI, and identical behavior across Native, JVM, and WASI backends.

## Features

- **Fail-closed XML 1.0 parser (`parse_xml` / `parse_xml_with`)**:
  - Supports XML declarations (`<?xml version="1.0" encoding="UTF-8"?>`), UTF-8
    BOM stripping, nested elements, single/double-quoted attributes, self-closing
    tags, `<![CDATA[...]]>`, `<!-- ... -->` comments (rejecting embedded `--`),
    and `<?target ...?>` processing instructions.
  - Decodes all five predefined entities (`&lt;`, `&gt;`, `&amp;`, `&quot;`,
    `&apos;`) and decimal/hexadecimal numeric character references (`&#65;`,
    `&#x1F600;`), strictly validating XML 1.0 scalar ranges (rejecting NUL `&#0;`
    and UTF-16 surrogates).
  - Full W3C Namespaces in XML 1.0 scoping: inherits and overrides default
    `xmlns="..."` and prefixed `xmlns:p="..."` bindings across element depth,
    preserves built-in `xml:` bindings, keeps unprefixed attributes out of the
    default namespace, and rejects unbound prefixes and duplicate expanded
    attributes.
  - Immune to XXE and Billion Laughs by design: `<!DOCTYPE` and `<!ENTITY`
    declarations are rejected fail-closed, alongside explicit `XmlLimits`
    (`max_depth`, `max_nodes`, `max_attrs`, `max_bytes`) and exact 1-based
    `line:col` diagnostics.
- **DOM query, builders, and serialization**:
  - Queries: `attr`, `attr_ns`, `text_content`, `child_elements`, `find_child`,
    `find_child_ns`, `find_children`, `find_children_ns`.
  - Builders and escaping: `elem`, `xml_attr`, `text_node`, `cdata_node`,
    `escape_text`, `escape_attr`.
  - Serialization: `emit_xml`, `emit_doc`, and `emit_xml_pretty` with
    self-closing tags and safe CDATA boundary handling.

## Quick Example

```dawn
use xml.{parse_xml, find_child_ns, text_content, emit_doc}

pub fn extract_href(body: String) -> Result[Option[String], xml.XmlError] = {
  let doc = parse_xml(body)?
  match find_child_ns(doc.root, "DAV:", "response") {
    Some(resp) ->
      match find_child_ns(resp, "DAV:", "href") {
        Some(h) -> Ok(Some(text_content(h)))
        None -> Ok(None)
      }
    None -> Ok(None)
  }
}
```
