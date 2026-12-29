// examples/fullstack_app.grace — Full-Stack Grace Web App (Declarative Router + Live SSR + `@server fn` RPC + Sheet Modal)
//
// Demonstrates Grace's zero-Node, zero-bundler alternative to TanStack Start + native mobile navigation:
//   - Declarative nested `Route` tree (`Route.layout`, `Route.index`, `Route.screen`, `Outlet`, `.presentation("sheet")`)
//   - Per-route `.loader(|ctx| ...)` with SWR caching (`stale_ms`) & automatic `#__grace-state` SSR hydration (zero double-fetch!)
//   - `@server fn` runs ONLY on the native HTTP server (body & secrets completely stripped from `app.wasm`!)
//   - Calling `fn_name.rpc(args..., |result| { ... })` from `on_click` performs a type-safe JSON RPC over `fetch`
//   - Automatic HTTP 200 / 404 status codes, `<title>` / `<meta name="description">`, and `.not_found` inside the root layout
//
// Run locally:
//   grace run examples/fullstack_app.grace --target web --port 3000
//
// Build self-contained production server + client WASM bundle:
//   grace build examples/fullstack_app.grace --target web --release -o dist
//   PORT=3000 ./dist/server

use std.str
use std.ui.{App, Router, Route, RouteCtx, StrSignal, Color, Style}
use std.web.{UiNode}

// Server-side in-memory store (persists across live SSR requests & RPC calls; stripped from app.wasm)
static mut g_note_count: i64 = 2
static mut g_notes_csv: str = "Shipped Grace Declarative Router & SSR|Replaced TanStack Start with pure Grace"

@server
fn list_notes() -> str {
    // This secret token & server logic are stripped completely from `app.wasm`!
    let _secret = "GRACE_SERVER_ONLY_SECRET_TOKEN_98765"
    g_notes_csv
}

@server
fn add_note(text: str) -> str {
    let _secret = "GRACE_SERVER_ONLY_SECRET_TOKEN_98765"
    let clean = str.trim(text)
    if clean.len() == 0 { return g_notes_csv }
    g_note_count += 1
    if g_notes_csv.len() == 0 {
        g_notes_csv = clean
    } else {
        g_notes_csv = str.concat(g_notes_csv, str.concat("|", clean))
    }
    g_notes_csv
}

@server
fn multiply_on_server(a: i64, scale: f64) -> f64 {
    let _secret = "GRACE_SERVER_ONLY_SECRET_TOKEN_98765"
    (a as f64) * scale
}

