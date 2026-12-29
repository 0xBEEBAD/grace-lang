# `std.web`

```grace
use std.web
```

Grace SSR HTML, CSS, Markdown, Syntax Highlighting & WASM Islands (`std.web`).

Zero Node/npm/Bun, zero `wasm-ld`, auto-escaped `Html` builder, native/web `UiNode`
tree produced by `ui { ... }` views, built-in Grace syntax highlighter, CommonMark/GFM
Markdown-to-HTML renderer, CSS minifier, and `< 3 KiB` `<grace-island>` hydration runtime.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/web.grace)

## Types & Structs

### `Html` · [L8](https://github.com/egoist/grace/blob/master/std/web.grace#L8)

```grace
pub struct Html
```

Auto-escaping HTML5 document/fragment builder (RAII-freed at scope exit).

### `UiNode` · [L46](https://github.com/egoist/grace/blob/master/std/web.grace#L46)

```grace
pub struct UiNode
```

Target-agnostic declarative UI tree node produced by `ui { ... }` expressions (RAII-freed).

## Functions

### `escape_html` · [L78](https://github.com/egoist/grace/blob/master/std/web.grace#L78)

```grace
pub fn escape_html(s: str) -> str
```

Escapes `&`, `<`, `>`, `"`, and `'` for safe HTML text interpolation.

### `escape_attr` · [L83](https://github.com/egoist/grace/blob/master/std/web.grace#L83)

```grace
pub fn escape_attr(s: str) -> str
```

Escapes `s` for safe inclusion inside double-quoted HTML attribute values.

### `slugify` · [L88](https://github.com/egoist/grace/blob/master/std/web.grace#L88)

```grace
pub fn slugify(s: str) -> str
```

Converts heading or title text `s` into a lowercase URL-friendly hyphenated slug.

### `minify_css` · [L93](https://github.com/egoist/grace/blob/master/std/web.grace#L93)

```grace
pub fn minify_css(css: str) -> str
```

Minifies CSS source `css` by stripping comments and redundant whitespace.

### `highlight_grace` · [L98](https://github.com/egoist/grace/blob/master/std/web.grace#L98)

```grace
pub fn highlight_grace(code: str) -> str
```

Highlights Grace source code `code` into semantic `<span class="hl-*">` HTML.

### `markdown_to_html` · [L103](https://github.com/egoist/grace/blob/master/std/web.grace#L103)

```grace
pub fn markdown_to_html(md: str) -> str
```

Renders CommonMark / GFM Markdown `md` (headings, tables, lists, fenced code, links) to HTML.

### `document` · [L108](https://github.com/egoist/grace/blob/master/std/web.grace#L108)

```grace
pub fn document(title: str, desc: str, css: str, body: str, scripts: str) -> str
```

Wraps `body`, inline minified `css`, and `scripts` into a full HTML5 document string.

### `islands_runtime_js` · [L113](https://github.com/egoist/grace/blob/master/std/web.grace#L113)

```grace
pub fn islands_runtime_js() -> str
```

Returns the `< 3 KiB` zero-dependency ES module runtime for hydrating `<grace-island>` tags.

### `island_tag` · [L118](https://github.com/egoist/grace/blob/master/std/web.grace#L118)

```grace
pub fn island_tag(name: str, wasm_url: str, trigger: str, props: str, ssr_html: str) -> str
```

Emits a `<grace-island>` mount element with Wasm32 URL, hydration `trigger`, `props`, and SSR fallback HTML.

## Methods

### `Html.new` · [L12](https://github.com/egoist/grace/blob/master/std/web.grace#L12)

```grace
pub fn new() -> Html
```

Creates an empty HTML builder.

### `Html.with_capacity` · [L14](https://github.com/egoist/grace/blob/master/std/web.grace#L14)

```grace
pub fn with_capacity(cap: i64) -> Html
```

Creates an HTML builder pre-allocated for `cap` bytes.

### `Html.raw` · [L16](https://github.com/egoist/grace/blob/master/std/web.grace#L16)

```grace
pub fn raw(mut self, html: str)
```

Appends trusted raw HTML without escaping.

### `Html.text` · [L18](https://github.com/egoist/grace/blob/master/std/web.grace#L18)

```grace
pub fn text(mut self, s: str)
```

Appends HTML-escaped text content.

### `Html.i64` · [L20](https://github.com/egoist/grace/blob/master/std/web.grace#L20)

```grace
pub fn i64(mut self, n: i64)
```

Appends a base-10 signed 64-bit integer.

### `Html.open` · [L22](https://github.com/egoist/grace/blob/master/std/web.grace#L22)

```grace
pub fn open(mut self, tag: str, class_name: str)
```

Appends an opening tag `<tag class="...">` (omitting `class` if empty).

### `Html.open_id` · [L24](https://github.com/egoist/grace/blob/master/std/web.grace#L24)

```grace
pub fn open_id(mut self, tag: str, id: str, class_name: str)
```

