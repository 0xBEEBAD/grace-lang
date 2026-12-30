// Linux GTK smoke tests. The default run never maps a window or writes to
// the desktop clipboard. Run the live tests on a private display, e.g.
// xvfb-run -a env GRACE_GTK_TEST_PRIVATE_DISPLAY=1 grace test tests/native_gtk_tests.grace
use std.fs
use std.str
use std.sys
use std.ui.{App, Color, Signal, StrSignal, Style}

fn private_display() -> bool {
    str.eq(sys.os(), "linux") && str.eq(sys.env("GRACE_GTK_TEST_PRIVATE_DISPLAY"), "1")
}

fn gtk_output(name: str) -> str {
    fs.path_join(sys.temp_dir(), "grace-gtk-" + str.from_i64(sys.pid()) + "-" + name + ".png")
}

test "GTK runs one initial layout and exits when no display server is configured" {
    if !str.eq(sys.os(), "linux") { return }
    if !sys.has_env("DISPLAY") && !sys.has_env("WAYLAND_DISPLAY") && !sys.has_env("WAYLAND_SOCKET") {
        let app = App.new("No display")
        let win = app.window("Headless", 300, 170)
        win.render(|| { ui { Text#label { "No display required" } } })
        assert str.eq(app.backend(), "headless")
        assert !app.is_webview_available()
        assert app.run() == 0
        assert win.render_count() == 1
        assert str.eq(win.node_text("label"), "No display required")
        assert str.eq(win.open_file_dialog("Open", "*.txt"), "")
        assert str.eq(win.save_file_dialog("Save", "notes.txt"), "")
        assert !app.open_url("")
    }
}

test "GTK offscreen capture replays the retained drawing without re-running its callback" {
    if !str.eq(sys.os(), "linux") { return }
    let app = App.new("Offscreen")
    let win = app.window("Capture", 280, 150)
    let draws = Signal.new(0)
    win.render(|| {
        ui {
            VStack(style: Style.new().fill().p(12).bg(Color.white())) {
                Canvas#graph(style: Style.new().h(76).w_full(), on_draw: |c| {
                    let _ = draws.add(1)
                    c.clear(Color.hex(0x334455))
                    c.fill_gradient_rect(8.0, 4.0, 112.5, 30.0, 5.0, Color.white(), Color.black(), 90.0)
                    c.begin_path()
                    c.move_to(144.0, 8.0)
                    c.line_to(160.0, 48.0)
                    c.line_to(192.0, 16.0)
                    c.close_path()
                    c.fill_path(Color.black())
                    c.stroke_path(2.0, Color.white())
                    c.fill_text(8.0, 40.0, "GTK ✓", 14.0, Color.white())
                })
                Input#edit(value: "Grace")
            }
        }
    })
    win.mount_headless()
    assert draws.get() == 1
    assert !win.screenshot("")
    let path = gtk_output("layout")
    let captured = win.screenshot(path)
    // The desktop libraries are optional on a headless build machine.
    if private_display() { assert captured }
    if captured {
        let png = fs.read_bytes(path)
        assert fs.remove(path)
        assert png.len() > 100
        assert png.read_u32_be(0) == 0x89504e47
        assert png.read_u32_be(16) == 280 && png.read_u32_be(20) == 150
        assert draws.get() == 1
    }
}

test "GTK private display dispatches timers, keeps native editors and captures the composed scene" {
    if private_display() {
        let app = App.new("GTK smoke")
        assert str.eq(app.backend(), "gtk4")
        let win = app.window("GTK smoke", 460, 320)
        let other = app.window("Second window", 240, 160)
        let label = StrSignal.new("first")
        let changes = Signal.new(0)
        let closed = Signal.new(0)
        let path = gtk_output("live")
        win.set_decorated(false)
        win.render(|| {
            let value = label.get()
            ui {
                VStack(style: Style.new().fill().p(12).gap(4)) {
                    Input#field(value: value, on_change: |s| { let _ = changes.add(1) })
                    TextArea#notes(value: value)
                    Switch#toggle(checked: true)
                    Text(style: Style.new().z_index(1)) { "Overlay" }
                }
            }
        })
        other.render(|| { ui { Text { "Another window" } } })
        other.on_close(|| { let _ = closed.add(1) })
        win.on_close(|| { let _ = closed.add(1) })
        let _ = app.after(80, || {
            app.clipboard_set("Grace — 值")
            assert str.eq(app.clipboard_get(), "Grace — 值")
            win.set_focus("field")
            label.set("updated")
            win.set_title("Updated")
            other.close()
        })
        let _ = app.after(340, || {
            assert str.eq(win.node_text("field"), "updated")
            assert changes.get() == 0
            assert win.screenshot(path)
            win.close()
        })
        assert app.run() == 0
        assert closed.get() == 2
        let png = fs.read_bytes(path)
        assert fs.remove(path)
        assert png.read_u32_be(0) == 0x89504e47
        assert png.read_u32_be(16) > 0 && png.read_u32_be(20) > 0
    }
}

test "WebKitGTK private display routes document messages and JavaScript results by view id" {
    if private_display() {
        let app = App.new("WebKitGTK")
        if app.is_webview_available() {
            let win = app.window("WebKitGTK", 400, 300)
            let result = StrSignal.new("")
            win.render(|| {
                ui {
                    WebView#browser(
                        style: Style.new().fill(),
                        html: "<body><script>window.grace.postMessage('ready')</script></body>",
                        on_message: |msg| {
                            if str.eq(msg, "ready") {
                                win.webview_eval_js("browser", "window.grace.postMessage('received')")
                            } else {
                                result.set(msg)
                                app.quit()
                            }
                        }
                    )
                }
            })
            let _ = app.after(6000, || { app.quit() })
            assert app.run() == 0
            assert str.eq(result.get(), "received")
        }
    }
}
