use std.math
use std.str
use std.ui
use std.ui.{Signal, StrSignal}
use std.rt_ui_reactive.{nui_revision, nui_invalidate, nui_watch_new, nui_watch_begin, nui_watch_end, nui_watch_dirty}

// The registrations and their captures must outlive this function.
fn install_listeners(count: Signal, label: StrSignal, total: Signal, last: StrSignal) {
    let prefix = str.concat("seen", ":")
    count.on_change(|value| { let _ = total.add(value) })
    count.on_change(|value| { label.set(str.from_i64(value)) })
    label.on_change(|text| { last.set(str.concat(prefix, text)) })
}

test "listeners see each distinct change while nested batches commit one revision" {
    let count = Signal.new(0)
    let label = StrSignal.new("")
    let total = Signal.new(0)
    let last = StrSignal.new("")
    install_listeners(count, label, total, last)

    let before = nui_revision()
    ui.batch(|| {
        count.set(0)
        assert count.add(0) == 0
        label.set("")
    })
    assert nui_revision() == before
    ui.batch(|| {
        count.set(2)
        count.set(2)
        assert str.eq(last.get(), "seen:2")
        ui.batch(|| {
            assert count.add(3) == 5
            assert nui_revision() == before
            assert total.get() == 7
        })
        assert nui_revision() == before
        count.set(-1)
    })
    assert nui_revision() == before + 1
    assert total.get() == 6
    assert str.eq(last.get(), "seen:-1")
}

test "numeric signal views preserve float bits and normalize booleans" {
    let n = Signal.from_f64(-3.125)
    assert n.get_f64() == -3.125
    assert n.peek() == math.f64_to_bits(-3.125)
    let before = nui_revision()
    n.set_f64(-3.125)
    assert nui_revision() == before
    n.set_f64(0.125)
    assert n.get() == math.f64_to_bits(0.125)
    assert n.get_f64() == 0.125
    let flag = Signal.from_bool(true)
    assert flag.get() == 1
    assert !flag.toggle()
    assert !flag.get_bool()
    flag.set(-9)
    assert flag.get_bool()
    flag.set_bool(true)
    assert flag.peek() == 1
}

test "string snapshots survive replacement and listeners receive complete UTF-8" {
    let text = StrSignal.new(str.concat("λ", "界"))
    let last = StrSignal.new("")
    let changes = Signal.new(0)
    text.on_change(|s| {
        last.set(s)
        let _ = changes.add(1)
    })
    let old = text.get()
    let snapshot = text.peek()
    assert text.len() == 5
    text.set("λ界")
    assert changes.get() == 0
    text.set(str.concat("é", "中"))
    assert changes.get() == 1
    assert str.eq(last.get(), "é中")
    assert str.eq(old, "λ界")
    assert str.eq(snapshot, "λ界")
    text.set("")
    assert changes.get() == 2
    assert last.len() == 0
}

test "render dependencies are local, nestable and replaced on each pass" {
    let value = Signal.from_f64(0.25)
    let text = StrSignal.new("λ")
    let ignored = Signal.new(6)
    var first = nui_watch_new()
    var second = nui_watch_new()
    nui_watch_begin(mut first)
    assert value.get_f64() == 0.25
    assert str.eq(text.peek(), "λ")
    nui_watch_begin(mut second)
    assert text.len() == 2
    assert ignored.peek() == 6
    nui_watch_end()
    assert value.get_f64() == 0.25
    nui_watch_end()
    ignored.set(7)
    assert !nui_watch_dirty(first) && !nui_watch_dirty(second)
    value.set_f64(0.5)
    assert nui_watch_dirty(first) && !nui_watch_dirty(second)

    nui_watch_begin(mut first)
    assert str.eq(text.get(), "λ")
    nui_watch_end()
    value.set_f64(0.75)
    assert !nui_watch_dirty(first)
    ui.batch(|| {
        text.set("abc")
        assert !nui_watch_dirty(first) && !nui_watch_dirty(second)
    })
    assert nui_watch_dirty(first) && nui_watch_dirty(second)

    nui_watch_begin(mut second)
    assert ignored.add(1) == 8
    nui_watch_end()
    ignored.set(9)
    assert !nui_watch_dirty(second)
    nui_invalidate()
    assert nui_watch_dirty(second)
}

test "listeners added while notifying start on the following change" {
    let signal = Signal.new(0)
    let hits = Signal.new(0)
    signal.on_change(|v| {
        if v == 1 {
            signal.on_change(|next| { let _ = hits.add(next) })
        }
    })
    signal.set(1)
    assert hits.get() == 0
    signal.set(3)
    assert hits.get() == 3
}