Appends an opening tag `<tag id="..." class="...">`.

### `Html.open_attrs` · [L26](https://github.com/egoist/grace/blob/master/std/web.grace#L26)

```grace
pub fn open_attrs(mut self, tag: str, attrs: str)
```

Appends an opening tag `<tag attrs>` with raw attribute fragment.

### `Html.close` · [L28](https://github.com/egoist/grace/blob/master/std/web.grace#L28)

```grace
pub fn close(mut self, tag: str)
```

Appends a closing tag `</tag>`.

### `Html.elem` · [L30](https://github.com/egoist/grace/blob/master/std/web.grace#L30)

```grace
pub fn elem(mut self, tag: str, class_name: str, text: str)
```

Appends `<tag class="...">escaped_text</tag>`.

### `Html.link` · [L32](https://github.com/egoist/grace/blob/master/std/web.grace#L32)

```grace
pub fn link(mut self, href: str, class_name: str, text: str)
```

Appends `<a href="..." class="...">escaped_text</a>`.

### `Html.code_grace` · [L34](https://github.com/egoist/grace/blob/master/std/web.grace#L34)

```grace
pub fn code_grace(mut self, code: str)
```

Appends syntax-highlighted Grace source inside `<pre><code>`.

### `Html.island` · [L36](https://github.com/egoist/grace/blob/master/std/web.grace#L36)

```grace
pub fn island(mut self, name: str, wasm_url: str, trigger: str, props: str, ssr_html: str)
```

Appends a `<grace-island>` Wasm32 hydration mount element.

### `Html.len` · [L38](https://github.com/egoist/grace/blob/master/std/web.grace#L38)

```grace
pub fn len(self) -> i64
```

Returns current buffered byte length.

### `Html.clear` · [L40](https://github.com/egoist/grace/blob/master/std/web.grace#L40)

```grace
pub fn clear(mut self)
```

Resets the builder to empty while preserving capacity.

### `Html.finish` · [L42](https://github.com/egoist/grace/blob/master/std/web.grace#L42)

```grace
pub fn finish(self) -> str
```

Returns the built HTML string.

### `UiNode.tag` · [L50](https://github.com/egoist/grace/blob/master/std/web.grace#L50)

```grace
pub fn tag(self) -> str
```

Returns the element tag name (e.g. `"VStack"`, `"Button"`, `"#text"`).

### `UiNode.id` · [L52](https://github.com/egoist/grace/blob/master/std/web.grace#L52)

```grace
pub fn id(self) -> str
```

Returns the node's `id` property, or `""`.

### `UiNode.class` · [L54](https://github.com/egoist/grace/blob/master/std/web.grace#L54)

```grace
pub fn class(self) -> str
```

Returns the node's `class` property, or `""`.

### `UiNode.text` · [L56](https://github.com/egoist/grace/blob/master/std/web.grace#L56)

```grace
pub fn text(self) -> str
```

Returns the node's concatenated text content.

### `UiNode.prop` · [L58](https://github.com/egoist/grace/blob/master/std/web.grace#L58)

```grace
pub fn prop(self, name: str) -> str
```

Returns the value of property `name`, or `""` if absent.

### `UiNode.prop_f64` · [L60](https://github.com/egoist/grace/blob/master/std/web.grace#L60)

```grace
pub fn prop_f64(self, name: str, default_val: f64) -> f64
```

Parses numeric property `name` as `f64`, falling back to `default_val`.

### `UiNode.has_prop` · [L62](https://github.com/egoist/grace/blob/master/std/web.grace#L62)

```grace
pub fn has_prop(self, name: str) -> bool
```

Returns `true` if property `name` is present on this node.

### `UiNode.child_count` · [L64](https://github.com/egoist/grace/blob/master/std/web.grace#L64)

```grace
pub fn child_count(self) -> i64
```

Returns the number of direct child nodes.

### `UiNode.child` · [L66](https://github.com/egoist/grace/blob/master/std/web.grace#L66)

```grace
pub fn child(self, idx: i64) -> UiNode
```

Returns the child node at 0-based index `idx`.

### `UiNode.find_id` · [L68](https://github.com/egoist/grace/blob/master/std/web.grace#L68)

```grace
pub fn find_id(self, id: str) -> UiNode
```

Recursively searches descendants for the first node with matching `id`.

### `UiNode.to_json` · [L70](https://github.com/egoist/grace/blob/master/std/web.grace#L70)

```grace
pub fn to_json(self) -> str
```

Serializes the UI subtree to a compact JSON representation.

### `UiNode.to_html` · [L72](https://github.com/egoist/grace/blob/master/std/web.grace#L72)

```grace
pub fn to_html(self) -> str
```

Renders the UI subtree to escaped HTML5 markup.

### `UiNode.diff_count` · [L74](https://github.com/egoist/grace/blob/master/std/web.grace#L74)

```grace
pub fn diff_count(self, other: UiNode) -> i64
```

Counts structural and property differences between `self` and `other`.

