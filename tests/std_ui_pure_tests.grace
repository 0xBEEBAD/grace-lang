use std.str
use std.ui_router_pure.{PureRouter}
use std.ui_pure
use std.ui_pure.{PureStyle, PureColor, PureLayout}
use std.web_pure.{PureUiNode}

test "packed RGBA, short hex, rounding, clamping and invalid input" {
    let c = PureColor.parse("  #aBcD ")
    assert c.packed == PureColor.hexa(0xaabbccdd).packed
    assert str.eq(PureColor.parse("#abc").to_css(), "#aabbcc")
    assert str.eq(PureColor.rgb(-1, 256, 0).to_css(), "#00ff00")
    assert str.eq(PureColor.parse("RGB(255, 0, 128)").to_css(), "#ff0080")
    let half = PureColor.parse("rgba(12, 34, 56, .5)")
    assert half.a_u8() == 128
    assert half.packed == PureColor.hex(0x0c2238).alpha(0.5).packed
    assert str.eq(half.to_css(), "rgba(12,34,56,0.502)")
    assert PureColor.transparent().is_set()
    assert !PureColor.parse("#12345g").is_set()
    assert !PureColor.parse("rgb(bad,1,2)").is_set()
    assert !PureColor.parse("rgba(1,2,3)").is_set()
    assert !PureColor.parse("rgb(1,2,3)junk").is_set()
}

test "immutable styles serialize deterministically and merge only explicit declarations" {
    let a = PureStyle.new().p(12.0).color(PureColor.white()).size(120.0, 23.5)
    let b = PureStyle.new().size(120.0, 23.5).color(PureColor.white()).p(12.0)
    assert str.eq(a.to_css(), b.to_css())
    assert str.contains(a.to_css(), "width:120px;height:23.5px;")
    let updated = a.merge(PureStyle.new().w_pct(50.0).pl(0.0).opacity(0.0))
    assert str.contains(updated.to_css(), "width:50%;height:23.5px;")
    assert str.contains(updated.to_css(), "padding-left:0px;color:#ffffff;opacity:0;")
    assert str.contains(a.to_css(), "padding-left:12px;color:#ffffff;")
    let gradient = b.bg_gradient(90.0, PureColor.white(), PureColor.black())
    assert str.contains(gradient.to_css(), "linear-gradient(90deg,#ffffff,#000000)")
    assert !str.contains(gradient.merge(a.bg(PureColor.white())).to_css(), "gradient")
    assert str.contains(gradient.to_css(), "linear-gradient")
}

test "responsive, flex, interaction, typography and animation rules" {
    let s = PureStyle.new().row().wrap().center().flex(2.0).gap_xy(4.0, 8.0)
    let t = s.sticky(10.0).ml_em(1.5).px_clamp(8.0, 5.0, 20.0).pl(0.0)
    let u = t.font_size_clamp(12.0, 1.5, 18.0).bold().letter_spacing(-0.1).truncate()
    let css = u.to_css()
    assert str.contains(css, "flex-direction:row;flex-wrap:wrap;justify-content:center;align-items:center;")
    assert str.contains(css, "flex-grow:2;flex-shrink:1;flex-basis:0px;")
    assert str.contains(css, "position:sticky;top:10px;")
    assert str.contains(css, "padding-right:clamp(8px,5vw,20px);padding-left:0px;margin-left:1.5em;")
    assert str.contains(css, "column-gap:4px;row-gap:8px;")
    assert str.contains(css, "font-size:clamp(12px,1.5vw,18px);font-weight:700;")
    assert str.contains(css, "text-overflow:ellipsis;letter-spacing:-0.1em;")
    let fixed = u.merge(PureStyle.new().font_size(16.0).ml(0.0).absolute().p(10.0))
    assert !str.contains(fixed.to_css(), "clamp(")
    assert str.contains(fixed.to_css(), "position:absolute;")
    assert str.contains(fixed.to_css(), "margin-left:0px;")
    let motion = s.translate(1.0, -2.0).scale(0.75).rotate(15.0).transition(400.0).spring(100.0, 20.0)
    assert str.contains(motion.to_css(), "translate:1px -2px;rotate:15deg;scale:0.75;")
    assert str.contains(motion.to_css(), "transition:all 400ms ease-out;transition-timing-function:linear(0,")
    assert str.ends_with(motion.to_css(), ",1);")
}

