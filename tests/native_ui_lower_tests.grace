// Public UI declarations drive native argument types and callback inference.
use std.str
use std.ui
use std.ui.{App, Color, Signal, StrSignal, Style}
use std.web.{UiNode}

test "UI numeric arguments convert in both directions and node properties retain precision" {
    let count = Signal.new(16.0)
    assert count.get() == 16
    assert count.add(-3.75) == 13
    let value = Signal.from_f64(22)
    assert value.get_f64() == 22.0
    value.set_f64(7)
    let node = ui {
        Box#box(opacity: 0.625, value: value.get_f64(), style: Style.new().p(2).bg(Color.rgba(16, 32, 64, 1)))
    }
    assert node.prop_f64("opacity", 0) == 0.625
    assert node.prop_f64("value", 0) == 7.0
    assert node.prop_f64("absent", 19) == 19.0
}

test "UI closures infer string and integer parameter types from method declarations" {
    let label = StrSignal.new("")
    let size = Signal.new(0)
    let flag = Signal.from_bool(false)
    label.on_change(|s| { size.set(str.len(s)) })
    size.on_change(|n| { flag.set_bool(n > 3) })
    ui.batch(|| { label.set("blue") })
    assert size.get() == 4 && flag.get_bool()
    label.set("red")
    assert size.get() == 3 && !flag.get_bool()
}

test "UI child cursors restore the parent across nested loops and format float text" {
    let badge = ui { Text#badge { "badge" } }
    let root = ui {
        VStack#root {
            for i in 0..12 {
                HStack(index: i) { Text { {i} } }
            }
            Box#values { {1.25} {badge} }
        }
    }
    assert root.child_count() == 13
    assert root.child(11).text() == "11"
    assert root.find_id("values").text() == "1.25badge"
    assert badge.text() == "badge"
}

fn make_button(label: StrSignal) -> UiNode {
    let prefix = str.concat("clicked", " ")
    ui {
        Box(style: Style.new().fill()) {
            Button#go(style: Style.new().size(96, 32), on_click: || {
                label.set(str.concat(prefix, "go"))
            }) { "Go" }
        }
    }
}

test "UI callbacks keep captured strings alive after their builder returns" {
    let label = StrSignal.new("")
    let app = App.new("Native UI")
    let win = app.window("Capture", 240, 120)
    win.render(|| { make_button(label) })
    win.on_key(|event| { label.set(event.key()) })
    win.mount_headless()
    assert win.box_w("go") == 96.0 && win.box_h("go") == 32.0
    assert win.click_id("go")
    assert label.get() == "clicked go"
    win.press_key("Enter", 0)
    assert label.get() == "Enter"
    win.close()
}
