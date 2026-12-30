// Drive the native app's desktop queue without opening a display.
use std.rt_ui_core.{NuiApp, grace_nui_app_new}
use std.rt_ui_ssr.{
    grace_nui_app_set_api_base, grace_nui_app_start_server_bg, grace_nui_app_stop_server,
    nui_ssr_step, nui_ssr_finish,
}
use std.str
use std.thread
use std.ui.{Signal}

@server
fn ssr_async_next(value: i64) -> i64 { value + 1 }

test "desktop RPC workers publish results only to the UI thread and join on shutdown" {
    var app = grace_nui_app_new("Background")
    let port = grace_nui_app_start_server_bg(mut app, 0, "")
    assert port > 0
    grace_nui_app_set_api_base(mut app, "http://127.0.0.1:" + str.from_i64(port))
    app.running = true
    let ui_thread = thread.current_id()
    let calls = Signal.new(0)
    let total = Signal.new(0)
    for i in 0..8 {
        ssr_async_next.rpc_with_status(i, |status, value| {
            assert thread.current_id() == ui_thread
            assert status == 200
            let _ = total.add(value)
            let _ = calls.add(1)
        })
    }
    assert calls.get() == 0
    var frames = 0
    while calls.get() < 8 && frames < 3000 {
        nui_ssr_step(mut app)
        thread.sleep_ns(1000000)
        frames += 1
    }
    assert calls.get() == 8 && total.get() == 36
    ssr_async_next.rpc(99, |value| {
        assert thread.current_id() == ui_thread
        let _ = total.add(value)
    })
    assert total.get() == 36
    app.running = false
    nui_ssr_finish(mut app)
    assert total.get() == 136
    assert app.fetches.len() == 0
    grace_nui_app_stop_server(mut app)
}
