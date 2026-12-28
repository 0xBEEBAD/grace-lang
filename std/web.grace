//! Grace SSR HTML, CSS, Markdown, Syntax Highlighting & WASM Islands (`std.web`).
//!
//! Zero Node/npm/Bun, zero `wasm-ld`, auto-escaped `Html` builder, built-in Grace
//! syntax highlighter, CommonMark/GFM Markdown-to-HTML renderer, CSS minifier, and a
//! `< 3 KiB` zero-dependency `<grace-island>` Wasm32 hydration runtime.

/// Escapes `&`, `<`, `>`, `"`, and `'` for safe HTML text interpolation.
pub fn escape_html(s: str) -> str {
    __rt.web_escape_html(s)
}

/// Escapes `s` for safe inclusion inside double-quoted HTML attribute values.
pub fn escape_attr(s: str) -> str {
    __rt.web_escape_attr(s)
}

/// Converts heading or title text `s` into a lowercase URL-friendly hyphenated slug.
pub fn slugify(s: str) -> str {
    __rt.web_slugify(s)
}

/// Minifies CSS source `css` by stripping comments and redundant whitespace.
pub fn minify_css(css: str) -> str {
    __rt.web_minify_css(css)
}

/// Highlights Grace source code `code` into semantic `<span class="hl-*">` HTML.
pub fn highlight_grace(code: str) -> str {
    __rt.web_highlight_grace(code)
}

/// Renders CommonMark / GFM Markdown `md` (headings, tables, lists, fenced code, links) to HTML.
pub fn markdown_to_html(md: str) -> str {
    __rt.web_markdown_to_html(md)
}

/// Wraps `body`, inline minified `css`, and `scripts` into a full HTML5 document string.
pub fn document(title: str, desc: str, css: str, body: str, scripts: str) -> str {
    __rt.web_document(title, desc, css, body, scripts)
}

/// Returns the `< 3 KiB` zero-dependency ES module runtime for hydrating `<grace-island>` tags.
pub fn islands_runtime_js() -> str {
    __rt.web_islands_runtime_js()
}

/// Emits a `<grace-island>` mount element with Wasm32 URL, hydration `trigger`, `props`, and SSR fallback HTML.
pub fn island_tag(name: str, wasm_url: str, trigger: str, props: str, ssr_html: str) -> str {
    __rt.web_island_tag(name, wasm_url, trigger, props, ssr_html)
}