fn main() -> i64 {
    let app = App.new("Grace Full-Stack Notes")
    let win = app.window("Grace Full-Stack Notes", 960, 640)

    let draft = StrSignal.new("")
    let sheet_draft = StrSignal.new("")
    let status_msg = StrSignal.new("Ready")
    let calc_result = StrSignal.new("—")

    let bg = Color.hex(0x050505)
    let surface = Color.hex(0x0f0f10)
    let ink = Color.hex(0xf5f3ee)
    let ink2 = Color.hex(0x9b9890)
    let line = Color.hex(0x232325)
    let accent = Color.hex(0xff3b1f)
    let ok = Color.hex(0x00e599)

    let nav_link = Style.new().px(12).py(6).mono().font_size(13).color(ink2).hover(Style.new().color(ink))
    let btn_pri = Style.new().px(16).py(10).bg(accent).color(bg).bold().font_size(13).hover(Style.new().bg(ink))
    let btn_sec = Style.new().px(14).py(10).bg(surface).color(ink).border(1, line).font_size(13).hover(Style.new().border_color(accent))

    let notes_route = Route.index()
        .id("notes-index")
        .title("Notes · Grace Full-Stack")
        .description("Live SSR + @server fn RPC + declarative Route loader hydration in pure Grace.")
        .stale_ms(30000)
        .loader(|ctx| {
            if ctx.is_ssr() {
                ctx.set_data(list_notes())
            } else {
                list_notes.rpc(|csv| {
                    ctx.set_data(csv)
                })
            }
        })
        .pending(|_| {
            ui {
                VStack(gap: 12, style: Style.new().w_full().py(32)) {
                    Text(style: Style.new().mono().font_size(14).color(ink2)) { "Loading notes from server..." }
                }
            }
        })
        .error_view(|ctx| {
            let err = ctx.error()
            ui {
                VStack(gap: 12, style: Style.new().w_full().p(20).bg(surface).border(1, accent)) {
                    Text(style: Style.new().bold().color(accent)) { "Failed to load notes: $err" }
                }
            }
        })
        .view(|ctx| {
            let csv = ctx.data()
            let d = draft.get()
            let st = status_msg.get()
            let cr = calc_result.get()
            let items = str.split(csv, "|")
            ui {
                VStack(gap: 24, style: Style.new().w_full()) {
                    H1(style: Style.new().font_size(40).black().letter_spacing(-0.04)) { "Server-Backed Notes." }
                    Text#status-line(style: Style.new().mono().font_size(13).color(ok)) { "Status: $st · Server Calc: $cr" }
                    HStack(gap: 10, style: Style.new().w_full()) {
                        Input#note-input(
                            value: d,
                            placeholder: "Write a note to save on the server...",
                            style: Style.new().flex(1).h(42).px(14).bg(surface).color(ink).border(1, line),
                            on_change: |v| { draft.set(v) }
                        )
                        Button#add-btn(style: btn_pri, on_click: || {
                            let txt = draft.peek()
                            let payload = if txt.len() > 0 { txt } else { "Quick Server Note" }
                            status_msg.set("Saving on server...")
                            add_note.rpc(payload, |updated_csv| {
                                ctx.set_data(updated_csv)
                                draft.set("")
                                status_msg.set("Saved via POST /_rpc/add_note")
                            })
                        }) { "SAVE ON SERVER" }
                        Button#calc-btn(style: btn_sec, on_click: || {
                            multiply_on_server.rpc(7, 6.0, |v| {
                                calc_result.set(str.from_i64(v as i64))
                            })
                        }) { "RPC 7×6" }
                    }
                    VStack#notes-list(gap: 10, style: Style.new().w_full()) {
                        for idx in 0..items.len() {
                            let item = items.get(idx)
                            if item.len() > 0 {
                                Box(key: "n-$idx", style: Style.new().w_full().p(16).bg(surface).border(1, line)) {
                                    Text(style: Style.new().font_size(15).color(ink)) { "$item" }
                                }
                            }
                        }
                    }
                }
            }
        })

    let about_route = Route.screen("/about")
        .title("About · Grace Full-Stack")
        .description("Zero-Node full-stack web architecture in Grace.")
        .view(|_| {
            ui {
                VStack(gap: 20, style: Style.new().w_full()) {
                    H1(style: Style.new().font_size(36).black()) { "One Language. Full Stack." }
                    Text(style: Style.new().font_size(16).color(ink2)) {
                        "Every `@server fn` compiles into the native HTTP server binary and is stripped from `app.wasm` automatically."
                    }
                    Link#back-home(href: "/", style: btn_sec) { "← Back to Notes" }
                }
            }
        })

    // Native-style modal sheet overlay rendered on top of the active background screen
    let compose_sheet = Route.screen("/compose")
        .presentation("sheet")
        .title("Compose Note · Grace Full-Stack")
        .view(|ctx| {
            let sd = sheet_draft.get()
            ui {
                VStack(gap: 16, style: Style.new().w_full().p(28).bg(surface).color(ink)) {
                    HStack(gap: 12, style: Style.new().w_full().justify("between").items("center")) {
                        Text(style: Style.new().font_size(20).black().color(ink)) { "Quick Compose Sheet" }
                        Button#close-sheet(style: btn_sec, on_click: || { ctx.dismiss() }) { "ESC · CLOSE" }
                    }
                    Input#sheet-input(
                        value: sd,
                        placeholder: "Type a note inside the modal sheet...",
                        style: Style.new().w_full().h(42).px(14).bg(bg).color(ink).border(1, line),
                        on_change: |v| { sheet_draft.set(v) }
                    )
                    HStack(gap: 12, style: Style.new().justify("end")) {
                        Button#sheet-cancel(style: btn_sec, on_click: || { ctx.dismiss() }) { "Cancel" }
                        Button#sheet-save(style: btn_pri, on_click: || {
                            let txt = sheet_draft.peek()
                            let payload = if txt.len() > 0 { txt } else { "Saved From Sheet" }
                            add_note.rpc(payload, |_| {
                                sheet_draft.set("")
                                status_msg.set("Saved from sheet modal")
                                ctx.router().invalidate()
                                ctx.dismiss()
                            })
                        }) { "SAVE & DISMISS" }
                    }
                }
            }
        })

    let root = Route.layout("/")
        .view(|_| {
            ui {
                VStack(gap: 0, style: Style.new().fill().bg(bg).color(ink)) {
                    HStack(gap: 16, style: Style.new().w_full().h(64).px(32).border_b(1, line).items("center").justify("between")) {
                        Link#brand(href: "/", style: Style.new().font_size(18).black().color(ink)) { "GRACE FULLSTACK." }
                        HStack(gap: 12, style: Style.new().items("center")) {
                            Link#nav-home(href: "/", style: nav_link) { "NOTES" }
                            Link#nav-about(href: "/about", style: nav_link) { "ABOUT" }
                            Link#nav-compose(href: "/compose", style: btn_sec) { "+ SHEET" }
                        }
                    }
                    ScrollView#page(style: Style.new().flex(1).w_full().items("center")) {
                        VStack(gap: 24, style: Style.new().w_full().max_w(780).px(32).py(40)) {
                            Outlet
                        }
                    }
                }
            }
        })
        .not_found(|ctx| {
            let bad = ctx.path()
            ui {
                VStack(gap: 20, style: Style.new().w_full()) {
                    H1#not-found(style: Style.new().font_size(36).black().color(accent)) { "404 — Not Found" }
                    Text(style: Style.new().color(ink2)) { "No route matches $bad" }
                    Link#nf-home(href: "/", style: btn_sec) { "Return Home" }
                }
            }
        })
        .child(notes_route)
        .child(about_route)
        .child(compose_sheet)

    let router = Router.from_routes(root)
    win.mount_router(router)
    app.run()
}
