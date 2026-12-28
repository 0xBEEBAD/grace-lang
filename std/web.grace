//! Grace SSR HTML, CSS, Markdown, Syntax Highlighting & WASM Islands (`std.web`).
//!
//! Zero Node/npm/Bun, zero wasm-ld, auto-escaped Html builder, built-in Grace
//! syntax highlighter, Markdown->HTML, CSS minifier, and a <3 KiB zero-dependency
//! `<grace-island>` WASM hydration runtime.

pub fn escape_html(s: str) -> str {
    __rt.web_escape_html(s)
}

pub fn escape_attr(s: str) -> str {
    __rt.web_escape_attr(s)
}

pub fn slugify(s: str) -> str {
    __rt.web_slugify(s)
}

pub fn minify_css(css: str) -> str {
    __rt.web_minify_css(css)
}

pub fn highlight_grace(code: str) -> str {
    __rt.web_highlight_grace(code)
}

pub fn markdown_to_html(md: str) -> str {
    __rt.web_markdown_to_html(md)
}

pub fn document(title: str, desc: str, css: str, body: str, scripts: str) -> str {
    __rt.web_document(title, desc, css, body, scripts)
}

pub fn islands_runtime_js() -> str {
    __rt.web_islands_runtime_js()
}

pub fn island_tag(name: str, wasm_url: str, trigger: str, props: str, ssr_html: str) -> str {
    __rt.web_island_tag(name, wasm_url, trigger, props, ssr_html)
}
