// tests/view_dsl_tests.grace — Unified Compile-Time View DSL (`html { ... }` & `ui { ... }`) Tests.

use std.str
use std.web
use std.web.{UiNode}

fn badge(label: str) -> str {
    html {
        span.badge { {label} }
    }
}

fn render_page(title: str, active: str, count: i64) -> str {
    let static_banner = html {
        header#top.hero.minimal {
            h1 { "Grace" }
            br
        }
    }
    html {
        section.page(data-title: title) {
            @raw(static_banner)
            @badge("self-hosted")
            ul.nav {
                for i in 0..3 {
                    let lbl = if i == 0 { "home" } else if i == 1 { "docs" } else { "spec" }
                    let cls = if str.eq(active, lbl) { "active" } else { "" }
                    li {
                        a.link(href: "/$lbl", class: cls) { {lbl} }
                    }
                }
            }
            if count > 0 {
                p.count { "Items: $count" }
            } else {
                p.empty { "Empty" }
            }
            @code("fn main() { println(42) }")
            island.demo(name: "counter", wasm: "/islands/counter.wasm", props: "") {
                span { "loading..." }
            }
        }
    }
}

fn make_app(count: i64, show_banner: bool) -> UiNode {
    ui {
        VStack#root.window(gap: 16, pad: 24) {
            if show_banner {
                Text#banner.title { "Count = $count" }
            }
            HStack.controls(gap: 8) {
                Button#dec.btn(disabled: count <= 0) { "-" }
                Button#inc.btn(primary: true) { "+" }
            }
        }
    }
}

test "pure static folding, dynamic class merging, XSS escaping, islands, and @code" {
    let out = render_page("A < B & \"C\"", "docs", 5)
    assert str.contains(out, "<header id=\"top\" class=\"hero minimal\"><h1>Grace</h1><br></header>")
    assert str.contains(out, "data-title=\"A &lt; B &amp; &quot;C&quot;\"")
    assert str.contains(out, "<span class=\"badge\">self-hosted</span>")
    assert str.contains(out, "<a class=\"link\" href=\"/home\">home</a>")
    assert str.contains(out, "<a class=\"link active\" href=\"/docs\">docs</a>")
    assert str.contains(out, "<a class=\"link\" href=\"/spec\">spec</a>")
    assert str.contains(out, "<p class=\"count\">Items: 5</p>")
    assert str.contains(out, "<grace-island class=\"demo\" data-island=\"counter\" data-wasm=\"/islands/counter.wasm\" data-trigger=\"visible\"><span>loading...</span></grace-island>")
    assert str.contains(out, "<pre class=\"gr-code\">")

    let xss = badge("<script>alert(1)</script>")
    assert str.eq(xss, "<span class=\"badge\">&lt;script&gt;alert(1)&lt;/script&gt;</span>")

    let empty = render_page("T", "", 0)
    assert str.contains(empty, "<p class=\"empty\">Empty</p>")
}

test "retained native UI widget tree and diffing" {
    let u0 = make_app(0, true)
    let u1 = make_app(1, true)
    let u2 = make_app(1, false)

    assert str.eq(u0.tag(), "VStack")
    assert str.eq(u0.id(), "root")
    assert str.eq(u0.class(), "window")
    assert str.eq(u0.prop("gap"), "16")
    assert u0.child_count() == 2
    assert u0.find_id("dec").has_prop("disabled")
    assert !u1.find_id("dec").has_prop("disabled")
    assert u0.find_id("inc").has_prop("primary")
    assert u0.diff_count(u0) == 0
    assert u0.diff_count(u1) > 0
    assert u1.diff_count(u2) > 0
    assert str.contains(u0.to_json(), "\"tag\":\"VStack\"")
    assert str.contains(u0.to_html(), "Count = 0")
}

test "scoped drops inside if-within-for in html and ui views" {
    var items = StrVec.new()
    items.push("a")
    items.push("b")
    items.push("c")
    let n = items.len()
    let out = html {
        ul {
            for i in 0..n {
                if i != 1 {
                    let s = items.get(i)
                    let href = str.concat("/", s)
                    li { a(href: href) { { s } } }
                }
            }
        }
    }
    assert out == "<ul><li><a href=\"/a\">a</a></li><li><a href=\"/c\">c</a></li></ul>"

    let tree = ui {
        VStack {
            for i in 0..n {
                if i != 1 {
                    let s = items.get(i)
                    Text { { s } }
                }
            }
        }
    }
    assert tree.child_count() == 2
}