test "render semantic elements with shared style rules and nested theme states" {
    let white = PureStyle.new().color(PureColor.white())
    let black = PureStyle.new().color(PureColor.black())
    let shared = white.hover(black).dark(black.hover(white)).light(white.focus(black))
    let variant = shared.hover(PureStyle.new().opacity(0.5)).active(black)
    var root = PureUiNode.elem("VStack", "root", "")
    root.set_prop_i64("gap", 12)
    var heading = PureUiNode.elem("H1", "hero", "headline")
    heading.append_text("Home <&>")
    variant.apply(mut heading)
    root.append_child(heading)
    var i: i64 = 0
    while i < 2 {
        var link = PureUiNode.elem("Link", "nav-$i", "")
        link.set_prop_str("href", "/page?q=hello&n=$i")
        link.append_text("Open")
        shared.apply(mut link)
        root.append_child(link)
        i += 1
    }
    let html = ui_pure.render_ssr(root)
    assert str.contains(html, "<div id=\"root\" class=\"gr-ui gr-col gr-gap\" style=\"--gr-gap:12px;\">")
    assert str.contains(html, "<h1 id=\"hero\"")
    assert str.contains(html, "Home &lt;&amp;&gt;</h1>")
    assert str.contains(html, "<a id=\"nav-1\"")
    assert str.contains(html, "href=\"/page?q=hello&amp;n=1\">Open</a>")
    let key = str.concat(".gr-s", str.from_i64(shared.id))
    let hover = str.concat(key, ":hover{color:#000000;}")
    assert str.find(html, hover) >= 0
    assert str.find(html, hover) == str.rfind(html, hover)
    assert str.contains(html, ":hover{color:#000000;opacity:0.5;}")
    assert str.contains(html, "@media (prefers-color-scheme:dark){")
    assert str.contains(html, ":hover{color:#ffffff;}")
    assert str.contains(html, ":focus{color:#000000;}")
    assert str.contains(html, ":active{color:#000000;}")
    assert str.eq(html, ui_pure.render_ssr(root))
    assert str.eq(root.find_id("hero").text(), "Home <&>")
}

test "static document escapes text and attributes and rejects unsafe tags, props and URLs" {
    var root = PureUiNode.fragment()
    var link = PureUiNode.elem("Link", "\" onclick=\"evil", "<x>")
    link.set_prop_str("href", "java\nscript:alert(1)")
    link.set_prop_str("onclick", "bad()")
    link.append_text("<script>")
    root.append_child(link)
    var unknown = PureUiNode.elem("script", "", "")
    unknown.append_text("alert(1)")
    root.append_child(unknown)
    var input = PureUiNode.elem("Input", "q", "")
    input.set_prop_str("value", "\"&<x>")
    input.set_prop_bool("disabled", false)
    root.append_child(input)
    var toggle = PureUiNode.elem("Switch", "", "")
    toggle.set_prop_bool("checked", true)
    root.append_child(toggle)
    let doc = ui_pure.render_ssr_document(root, "A & B", "Quotes \" <>")
    assert str.contains(doc, "<title>A &amp; B</title>")
    assert str.contains(doc, "content=\"Quotes &quot; &lt;&gt;\"")
    assert str.contains(doc, "id=\"&quot; onclick=&quot;evil\"")
    assert str.contains(doc, "&lt;script&gt;</a>")
    assert !str.contains(doc, "<script")
    assert !str.contains(doc, "href=")
    assert !str.contains(doc, "bad()")
    assert str.contains(doc, "value=\"&quot;&amp;&lt;x&gt;\">")
    assert !str.contains(doc, "</input>")
    assert str.contains(doc, "type=\"checkbox\" role=\"switch\" checked>")
}

