use std.ui
use std.ui.{App, Signal, StrSignal, Color, Style}
use std.str

test "headless windows follow conditional reads and one render per batch" {
    let app = App.new("Watch")
    let first = app.window("First", 400, 300)
    let second = app.window("Second", 400, 300)
    let active = Signal.from_bool(true)
    let left = StrSignal.new("left")
    let right = StrSignal.new("right")
    first.render(|| {
        let label = if active.get_bool() { left.get() } else { right.get() }
        ui { Text#label { "$label" } }
    })
    second.render(|| {
        let n = right.len()
        ui { Text#length { "$n" } }
    })
    first.mount_headless()
    second.mount_headless()
    assert first.render_count() == 1 && second.render_count() == 1
    assert str.eq(first.node_text("label"), "left")
    right.set("hidden")
    first.step(16)
    second.step(16)
    assert first.render_count() == 1 && second.render_count() == 2
    assert str.eq(second.node_text("length"), "6")
    ui.batch(|| {
        active.set_bool(false)
        right.set("new")
        right.set("visible")
    })
    first.step(16)
    second.step(16)
    assert first.render_count() == 2 && second.render_count() == 3
    assert str.eq(first.node_text("label"), "visible")
    left.set("stale")
    first.step(16)
    assert first.render_count() == 2
    first.invalidate()
    first.step(16)
    second.step(16)
    assert first.render_count() == 3 && second.render_count() == 3
}

test "canvas subscribes during draw and does not subscribe to the draw counter" {
    let app = App.new("Draw")
    let win = app.window("Window", 400, 300)
    let radius = Signal.from_f64(2.0)
    let draws = Signal.new(0)
    win.render(|| {
        ui {
            VStack(style: Style.new().fill()) {
                Canvas#plot(style: Style.new().size(120, 64), on_draw: |ctx| {
                    let _ = draws.add(1)
                    ctx.fill_circle(ctx.width() / 2.0, ctx.height() / 2.0, radius.get_f64(), Color.hex(0x445566))
                })
            }
        }
    })
    win.mount_headless()
    win.step(16)
    assert draws.peek() == 1
    radius.set_f64(4.25)
    win.step(16)
    assert draws.peek() == 2
    let html = win.render_ssr()
    assert str.contains(html, "<svg id=\"plot\"")
    assert str.contains(html, "<circle cx=\"60\" cy=\"32\" r=\"4.25\" fill=\"#445566\"")
    win.close()
}
