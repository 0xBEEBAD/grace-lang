// Unified Compile-Time View DSL (`html { ... }` for Web SSR/Wasm + `ui { ... }` for Native UI)

use std.web
use std.str

fn nav_bar(active: str) -> str {
    html {
        nav.top-nav {
            a.brand(href: "/") { "grace" }
            for i in 0..2 {
                let label = if i == 0 { "docs" } else { "spec" }
                let cls = if str_eq(active, label) { "active" } else { "" }
                a.item(href: "/$label", class: cls) { {label} }
            }
        }
    }
}

fn counter_widget(count: i64) -> UiNode {
    ui {
        VStack#counter.card(gap: 12, padding: 16) {
            Text.heading { "Count: $count" }
            HStack(gap: 8) {
                Button#dec.secondary(on_click: "dec", disabled: count <= 0) { "-" }
                Button#inc.primary(on_click: "inc") { "+" }
            }
        }
    }
}

test "unified html and native ui view dsl" {
    let nav = nav_bar("docs")
    assert str_contains(nav, "<a class=\"item active\" href=\"/docs\">docs</a>")
    assert str_contains(nav, "<a class=\"item\" href=\"/spec\">spec</a>")

    let w0 = counter_widget(0)
    let w1 = counter_widget(1)
    assert str_eq(w0.tag(), "VStack")
    assert str_eq(w0.id(), "counter")
    assert w0.find_id("dec").has_prop("disabled")
    assert !w1.find_id("dec").has_prop("disabled")
    assert w0.diff_count(w1) > 0
}
