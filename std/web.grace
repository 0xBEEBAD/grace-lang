// std.web — Zero-hidden-copy, auto-XSS-escaped SSR HTML, CSS, Markdown, Syntax Highlighting & WASM Islands
//
// Beats external web frameworks with zero Node/npm/Bun, zero wasm-ld,
// auto-escaped Html builder, built-in Grace syntax highlighter, Markdown->HTML,
// CSS minifier, and a <3 KiB zero-dependency <grace-island> WASM hydration runtime.

pub fn web_escape_html(s: str) -> str {
    web.escape_html(s)
}

pub fn web_escape_attr(s: str) -> str {
    web.escape_attr(s)
}

pub fn web_slugify(s: str) -> str {
    web.slugify(s)
}

pub fn web_minify_css(css: str) -> str {
    web.minify_css(css)
}

pub fn web_highlight_grace(code: str) -> str {
    web.highlight_grace(code)
}

pub fn web_markdown_to_html(md: str) -> str {
    web.markdown_to_html(md)
}

pub fn web_document(title: str, desc: str, css: str, body: str, scripts: str) -> str {
    web.document(title, desc, css, body, scripts)
}

pub fn web_islands_runtime_js() -> str {
    web.islands_runtime_js()
}

pub fn web_island_tag(name: str, wasm_url: str, trigger: str, props: str, ssr_html: str) -> str {
    web.island_tag(name, wasm_url, trigger, props, ssr_html)
}
