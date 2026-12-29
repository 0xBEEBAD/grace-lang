# `web`

```grace
use web
```

Grace SSR HTML, CSS, Markdown, Syntax Highlighting & WASM Islands (`std.web`).

Zero Node/npm/Bun, zero `wasm-ld`, auto-escaped `Html` builder, native/web `UiNode`
tree produced by `ui { ... }` views, built-in Grace syntax highlighter, CommonMark/GFM
Markdown-to-HTML renderer, CSS minifier, and `< 3 KiB` `<grace-island>` hydration runtime.

## Types & Structs

### `Html`

```grace
pub struct Html
```

Auto-escaping HTML5 document/fragment builder (RAII-freed at scope exit).

### `UiNode`

```grace
pub struct UiNode
```

Target-agnostic declarative UI tree node produced by `ui { ... }` expressions (RAII-freed).

## Functions

### `escape_html`

```grace
pub fn escape_html(s: str) -> str
```

Escapes `&`, `<`, `>`, `"`, and `'` for safe HTML text interpolation.

### `escape_attr`

```grace
pub fn escape_attr(s: str) -> str
```

Escapes `s` for safe inclusion inside double-quoted HTML attribute values.

### `slugify`

```grace
pub fn slugify(s: str) -> str
```

Converts heading or title text `s` into a lowercase URL-friendly hyphenated slug.

### `minify_css`

```grace
pub fn minify_css(css: str) -> str
```

Minifies CSS source `css` by stripping comments and redundant whitespace.

### `highlight_grace`

```grace
pub fn highlight_grace(code: str) -> str
```

Highlights Grace source code `code` into semantic `<span class="hl-*">` HTML.

### `markdown_to_html`

```grace
pub fn markdown_to_html(md: str) -> str
```

Renders CommonMark / GFM Markdown `md` (headings, tables, lists, fenced code, links) to HTML.

### `document`

```grace
pub fn document(title: str, desc: str, css: str, body: str, scripts: str) -> str
```

Wraps `body`, inline minified `css`, and `scripts` into a full HTML5 document string.

### `islands_runtime_js`

```grace
pub fn islands_runtime_js() -> str
```

Returns the `< 3 KiB` zero-dependency ES module runtime for hydrating `<grace-island>` tags.

### `island_tag`

```grace
pub fn island_tag(name: str, wasm_url: str, trigger: str, props: str, ssr_html: str) -> str
```

Emits a `<grace-island>` mount element with Wasm32 URL, hydration `trigger`, `props`, and SSR fallback HTML.

## Methods

### `Html.new`

```grace
pub fn new() -> Html
```

Creates an empty HTML builder.

### `Html.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> Html
```

Creates an HTML builder pre-allocated for `cap` bytes.

### `Html.raw`

```grace
pub fn raw(mut self, html: str)
```

Appends trusted raw HTML without escaping.

### `Html.text`

```grace
pub fn text(mut self, s: str)
```

Appends HTML-escaped text content.

### `Html.i64`

```grace
pub fn i64(mut self, n: i64)
```

Appends a base-10 signed 64-bit integer.

### `Html.open`

```grace
pub fn open(mut self, tag: str, class_name: str)
```

Appends an opening tag `<tag class="...">` (omitting `class` if empty).

### `Html.open_id`

```grace
pub fn open_id(mut self, tag: str, id: str, class_name: str)
```

Appends an opening tag `<tag id="..." class="...">`.

### `Html.open_attrs`

```grace
pub fn open_attrs(mut self, tag: str, attrs: str)
```

Appends an opening tag `<tag attrs>` with raw attribute fragment.

### `Html.close`

```grace
pub fn close(mut self, tag: str)
```

Appends a closing tag `</tag>`.

### `Html.elem`

```grace
pub fn elem(mut self, tag: str, class_name: str, text: str)
```

Appends `<tag class="...">escaped_text</tag>`.

### `Html.link`

```grace
pub fn link(mut self, href: str, class_name: str, text: str)
```

Appends `<a href="..." class="...">escaped_text</a>`.

### `Html.code_grace`

```grace
pub fn code_grace(mut self, code: str)
```

Appends syntax-highlighted Grace source inside `<pre><code>`.

### `Html.island`

```grace
pub fn island(mut self, name: str, wasm_url: str, trigger: str, props: str, ssr_html: str)
```

Appends a `<grace-island>` Wasm32 hydration mount element.

### `Html.len`

```grace
pub fn len(self) -> i64
```

Returns current buffered byte length.

### `Html.clear`

```grace
pub fn clear(mut self)
```

Resets the builder to empty while preserving capacity.

### `Html.finish`

```grace
pub fn finish(self) -> str
```

Returns the built HTML string.

### `UiNode.tag`

```grace
pub fn tag(self) -> str
```

Returns the element tag name (e.g. `"VStack"`, `"Button"`, `"#text"`).

### `UiNode.id`

```grace
pub fn id(self) -> str
```

Returns the node's `id` property, or `""`.

### `UiNode.class`

```grace
pub fn class(self) -> str
```

Returns the node's `class` property, or `""`.

### `UiNode.text`

```grace
pub fn text(self) -> str
```

Returns the node's concatenated text content.

### `UiNode.prop`

```grace
pub fn prop(self, name: str) -> str
```

Returns the value of property `name`, or `""` if absent.

### `UiNode.prop_f64`

```grace
pub fn prop_f64(self, name: str, default_val: f64) -> f64
```

Parses numeric property `name` as `f64`, falling back to `default_val`.

### `UiNode.has_prop`

```grace
pub fn has_prop(self, name: str) -> bool
```

Returns `true` if property `name` is present on this node.

### `UiNode.child_count`

```grace
pub fn child_count(self) -> i64
```

Returns the number of direct child nodes.

### `UiNode.child`

```grace
pub fn child(self, idx: i64) -> UiNode
```

Returns the child node at 0-based index `idx`.

### `UiNode.find_id`

```grace
pub fn find_id(self, id: str) -> UiNode
```

Recursively searches descendants for the first node with matching `id`.

### `UiNode.to_json`

```grace
pub fn to_json(self) -> str
```

Serializes the UI subtree to a compact JSON representation.

### `UiNode.to_html`

```grace
pub fn to_html(self) -> str
```

Renders the UI subtree to escaped HTML5 markup.

### `UiNode.diff_count`

```grace
pub fn diff_count(self, other: UiNode) -> i64
```

Counts structural and property differences between `self` and `other`.

