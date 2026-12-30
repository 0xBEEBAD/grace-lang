use std.rt_ui_rpc.{nui_rpc_status, nui_rpc_dispatch}

struct Client {
    value: i64,
}

impl Client {
    fn rpc(self, n: i64) -> i64 { self.value + n }
}

test "no server declarations leave the dispatcher empty and ordinary rpc methods usable" {
    assert nui_rpc_status("missing") == 404
    assert nui_rpc_dispatch("missing", "[]") == "{\"ok\":false,\"error\":\"unknown rpc function\"}"
    let client = Client { value: 4 }
    assert client.rpc(3) == 7
}
