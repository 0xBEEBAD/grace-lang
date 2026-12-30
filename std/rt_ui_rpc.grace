//! Typed @server RPC shared by headless calls and the live UI server.
use std.collections.{Dict, StrMap}
use std.http
use std.json_pure.{PureJsonDoc, PureJsonBuilder}
use std.math
use std.str
use std.rt_str.{grace_str_free}

// Registered by the generated entry point, before starting any HTTP workers.
// The maps are read-only once the application begins running.
static mut rpc_handlers: StrMap = 0
static mut rpc_signatures: Dict = 0
static mut rpc_base: str = ""
static mut rpc_fetch: i64 = 0

// Standard public JSON tags, also used by compiler.mir_rpc.
const RPC_VOID: i64 = 0
const RPC_BOOL: i64 = 1
const RPC_INT: i64 = 2
const RPC_FLOAT: i64 = 3
const RPC_STR: i64 = 4
const RPC_ARRAY: i64 = 5

pub fn grace_nui_rpc_register(name: str, adapter: i64, signature: str) {
    if __mem.ptr_of(rpc_handlers) == 0 {
        rpc_handlers = StrMap.new()
        rpc_signatures = Dict.new()
    }
    rpc_handlers.insert(name, adapter)
    rpc_signatures.set(name, signature)
}

pub fn nui_rpc_status(name: str) -> i64 {
    if rpc_handlers.contains(name) { 200 } else { 404 }
}

fn rpc_arguments_match(doc: PureJsonDoc, sig: str) -> bool {
    if doc.root_kind() != RPC_ARRAY || doc.len() != str.len(sig) { return false }
    for i in 0..doc.len() {
        let key = str.from_i64(i)
        let actual = doc.path_kind(key)
        let expected = sig[i]
        if actual != expected && !(actual == RPC_INT && expected == RPC_FLOAT) { return false }
    }
    true
}

pub fn nui_rpc_dispatch(name: str, body: str) -> str {
    var out = PureJsonBuilder.new()
    let adapter = rpc_handlers.get_or(name, 0)
    if adapter == 0 {
        let msg = if str.is_empty(name) { "missing rpc function name" } else { "unknown rpc function" }
        grace_nui_rpc_reply(mut out, __mem.ptr_of(msg), RPC_VOID, 1, RPC_STR)
    } else {
        let doc = PureJsonDoc.parse(if str.is_empty(body) { "[]" } else { body })
        let sig = rpc_signatures.get(name)
        if rpc_arguments_match(doc, sig) {
            let _ = __mem.call_fn_ptr2(adapter, __mem.ptr_of(doc), __mem.ptr_of(out))
        } else {
            grace_nui_rpc_reply(mut out, __mem.ptr_of("invalid rpc arguments"), RPC_VOID, 1, RPC_STR)
        }
    }
    out.finish()
}

// The generated adapter has already converted the return register to bits.
// Serialize immediately, while any borrowed string argument is still live.
pub fn grace_nui_rpc_reply(mut out: PureJsonBuilder, value: i64, result_kind: i64, failed: i64, error_kind: i64) {
    let kind = if failed != 0 { error_kind } else { result_kind }
    let key = if failed != 0 { "error" } else { "data" }
    out.begin_obj()
    out.kv_bool("ok", failed == 0)
    if kind == RPC_STR { out.kv_str(key, __mem.str_from_ptr(value)) }
    else if kind == RPC_FLOAT { out.kv_f64(key, math.f64_from_bits(value)) }
    else if kind == RPC_BOOL { out.kv_bool(key, value != 0) }
    else if kind == RPC_VOID { out.kv_null(key) }
    else { out.kv_i64(key, value) }
    out.end_obj()
}

pub fn nui_rpc_set_base(base: str) {
    rpc_fetch = 0
    if !str.is_empty(rpc_base) { grace_str_free(__mem.ptr_of(rpc_base)) }
    rpc_base = if str.is_empty(base) { "" } else { str.concat("", base) }
}

// An active UI can supply its own fetch scheduler, including a browser's
// same-origin transport where an empty base still means an HTTP request.
pub fn nui_rpc_set_fetch(fetch: fn(str, str, i64)) {
    rpc_fetch = __mem.ptr_of(fetch)
}

fn rpc_deliver(cb: i64, with_status: bool, status: i64, value: i64) {
    if with_status { let _ = __mem.call_closure2(cb, status, value) }
    else { let _ = __mem.call_closure1(cb, value) }
}

fn rpc_receive(cb: i64, kind: i64, arity: i64, with_status: bool, status: i64, body: str) {
    if cb == 0 { return }
    if arity == 0 { let _ = __mem.call_closure0(cb); return }
    if with_status && arity == 1 { let _ = __mem.call_closure1(cb, status); return }
    let doc = PureJsonDoc.parse(body)
    if kind == RPC_STR {
        if doc.path_kind("data") == RPC_STR {
            let text = __mem.ptr_of(doc.get_str("data"))
            rpc_deliver(cb, with_status, status, text)
            grace_str_free(text)
        } else {
            rpc_deliver(cb, with_status, status, __mem.ptr_of(""))
        }
        return
    }
    var value = 0
    if kind == RPC_FLOAT { value = math.f64_to_bits(doc.get_f64("data")) }
    else if kind == RPC_BOOL { value = if doc.get_bool("data") { 1 } else { 0 } }
    else if kind == RPC_INT { value = doc.get_i64("data") }
    rpc_deliver(cb, with_status, status, value)
}

pub fn grace_nui_rpc_call_web(args: PureJsonBuilder, name: str, cb: i64, kind: i64, arity: i64, with_status: bool) {
    if rpc_fetch == 0 { rpc_receive(cb, kind, arity, with_status, 0, ""); return }
    let path = str.concat("/_rpc/", name)
    let body = args.finish()
    let receive = |status: i64, response: str| {
        rpc_receive(cb, kind, arity, with_status, status, response)
    }
    let _ = __mem.call_closure3(rpc_fetch, __mem.ptr_of(path), __mem.ptr_of(body), __mem.ptr_of(receive))
}

pub fn grace_nui_rpc_call(args: PureJsonBuilder, name: str, cb: i64, kind: i64, arity: i64, with_status: bool) {
    if rpc_fetch != 0 {
        grace_nui_rpc_call_web(args, name, cb, kind, arity, with_status)
        return
    }
    let body = args.finish()
    if str.is_empty(rpc_base) {
        let response = nui_rpc_dispatch(name, body)
        rpc_receive(cb, kind, arity, with_status, nui_rpc_status(name), response)
        return
    }
    let prefix = if str.ends_with(rpc_base, "/") { "_rpc/" } else { "/_rpc/" }
    let url = str.concat(rpc_base, str.concat(prefix, name))
    let response = http.request("POST", url, body, "application/json", "X-Grace-Rpc: 1\r\n")
    let data = __mem.ptr_of(response.body())
    rpc_receive(cb, kind, arity, with_status, response.status(), __mem.str_from_ptr(data))
    grace_str_free(data)
}
