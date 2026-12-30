// Exercise the same callback boundary used by the window renderer, without
// requiring a display server. A recording can be read by multiple backends.
use std.math
use std.str
use std.ui.{Color, Signal, UiCanvas}
use std.rt_ui_reactive.{nui_record_canvas, nui_draw_canvas, nui_canvas_to_svg, nui_canvas_release, nui_watch_new, nui_watch_begin, nui_watch_end, nui_watch_dirty}

test "canvas records logical coordinates, colors and temporary text for replay" {
    let draws = Signal.new(0)
    let size = Signal.from_f64(12.5)
    let draw = |ctx: UiCanvas| {
        let _ = draws.add(1)
        assert ctx.width() == 240.5 && ctx.height() == 96.0
        let ink = Color.hex(0x123456)
        ctx.clear(Color.white())
        ctx.fill_rect(0.5, 2.0, 3.0, 4.0, ink)
        ctx.stroke_rect(5.0, 6.0, 7.0, 8.0, 1.5, ink)
        ctx.fill_rounded_rect(9.0, 10.0, 20.0, 30.0, 2.0, ink)
        ctx.stroke_rounded_rect(11.0, 12.0, 40.0, 50.0, 3.0, 2.5, ink)
        ctx.fill_circle(19.0, 18.0, 10.0, Color.rgba(10, 20, 30, 0.5))
        ctx.stroke_circle(22.0, 24.0, 8.0, 2.0, ink)
        ctx.line(1.0, 2.0, 3.0, 4.0, 0.75, ink)
        let caption = str.concat("λ<&>", "世界")
        ctx.fill_text(3.0, 5.0, caption, size.get_f64(), ink)
        ctx.fill_text_mono(0.0, 7.0, "Value", 14.0, ink)
        ctx.fill_text_mono_right(ctx.width(), 7.0, "42", 16.0, ink)
    }
    var watch = nui_watch_new()
    nui_watch_begin(mut watch)
    var canvas = nui_record_canvas(240.5, 96.0, draw as i64)
    nui_watch_end()
    defer nui_canvas_release(mut canvas)
    assert !nui_watch_dirty(watch)
    assert canvas.cmds.len() == 11
    let outline = canvas.cmds[4]
    assert str.eq(outline.op, "stroke_rounded_rect")
    assert outline.radius == 3.0 && outline.line_w == 2.5
    assert str.eq(canvas.cmds[8].text, "λ<&>世界")
    size.set_f64(18.0)
    assert nui_watch_dirty(watch)

    let svg = nui_canvas_to_svg(canvas)
    assert str.eq(svg, nui_canvas_to_svg(canvas))
    assert draws.get() == 1
    assert str.contains(svg, "viewBox=\"0 0 240.5 96\"")
    assert str.contains(svg, "<rect width=\"100%\" height=\"100%\" fill=\"#ffffff\"")
    assert str.contains(svg, "x=\"0.5\" y=\"2\" width=\"3\" height=\"4\" fill=\"#123456\"")
    assert str.contains(svg, "stroke-width=\"1.5\"")
    assert str.contains(svg, "rx=\"2\" fill=\"#123456\"")
    assert str.contains(svg, "rx=\"3\" fill=\"none\" stroke=\"#123456\" stroke-width=\"2.5\"")
    assert str.contains(svg, "cx=\"19\" cy=\"18\" r=\"10\" fill=\"rgba(10,20,30,0.502)\"")
    assert str.contains(svg, "cx=\"22\" cy=\"24\" r=\"8\" fill=\"none\"")
    assert str.contains(svg, "<line x1=\"1\" y1=\"2\" x2=\"3\" y2=\"4\"")
    assert str.contains(svg, "font-size=\"12.5\"")
    assert str.contains(svg, "λ&lt;&amp;&gt;世界</text>")
    assert str.contains(svg, "font-weight=\"600\"")
    assert str.contains(svg, "text-anchor=\"end\"")
    assert str.contains(svg, ">42</text>")
}

test "paths and nested transforms restore the full saved state" {
    let draw = |ctx: UiCanvas| {
        let color = Color.black()
        ctx.restore()
        ctx.save()
        ctx.translate(7.0, 8.0)
        ctx.scale(2.0, 0.5)
        ctx.save()
        ctx.rotate(math.PI / 2.0)
        ctx.begin_path()
        ctx.move_to(-0.5, 0.0)
        ctx.line_to(2.0, 3.5)
        ctx.line_to(4.0, 5.0)
        ctx.close_path()
        ctx.fill_path(color)
        ctx.stroke_path(1.25, color)
        ctx.restore()
        ctx.begin_path()
        ctx.fill_path(color)
        ctx.fill_circle(1.0, 2.0, 3.0, color)
        ctx.restore()
        ctx.rotate(math.PI)
    }
    let svg = nui_draw_canvas(80.0, 64.0, draw as i64)
    assert str.contains(svg, "<g transform=\"translate(7,8)\"><g transform=\"scale(2,0.5)\"><g transform=\"rotate(90)\">")
    assert str.contains(svg, "<path d=\"M-0.5 0L2 3.5L4 5Z\" fill=\"#000000\"/>")
    assert str.contains(svg, "stroke-width=\"1.25\"/></g><circle")
    assert str.ends_with(svg, "</g></g><g transform=\"rotate(180)\"></g></svg>")
    assert !str.contains(svg, "<path d=\"\"")
}

fn gradient_id(svg: str) -> str {
    let prefix = "<linearGradient id=\""
    let start = str.find(svg, prefix) + str.len(prefix)
    let end = str.find_from(svg, "\"", start)
    assert start >= str.len(prefix) && end > start
    str.slice(svg, start, end)
}

test "gradients use the requested angle and distinct IDs across inline canvases" {
    let draw = |ctx: UiCanvas| {
        ctx.fill_gradient_rect(1.0, 2.0, 10.0, 20.0, 2.5, Color.white(), Color.black(), 90.0)
    }
    let a = nui_draw_canvas(40.0, 30.0, draw as i64)
    let b = nui_draw_canvas(40.0, 30.0, draw as i64)
    let id = gradient_id(a)
    assert !str.eq(id, gradient_id(b))
    assert str.contains(a, "x1=\"1\" y1=\"12\" x2=\"11\" y2=\"12\"")
    assert str.contains(a, "offset=\"0%\" stop-color=\"#ffffff\"")
    assert str.contains(a, "offset=\"100%\" stop-color=\"#000000\"")
    assert str.contains(a, "rx=\"2.5\" fill=\"url(#$id)\"")
}