test "router preserves URL components, matches complete paths and decodes segments" {
    var r = PureRouter.new("docs//tour/index.html?q=hello+world&tab=2&tab=3#intro?anchor")
    assert str.eq(r.path(), "/docs/tour")
    assert str.eq(r.full_path(), "/docs/tour?q=hello+world&tab=2&tab=3#intro?anchor")
    assert str.eq(r.query_raw(), "q=hello+world&tab=2&tab=3")
    assert str.eq(r.query("q"), "hello world")
    assert str.eq(r.query("tab"), "2")
    assert str.eq(r.hash(), "intro?anchor")
    assert r.matches("/docs/tour")
    assert !r.matches("/docs")
    assert r.matches("/docs/:slug")
    assert str.eq(r.param("/docs/:slug", "slug"), "tour")
    assert str.eq(r.param("/docs/:slug/missing", "slug"), "")
    r.push("/docs/a+b%2Fc/extra%20words#hash?x=1")
    assert str.eq(r.param("/docs/:slug/:x", "slug"), "a+b/c")
    assert str.eq(r.param("/docs/*rest", "rest"), "a+b/c/extra words")
    assert !r.matches("/docs/*rest/bad")
    assert str.eq(r.query_raw(), "")
    r.push("/docs/../")
    assert r.matches("/")
    assert !r.matches("/*")
}

test "history replace preserves forward entries, push branches, manifest deduplicates" {
    var r = PureRouter.new("")
    r.back()
    assert !r.can_back()
    r.push("/docs/")
    r.push("/posts/42?view=top#c9")
    r.back()
    r.replace("/stdlib")
    assert r.can_forward()
    r.forward()
    assert str.eq(r.full_path(), "/posts/42?view=top#c9")
    r.back()
    assert str.eq(r.path(), "/stdlib")
    r.push("/about")
    assert !r.can_forward()
    r.forward()
    assert str.eq(r.path(), "/about")
    r.route("/")
    r.route("/docs/")
    r.route("docs/index.html?x=1")
    assert r.route_count() == 2
    assert str.eq(r.route_at(0), "/")
    assert str.eq(r.route_at(1), "/docs")
    assert str.eq(r.route_at(2), "")
}

fn box_node(widget: str, id: str, style: PureStyle) -> PureUiNode {
    var node = PureUiNode.elem(widget, id, "")
    style.apply(mut node)
    node
}

test "headless flex, grid, overlay and absolute geometry at two viewport sizes" {
    var root = box_node("HStack", "root", PureStyle.new().fill())
    root.append_child(box_node("VStack", "sidebar", PureStyle.new().w(200.0).h_full()))
    var content = box_node("VStack", "main", PureStyle.new().flex(1.0).p(20.0))
    content.set_prop_i64("gap", 16)
    var cards = PureUiNode.elem("Grid", "cards", "")
    cards.set_prop_i64("cols", 3)
    cards.set_prop_i64("gap", 12)
    let card = PureStyle.new().h(80.0)
    cards.append_child(box_node("Box", "c1", card))
    cards.append_child(box_node("Box", "c2", card))
    cards.append_child(box_node("Box", "c3", card))
    cards.append_child(box_node("Box", "c4", card.h(100.0)))
    content.append_child(cards)
    var stage = box_node("ZStack", "stage", PureStyle.new().flex(1.0).relative())
    stage.append_child(box_node("Box", "base", PureStyle.new().fill()))
    stage.append_child(box_node("Box", "badge", PureStyle.new().absolute().top(12.0).right(16.0).size(120.0, 32.0)))
    content.append_child(stage)
    root.append_child(content)

    let layout = PureLayout.compute(root, 1000.0, 600.0)
    assert layout.node_count() == 11
    assert layout.box_w("sidebar") == 200.0
    assert layout.box_h("sidebar") == 600.0
    assert layout.box_x("main") == 200.0
    assert layout.box_w("main") == 800.0
    assert layout.box_x("c1") == 220.0
    assert layout.box_w("c1") > 245.3 && layout.box_w("c1") < 245.4
    assert layout.box_x("c2") > 477.3 && layout.box_x("c2") < 477.4
    assert layout.box_y("c4") == 112.0
    assert layout.box_h("cards") == 192.0
    assert layout.box_y("stage") == 228.0
    assert layout.box_h("base") == 352.0
    assert layout.box_x("badge") == 844.0
    assert layout.box_y("badge") == 240.0
    let narrow = PureLayout.compute(root, 600.0, 500.0)
    assert narrow.box_x("badge") == 444.0
    assert narrow.box_h("base") == 252.0
    assert layout.box_w("main") == 800.0
    let html = ui_pure.render_ssr(root)
    assert str.contains(html, "--gr-cols:3;--gr-gap:12px;")
    assert str.contains(html, "position:absolute;top:12px;right:16px;")
}

