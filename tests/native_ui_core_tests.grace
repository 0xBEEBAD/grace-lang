use std.str
use std.ui
use std.ui.{App, Signal, StrSignal, Style}
use std.web_pure.{PureUiNode}

test "window metadata, theme inheritance, resize, and close are independent" {
    let app = App.new("Session")
    let first = app.window("Document", 560, 300)
    let second = app.window("Inspector", 320, 200)
    let closes = Signal.new(0)
    first.on_close(|| { let _ = closes.add(1) })
    first.render(|| { ui { Box#main(style: Style.new().fill()) } })
    second.render(|| { ui { Box#main(style: Style.new().fill()) } })
    app.set_theme("light")
    second.set_theme("dark")
    assert app.run_frames(0, 16) == 0
    assert !first.is_dark() && second.is_dark()
    first.set_size(710, 480)
    assert first.width() == 710 && first.height() == 480
    assert first.box_w("main") == 710.0 && first.box_h("main") == 480.0
    assert second.box_w("main") == 320.0 && second.box_h("main") == 200.0
    first.close()
    first.close()
    app.set_theme("dark")
    second.set_theme("system")
    let _ = app.run_frames(1, 16)
    assert closes.get() == 1
    assert first.render_count() == 1
    assert second.is_dark() && second.render_count() == 2
}

test "timer callbacks can cancel a later timer and enqueue the next frame" {
    let app = App.new("Clock")
    let cancelled = Signal.new(0)
    let fired = Signal.new(0)
    let _ = app.after(4, || {
        app.cancel_timer(cancelled.get())
        let _ = fired.add(1)
        let _ = app.after(1, || { let _ = fired.add(10) })
    })
    cancelled.set(app.on_interval(4, || { let _ = fired.add(100) }))
    assert app.run_frames(1, 4) == 1
    assert fired.get() == 1
    let _ = app.run_frames(3, 4)
    assert fired.get() == 11
}

test "pointer targeting respects stacking, focus, disabled controls and modifiers" {
    let app = App.new("Events")
    let win = app.window("Events", 240, 120)
    let target = StrSignal.new("")
    let key = StrSignal.new("")
    let clicks = Signal.new(0)
    win.on_key(|ev| {
        if ev.shift() && ev.meta() && !ev.ctrl() && !ev.alt() {
            key.set(ev.target_id() + "/" + ev.kind() + "/" + ev.key() + "/" + ev.text())
        }
    })
    win.render(|| {
        ui {
            ZStack(style: Style.new().fill()) {
                Button#top(style: Style.new().size(80, 40).z_index(3), on_click: |ev| {
                    if ev.x() == 20.0 && ev.y() == 15.0 && ev.dx() == 0.0 && ev.dy() == 0.0 {
                        target.set(ev.kind() + "/" + ev.target_id())
                    }
                }) { "Top" }
                Button#off(disabled: true, style: Style.new().size(120, 40).z_index(2),
                    on_click: || { let _ = clicks.add(1) }) { "Off" }
                Button#base(style: Style.new().size(160, 40),
                    on_click: || { let _ = clicks.add(1) }) { "Base" }
            }
        }
    })
    win.mount_headless()
    assert win.click_at(20.0, 15.0)
    assert str.eq(target.get(), "click/top")
    assert !win.click_at(100.0, 15.0)
    assert clicks.get() == 0
    win.press_key("A", ui.MOD_SHIFT | ui.MOD_META)
    assert str.eq(key.get(), "top/keydown/A/A")
    assert win.click_at(140.0, 15.0)
    assert clicks.get() == 1
    assert !win.click_id("missing")
}

test "keyed scroll state follows the widget and clamps when the content shrinks" {
    let app = App.new("Keys")
    let win = app.window("Keys", 360, 160)
    let reverse = Signal.from_bool(false)
    let small = Signal.from_bool(false)
    let view = Style.new().size(140, 100)
    win.render(|| {
        let swapped = reverse.get_bool()
        let h = if small.get_bool() { 40.0 } else { 500.0 }
        ui {
            HStack#root(style: Style.new().fill()) {
                if swapped { ScrollView#other(key: "other", style: view) { Box(style: Style.new().h(500)) } }
                ScrollView#pane(key: "main", style: view) {
                    Box#content(style: Style.new().h(h))
                }
                if !swapped { ScrollView#other(key: "other", style: view) { Box(style: Style.new().h(500)) } }
            }
        }
    })
    win.mount_headless()
    win.scroll_to("pane", 0.0, 75.0)
    assert win.box_y("content") == -75.0
    reverse.set_bool(true)
    win.step(16)
    assert win.box_x("pane") > 0.0 && win.box_y("content") == -75.0
    small.set_bool(true)
    win.step(16)
    assert win.box_y("content") == 0.0
}

test "a nested builder cursor restores the parent and borrowed views retain no ownership" {
    var tree = PureUiNode.elem("VStack", "doc", "")
    let root = tree.begin_child("Button", "open", "")
    let outer = tree.begin_child("Text", "caption", "")
    tree.append_text("Open")
    tree.end_child(outer)
    tree.set_prop_str("name", "primary")
    tree.end_child(root)
    let second = tree.begin_child("Text", "status", "")
    tree.append_text("Ready")
    tree.end_child(second)
    let edge = tree.first_edge()
    let button = tree.child_view(edge)
    assert str.eq(button.prop("name"), "primary")
    assert str.eq(button.text(), "Open")
    assert str.eq(tree.child_view(tree.next_edge(edge)).text(), "Ready")
    assert str.eq(tree.child(0).child(0).id(), "caption")
    assert str.eq(tree.text(), "OpenReady")
}

test "headless clipboard is private to each app even when a secondary window mounts first" {
    let a = App.new("First")
    let _ = a.window("A", 200, 100)
    let second = a.window("B", 200, 100)
    second.mount_headless()
    let b = App.new("Other")
    let _ = b.run_frames(0, 16)
    a.clipboard_set("one\n两")
    assert str.eq(b.clipboard_get(), "")
    b.clipboard_set("other")
    assert str.eq(a.clipboard_get(), "one\n两")
    a.clipboard_set("")
    assert str.eq(a.clipboard_get(), "")
    assert str.eq(b.clipboard_get(), "other")
}

test "input callbacks can synchronously render and finish the original event" {
    let app = App.new("Nested render")
    let win = app.window("Form", 400, 250)
    let value = StrSignal.new("old")
    let observed = StrSignal.new("")
    win.render(|| {
        let current = value.get()
        ui {
            Input#field(value: current,
                on_change: |next| {
                    value.set(next)
                    assert str.eq(win.node_text("field"), next)
                },
                on_input: |next| { observed.set(current + "/" + next) }
            )
        }
    })
    win.mount_headless()
    assert win.type_into("field", "new")
    assert str.eq(observed.get(), "old/new")
    assert win.type_into("field", "next")
    assert str.eq(observed.get(), "new/next")
}

test "style slots remain local to each window and preserve external styles" {
    let app = App.new("Style ownership")
    let main = app.window("First", 400, 250)
    let side = app.window("Second", 400, 250)
    let base = Style.new().size(100, 25).p(2)
    let n = Signal.from_f64(80.0)
    main.render(|| {
        let width = n.get_f64()
        ui { Box#main(style: base.w(width).hover(Style.new().w(190))) }
    })
    side.render(|| { ui { Box#side(style: base.w(175)) } })
    main.mount_headless()
    side.mount_headless()
    for i in 0..64 {
        n.set_f64((i + 80) as f64)
        main.step(16)
        side.set_size(400 + i, 250)
        assert main.box_w("main") == (i + 80) as f64
        assert side.box_w("side") == 175.0
    }
    main.hover_at(10.0, 10.0)
    assert main.box_w("main") == 190.0
    side.render(|| { ui { Box#base(style: base) } })
    side.step(16)
    assert side.box_w("base") == 100.0
}
