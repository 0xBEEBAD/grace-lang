// site/site.grace — Static Companion Asset Builder for the Official Grace Website
//
// The website UI itself lives in `site/app.grace` (built 100% in `std.ui` and compiled to
// `index.html` + `app.wasm` + `grace_web.js` by `grace web build site -o site/dist`).
//
// This companion script generates the supplementary static files alongside the web app:
//   - `std/` searchable API reference for all 29 stdlib modules (via `grace doc`)
//   - `bench-stdlib.png` & `bench-ichor.png` shareable benchmark posters
//   - `sitemap.xml`, `llms.txt`, and `404.html`

use std.fs
use std.str
use std.sys

fn build_404_html() -> str {
    "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><meta name=\"theme-color\" content=\"#050505\"><link rel=\"icon\" type=\"image/svg+xml\" href=\"./favicon.svg\"><link rel=\"preconnect\" href=\"https://fonts.googleapis.com\"><link rel=\"preconnect\" href=\"https://fonts.gstatic.com\" crossorigin><link rel=\"stylesheet\" href=\"https://fonts.googleapis.com/css2?family=Inter:wght@400;600;700;900&family=JetBrains+Mono:wght@600;700&display=swap\"><title>404 · Grace</title><style>*{box-sizing:border-box;margin:0;padding:0}html,body{min-height:100vh;background:#050505;color:#f5f3ee;font-family:'Inter','Helvetica Neue',-apple-system,sans-serif;-webkit-font-smoothing:antialiased}.wrap{max-width:1380px;margin:0 auto;padding:clamp(72px,12vh,140px) clamp(20px,4vw,56px)}h1{font-size:clamp(5.5rem,22vw,17rem);font-weight:900;line-height:.82;letter-spacing:-.065em;margin-bottom:32px}h1 span{color:#ff3b1f}p{font-size:clamp(1.35rem,2.5vw,2rem);color:#d4d1c9;margin-bottom:36px;letter-spacing:-.02em}a{display:inline-block;padding:16px 28px;background:#f5f3ee;color:#050505;text-decoration:none;font-family:'JetBrains Mono',monospace;font-size:15px;font-weight:700;letter-spacing:.08em;text-transform:uppercase;transition:background .15s}a:hover{background:#ff3b1f;color:#050505}</style></head><body><main class=\"wrap\"><h1>404<span>.</span></h1><p>Nothing here. Return to the Grace std.ui web app.</p><a href=\"/\">Return to Grace</a></main></body></html>\n"
}

pub fn main() -> i64 with fs.Read + fs.Write {
    var out_dir: str = "site/dist"
    if sys.has_env("GRACE_WEB_OUT") {
        let env_out = sys.env("GRACE_WEB_OUT")
        if str.len(env_out) > 0 { out_dir = env_out }
    }
    let std_out = fs.path_join(out_dir, "std")
    let _ = fs.mkdir_all(out_dir)
    let _ = fs.mkdir_all(std_out)

    // Collect all std/*.grace modules
    let std_files = fs.list_dir("std")
    var std_mods = StrVec.with_capacity(32)
    var fi: i64 = 0
    while fi < std_files.len() {
        let fname = std_files.get(fi)
        if str.ends_with(fname, ".grace") {
            std_mods.push(fs.path_stem(fname))
        }
        fi += 1
    }

    // Generate searchable stdlib API reference via `grace doc`
    var grace_bin: str = ""
    if sys.has_env("GRACE_BIN") {
        let env_bin = sys.env("GRACE_BIN")
        if str.len(env_bin) > 0 && str.len(sys.find_in_path(env_bin)) > 0 {
            grace_bin = env_bin
        }
    }
    if str.len(grace_bin) == 0 && fs.is_file("./build/grace") { grace_bin = "./build/grace" }
    if str.len(grace_bin) == 0 { grace_bin = "grace" }

    var doc_argv = StrVec.with_capacity(16)
    doc_argv.push(grace_bin)
    doc_argv.push("doc")
    doc_argv.push("std")
    doc_argv.push("-o")
    doc_argv.push(std_out)
    doc_argv.push("--prefix")
    doc_argv.push("std.")
    doc_argv.push("--title")
    doc_argv.push("Grace Standard Library")
    doc_argv.push("--repo")
    doc_argv.push("https://github.com/egoist/grace/blob/master/std")
    doc_argv.push("--site-home")
    doc_argv.push("../index.html")
    doc_argv.push("--site-back")
    doc_argv.push("../index.html")
    let doc_rc = sys.exec_capture(doc_argv)
    if doc_rc != 0 {
        eprintln(str.concat("error: grace doc failed (rc=", str.concat(str.from_i64(doc_rc), str.concat(", bin=", str.concat(grace_bin, str.concat("):\n", sys.last_stderr()))))))
        return 1
    }

    // Benchmark posters & 404 fallback
    assert fs.write_text(fs.path_join(out_dir, "404.html"), build_404_html())
    let _ = fs.copy_file("bench/grace_vs_blood_stdlib.png", fs.path_join(out_dir, "bench-stdlib.png"))
    let _ = fs.copy_file("bench/grace_vs_ichor.png", fs.path_join(out_dir, "bench-ichor.png"))

    // Sitemap
    var sitemap = StringBuilder.with_capacity(2048)
    sitemap.push_str("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">")
    sitemap.push_str("<url><loc>https://grace.egoist.dev/</loc></url>")
    sitemap.push_str("<url><loc>https://grace.egoist.dev/std/index.html</loc></url>")
    var mi: i64 = 0
    while mi < std_mods.len() {
        sitemap.push_str("<url><loc>https://grace.egoist.dev/std/")
        sitemap.push_str(std_mods.get(mi))
        sitemap.push_str(".html</loc></url>")
        mi += 1
    }
    sitemap.push_str("</urlset>\n")
    assert fs.write_text(fs.path_join(out_dir, "sitemap.xml"), sitemap.finish())

    // llms.txt
    let llms = "# Grace v0.2.15 (100% self-hosted)\n\nA systems language that proves its own code.\nZero GC. Native LLVM, Cross-Platform Native & Web UI (std.ui), Async TLS 1.3 / HTTP/2 / WebSocket / SSE, SIMD Vector Search & GGUF Inference, and Wasm32. 100% self-hosted in pure Grace.\n\n- website (built 100% in Grace std.ui --target web): https://grace.egoist.dev/\n- source of this website: https://github.com/egoist/grace/blob/master/site/app.grace\n- repository: https://github.com/egoist/grace\n- install: `mise use -g github:egoist/grace`\n- searchable stdlib API reference (36 modules incl. std.tls, std.net, std.h2, std.ws, std.sse, std.ui, std.ann, std.gguf, std.simd, std.hint, std.toml & std.yaml): https://grace.egoist.dev/std/\n"
    assert fs.write_text(fs.path_join(out_dir, "llms.txt"), llms)

    println(str.concat("  static  ", str.concat(out_dir, str.concat(" (", str.concat(str.from_i64(std_mods.len()), " stdlib API doc pages + posters + sitemap + llms.txt)")))))
    0
}
