// Build with --backend native --target macos-arm64 or macos-x64. The
// default run and test blocks never show a window. Pass --window file.png
// on a Mac to exercise the actual event loop and WKWebView snapshot.
use std.fs
use std.str
use std.sys
use std.ui
use std.ui.{App, Color, Signal, StrSignal, Style, UiCanvas}

fn appkit_probe() {
    let app = App.new("Grace host probe")
    if str.eq(sys.os(), "macos") {
        let backend = app.backend()
        assert str.eq(backend, "appkit") || str.eq(backend, "headless")
        assert str.eq(backend, ui.backend())
        if str.eq(backend, "headless") { assert !app.is_webview_available() }
    }
    let win = app.window("No display required", 480, 320)
    let changes = StrSignal.new("")
    let clicks = Signal.new(0)
    win.render(|| {
        let count = clicks.get()
        ui {
            VStack(style: Style.new().fill().p(12), gap: 8) {
                Input#query(on_change: |s| { changes.set(s) })
                Button#button(on_click: || { let _ = clicks.add(1) }) { "Pressed $count" }
                Canvas#canvas(style: Style.new().h(80), on_draw: |c| {
                    c.fill_rounded_rect(2.0, 2.0, 120.0, 60.0, 6.0, Color.hex(0x6366f1))
                    c.fill_text(8.0, 20.0, "Grace", 16.0, Color.white())
                })
            }
        }
    })
    win.mount_headless()
    assert str.eq(app.backend(), "headless")
    assert win.type_into("query", "苹果")
    assert str.eq(changes.get(), "苹果")
    assert win.click_id("button")
    assert str.eq(win.node_text("button"), "Pressed 1")
    assert win.box_h("canvas") == 80.0
    if str.eq(sys.os(), "macos") {
        assert str.eq(win.open_file_dialog("No panel", "png"), "")
        assert str.eq(win.save_file_dialog("No panel", "test.png"), "")
        assert !app.open_url("")
    }
    win.close()
    assert !win.screenshot("")
}

fn appkit_live(path: str) -> i64 with fs.Read {
    let app = App.new("Grace AppKit")
    assert str.eq(app.backend(), "appkit")
    assert str.len(path) > 0 && !fs.exists(path)
    let web = app.is_webview_available()
    let win = app.window("AppKit verification", 560, 490)
    let received = StrSignal.new("")
    let saved = Signal.from_bool(false)
    let changed = Signal.from_bool(false)
    win.min_size(400, 420)
    win.set_titlebar_style("unified")
    win.render(|| {
        let on = changed.get_bool()
        ui {
            VStack(style: Style.new().fill().p(26), gap: 12) {
                HStack(gap: 10) {
                    Input#field(value: "Hello 苹果", style: Style.new().w(200))
                    Switch#toggle(checked: on, on_toggle: |v| { changed.set_bool(v) })
                }
                TextArea#area(value: "Native editor", style: Style.new().h(68))
                Canvas#plot(style: Style.new().h(80), on_draw: |c| {
                    c.fill_gradient_rect(0.0, 0.0, c.width(), 80.0, 8.0, Color.hex(0x4f46e5), Color.hex(0x0284c7), 90.0)
                    c.save()
                    c.translate(25.0, 40.0)
                    c.fill_circle(0.0, 0.0, 10.0, Color.white())
                    c.restore()
                    c.fill_text(50.0, 30.0, "Native Canvas", 16.0, Color.white())
                })
                if web {
                    ZStack(style: Style.new().h(170)) {
                        WebView#page(style: Style.new().fill(), html: "<p>Grace WebKit</p><script>grace.postMessage('ready')</script>",
                            on_message: |s| { received.set(s) })
                        Text(style: Style.new().absolute().right(10).top(10).z_index(1).bg(Color.white()).color(Color.black())) { "Overlay" }
                    }
                }
            }
        }
    })
    let _ = app.after(200, || {
        win.set_size(600, 520)
        win.set_focus("field")
        let _ = win.click_id("toggle")
    })
    // WebKit may need to start a content process on a cold launch.
    let _ = app.on_interval(500, || {
        if web && !str.eq(received.get(), "reply") {
            win.webview_eval_js("page", "grace.postMessage('reply')")
        } else {
            saved.set_bool(win.screenshot(path))
            win.close()
        }
    })
    let _ = app.after(10000, || { app.quit() })
    let result = app.run()
    assert result == 0 && changed.get_bool() && saved.get_bool()
    if web { assert str.eq(received.get(), "reply") }
    let png = fs.read_bytes(path)
    assert png.len() > 32 && png[0] == 137 && png[1] == 80 && png[2] == 78 && png[3] == 71
    let width = png[18] * 256 + png[19]
    let height = png[22] * 256 + png[23]
    assert width >= 600 && height >= 520
    result
}

fn main() -> i64 with fs.Read {
    appkit_probe()
    if str.eq(sys.arg(1), "--window") { return appkit_live(sys.arg(2)) }
    0
}

test "native display probe and headless AppKit guards" { appkit_probe() }