test "layout honors alignment, responsive padding, hidden children, and JSON escaping" {
    var root = box_node("HStack", "root", PureStyle.new().px_clamp(10.0, 5.0, 30.0).center().gap(10.0))
    root.append_child(box_node("Box", "a", PureStyle.new().w_pct(50.0).h(50.0)))
    root.append_child(box_node("Box", "gone", PureStyle.new().hidden(true).size(80.0, 80.0)))
    root.append_child(box_node("Box", "b\"\n", PureStyle.new().size(40.0, 20.0).align_self("end")))
    let l = PureLayout.compute(root, 400.0, 100.0)
    assert l.node_count() == 3
    assert !l.has_box("gone")
    assert l.box_w("a") == 180.0
    assert l.box_x("a") == 85.0
    assert l.box_y("a") == 25.0
    assert l.box_x("b\"\n") == 275.0
    assert l.box_y("b\"\n") == 80.0
    assert str.contains(l.layout_json(), "{\"id\":\"b\\\"\\n\",\"x\":275,\"y\":80,\"w\":40,\"h\":20}")
}

test "flex redistributes free space after min and max constraints" {
    var grow = PureUiNode.elem("HStack", "grow", "")
    grow.append_child(box_node("Box", "limit", PureStyle.new().flex(1.0).max_w(80.0)))
    grow.append_child(box_node("Box", "other", PureStyle.new().flex(1.0)))
    let a = PureLayout.compute(grow, 300.0, 100.0)
    assert a.box_w("limit") == 80.0
    assert a.box_w("other") == 220.0
    var shrink = PureUiNode.elem("VStack", "shrink", "")
    shrink.append_child(box_node("Box", "limit", PureStyle.new().h(200.0).min_h(180.0)))
    shrink.append_child(box_node("Box", "other", PureStyle.new().h(200.0)))
    let b = PureLayout.compute(shrink, 100.0, 300.0)
    assert b.box_h("limit") == 180.0
    assert b.box_y("other") == 180.0
    assert b.box_h("other") == 120.0
}

test "style arena reuse and growth preserve independent state slots" {
    ui_pure.reset_styles()
    let base = PureStyle.new().w(32.0).hover(PureStyle.new().color(PureColor.white()))
    var i: i64 = 0
    while i < 256 {
        let altered = base.hover(PureStyle.new().opacity(0.25)).w(i as f64)
        let node = box_node("Button", "test", altered)
        let html = ui_pure.render_ssr(node)
        assert str.contains(html, ":hover{color:#ffffff;opacity:0.25;}")
        i += 1
    }
    assert str.eq(base.to_css(), "width:32px;")
    let original = box_node("Button", "test", base)
    assert str.contains(ui_pure.render_ssr(original), ":hover{color:#ffffff;}")
    let plain = PureUiNode.elem("Button", "plain", "")
    assert !str.contains(ui_pure.render_ssr(plain), "width:32px;")
}
