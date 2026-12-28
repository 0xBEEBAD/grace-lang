//! `grace` CLI driver: new, check, test, run, build, fmt, lint, audit, repl, lsp.

use grace::checker::Checker;
use grace::comptime::run_comptime_pass;
use grace::diag::DiagBag;
use grace::fmt::format_source;
use grace::hash::IncrementalCache;
use grace::lint::lint_file;
use grace::llvm_codegen::{LlvmBuildOptions, LlvmCodegen};
use grace::manifest::PackageManifest;
use grace::parser::Parser;
use grace::prove::Verifier;
use grace::span::SourceMap;
use grace::vm::Vm;
use grace::wasm_codegen::WasmEmitter;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::time::Instant;

fn main() -> ExitCode {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.is_empty() || matches!(args[0].as_str(), "-h" | "--help" | "help") {
        print_help();
        return ExitCode::SUCCESS;
    }

    match args[0].as_str() {
        "--version" | "-V" | "version" => {
            println!(
                "grace {} (llvm, wasm32, dbm-verifier, algebraic-effects)",
                env!("CARGO_PKG_VERSION")
            );
            ExitCode::SUCCESS
        }
        "new" => cmd_new(&args[1..]),
        "check" => cmd_check(&args[1..]),
        "test" => cmd_test(&args[1..]),
        "run" => cmd_run(&args[1..]),
        "build" => cmd_build(&args[1..]),
        "web" => cmd_web(&args[1..]),
        "fmt" => cmd_fmt(&args[1..]),
        "lint" => cmd_lint(&args[1..]),
        "audit" => cmd_audit(&args[1..]),
        "repl" => {
            let _ = grace::repl::run_repl();
            ExitCode::SUCCESS
        }
        "lsp" => {
            let _ = grace::lsp::run_lsp_stdio();
            ExitCode::SUCCESS
        }
        other => {
            eprintln!("error: unknown command `{other}` (run `grace --help`)");
            ExitCode::from(2)
        }
    }
}

fn print_help() {
    println!(
        r#"Grace {} — Effortless speed. Modular safety. Unified effects.

USAGE:
    grace <COMMAND> [OPTIONS]

COMMANDS:
    new [PATH] [--lib]                    Create a new least-privilege Grace project
    check <FILE> [--json]                 Type, provenance, must, effect & DBM proof check
    test <FILE> [-k STR] [--replay TOK]   Run tests with incremental skipping & shrinking
    run <FILE> [--native]                 Run `main()` (VM or compiled native LLVM binary)
    build <FILE> [-o OUT] [--dev|--release] [--emit-ir] [--target wasm32]
                                          Compile to native binary, LLVM IR, or Wasm32
    web <build|dev> [DIR] [-o OUT] [--port N]
                                          Build full-stack SSR + Wasm32 islands website & dev server
    fmt <FILE> [--check]                  Canonical AST source formatter
    lint <FILE> [--json]                  Run static style & zero-clone lints
    audit [DIR]                           Print package capability & FFI trust audit
    repl                                  Start interactive Grace REPL
    lsp                                   Start JSON-RPC 2.0 Language Server on stdio"#,
        env!("CARGO_PKG_VERSION")
    );
}

fn cmd_new(args: &[String]) -> ExitCode {
    let is_lib = args.iter().any(|a| a == "--lib");
    let dir = args
        .iter()
        .find(|a| !a.starts_with('-'))
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("hello"));
    let name = dir
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("app")
        .to_string();

    if let Err(e) = fs::create_dir_all(dir.join("src")) {
        eprintln!("error creating project: {e}");
        return ExitCode::FAILURE;
    }

    let manifest = format!(
        "Package {{\n    name: \"{name}\"\n    version: \"0.1.0\"\n    caps: []\n    test_caps: []\n}}\n"
    );
    let _ = fs::write(dir.join("package.grace"), manifest);

    if is_lib {
        let _ = fs::write(
            dir.join("src/lib.grace"),
            "pub fn add(a: i64, b: i64) -> i64 {\n    a + b\n}\n\ntest \"adds two numbers\" {\n    assert add(2, 3) == 5\n}\n",
        );
    } else {
        let _ = fs::write(
            dir.join("src/main.grace"),
            "pub fn greet(who: str) -> str {\n    \"Hello, $who!\"\n}\n\npub fn main() -> i64 {\n    println(greet(\"Grace\"))\n    0\n}\n\ntest \"greets cleanly\" {\n    assert greet(\"Grace\") == \"Hello, Grace!\"\n}\n",
        );
    }

    println!("Created Grace project `{name}` in {}", dir.display());
    ExitCode::SUCCESS
}

fn load_nearest_manifest(file: &Path) -> Option<PackageManifest> {
    let mut cur = if file.is_file() {
        file.parent()?.to_path_buf()
    } else {
        file.to_path_buf()
    };
    for _ in 0..8 {
        let cand = cur.join("package.grace");
        if cand.is_file() {
            if let Ok(src) = fs::read_to_string(&cand) {
                let mut sm = SourceMap::new();
                let fid = sm.add_disk_file(cand, src.clone());
                let mut d = DiagBag::new();
                let m = PackageManifest::parse(fid, &src, &mut d);
                if !d.has_errors() {
                    return Some(m);
                }
            }
        }
        if !cur.pop() {
            break;
        }
    }
    None
}

fn resolve_entry_path(arg: Option<&str>) -> Option<PathBuf> {
    if let Some(a) = arg {
        let p = PathBuf::from(a);
        if p.is_file() {
            return Some(p);
        }
        if p.is_dir() {
            for cand in [p.join("src/main.grace"), p.join("src/lib.grace"), p.join("main.grace")] {
                if cand.is_file() {
                    return Some(cand);
                }
            }
        }
        return Some(p);
    }
    // Default project discovery from current directory (`grace check`, `grace test`, `grace run`)
    if let Some(m) = load_nearest_manifest(Path::new(".")) {
        if let Some(entry) = m.entry {
            let ep = PathBuf::from(&entry);
            if ep.is_file() {
                return Some(ep);
            }
        }
    }
    for cand in ["src/main.grace", "src/lib.grace", "main.grace"] {
        let p = PathBuf::from(cand);
        if p.is_file() {
            return Some(p);
        }
    }
    None
}

fn cmd_check(args: &[String]) -> ExitCode {
    let json = args.iter().any(|a| a == "--json");
    let Some(path) = resolve_entry_path(args.iter().find(|a| !a.starts_with('-')).map(|s| s.as_str())) else {
        eprintln!("usage: grace check [FILE.grace | DIR] [--json]");
        return ExitCode::from(2);
    };
    let Ok(src) = fs::read_to_string(&path) else {
        eprintln!("error: cannot read `{}`", path.display());
        return ExitCode::FAILURE;
    };

    let t0 = Instant::now();
    let manifest = load_nearest_manifest(&path);
    let mut sources = SourceMap::new();
    let fid = sources.add_disk_file(path.clone(), src.clone());
    let mut diags = DiagBag::new();
    let mut ast = Parser::parse_str(fid, &src, &mut diags);
    grace::stdlib::link_std_imports(&mut ast, &mut sources, &mut diags);

    // Incremental query plan
    let cache_dir = path.parent().map(|p| p.join(".grace-cache"));
    let mut cache = IncrementalCache::open(cache_dir);
    let fps = IncrementalCache::fingerprint_file(&ast);
    let plan = cache.plan_incremental(&fps);

    let _ = run_comptime_pass(&ast, &mut diags);
    let mut checker = Checker::new(&mut diags);
    if let Some(ref m) = manifest {
        checker = checker.with_manifest(m);
    }
    let _ = checker.check_file(&ast, "main");
    let proofs = Verifier::new(&mut diags).verify_file(&ast);

    if !diags.has_errors() {
        for (name, fp) in &fps {
            cache.record_check(name, fp.body_hash, true, String::new());
        }
        cache.commit(fps);
    }

    if json {
        println!("{}", diags.to_json(&sources));
    } else if diags.has_errors() {
        eprint!("{}", diags.render_all(&sources, true));
    } else {
        let ms = t0.elapsed().as_secs_f64() * 1000.0;
        println!(
            "ok: {} checked in {:.2}ms ({} rechecked, {} cached | DBM proved: {} bounds, {} div0, {} preconditions, {} refinements)",
            path.display(),
            ms,
            plan.defs_to_recheck.len(),
            plan.unchanged_defs.len(),
            proofs.discharged_bounds.len(),
            proofs.discharged_div0.len(),
            proofs.discharged_preconditions,
            proofs.discharged_refinements,
        );
    }

    if diags.has_errors() {
        ExitCode::FAILURE
    } else {
        ExitCode::SUCCESS
    }
}

fn cmd_test(args: &[String]) -> ExitCode {
    let mut filter: Option<String> = None;
    let mut replay: Option<String> = None;
    let mut file_arg: Option<String> = None;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-k" => {
                i += 1;
                if i < args.len() {
                    filter = Some(args[i].clone());
                }
            }
            "--replay" => {
                i += 1;
                if i < args.len() {
                    replay = Some(args[i].clone());
                }
            }
            other if !other.starts_with('-') => file_arg = Some(other.to_string()),
            _ => {}
        }
        i += 1;
    }

    let Some(path) = resolve_entry_path(file_arg.as_deref()) else {
        eprintln!("usage: grace test [FILE.grace | DIR] [-k FILTER] [--replay TOKEN]");
        return ExitCode::from(2);
    };
    let Ok(src) = fs::read_to_string(&path) else {
        eprintln!("error: cannot read `{}`", path.display());
        return ExitCode::FAILURE;
    };

    let t0 = Instant::now();
    let mut sources = SourceMap::new();
    let fid = sources.add_disk_file(path.clone(), src.clone());
    let mut diags = DiagBag::new();
    let mut ast = Parser::parse_str(fid, &src, &mut diags);
    grace::stdlib::link_std_imports(&mut ast, &mut sources, &mut diags);
    let _ = run_comptime_pass(&ast, &mut diags);
    let _ = Checker::new(&mut diags).check_file(&ast, "test");
    let _ = Verifier::new(&mut diags).verify_file(&ast);

    if diags.has_errors() {
        eprint!("{}", diags.render_all(&sources, true));
        return ExitCode::FAILURE;
    }

    let mut vm = Vm::new(&ast);
    let results = if let Some(ref tok) = replay {
        ast.items
            .iter()
            .filter_map(|it| match &it.kind {
                grace::ast::ItemKind::Test(t) => Some(vm.run_single_test(t, Some(tok))),
                _ => None,
            })
            .collect()
    } else {
        vm.run_all_tests(filter.as_deref())
    };

    if results.is_empty() {
        eprintln!("no matching tests found");
        return ExitCode::from(2);
    }

    let mut passed = 0usize;
    let mut failed = 0usize;
    for r in &results {
        if r.passed {
            passed += 1;
            println!("  \x1b[32mPASS\x1b[0m  {}", r.name);
        } else {
            failed += 1;
            println!("  \x1b[31mFAIL\x1b[0m  {}", r.name);
            if let Some(m) = &r.message {
                println!("        {m}");
            }
            if let Some(tok) = &r.replay_token {
                println!("        replay: grace test {} --replay {tok}", path.display());
            }
        }
    }

    let ms = t0.elapsed().as_secs_f64() * 1000.0;
    println!("\n{} passed, {} failed in {:.2}ms", passed, failed, ms);
    if failed > 0 {
        ExitCode::FAILURE
    } else {
        ExitCode::SUCCESS
    }
}

fn cmd_run(args: &[String]) -> ExitCode {
    let native = args.iter().any(|a| a == "--native");
    let Some(path) = resolve_entry_path(args.iter().find(|a| !a.starts_with('-')).map(|s| s.as_str())) else {
        eprintln!("usage: grace run [FILE.grace | DIR] [--native]");
        return ExitCode::from(2);
    };
    let Ok(src) = fs::read_to_string(&path) else {
        eprintln!("error: cannot read `{}`", path.display());
        return ExitCode::FAILURE;
    };

    let mut sources = SourceMap::new();
    let fid = sources.add_disk_file(path.clone(), src.clone());
    let mut diags = DiagBag::new();
    let mut ast = Parser::parse_str(fid, &src, &mut diags);
    grace::stdlib::link_std_imports(&mut ast, &mut sources, &mut diags);
    let _ = run_comptime_pass(&ast, &mut diags);
    let _ = Checker::new(&mut diags).check_file(&ast, "main");
    let proofs = Verifier::new(&mut diags).verify_file(&ast);

    if diags.has_errors() {
        eprint!("{}", diags.render_all(&sources, true));
        return ExitCode::FAILURE;
    }

    if native {
        let mut cg = LlvmCodegen::new(&proofs);
        let (bin, _) = match cg.compile_to_cached_binary(&ast, &LlvmBuildOptions::default()) {
            Ok(v) => v,
            Err(e) => {
                eprintln!("native build failed: {e}");
                return ExitCode::FAILURE;
            }
        };
        let status = Command::new(&bin).status();
        match status {
            Ok(s) => ExitCode::from(s.code().unwrap_or(1) as u8),
            Err(e) => {
                eprintln!("failed to run binary: {e}");
                ExitCode::FAILURE
            }
        }
    } else {
        let mut vm = Vm::new(&ast);
        match vm.run_main() {
            Ok(val) => {
                let out = vm.stdout.lock().unwrap().clone();
                if !out.is_empty() {
                    print!("{out}");
                }
                if let grace::vm::Value::Int(code) = val {
                    ExitCode::from((code as i32 & 0xFF) as u8)
                } else {
                    ExitCode::SUCCESS
                }
            }
            Err(e) => {
                eprintln!("grace runtime error: {e:?}");
                ExitCode::FAILURE
            }
        }
    }
}

fn cmd_build(args: &[String]) -> ExitCode {
    let mut file_arg: Option<String> = None;
    let mut out_path: Option<PathBuf> = None;
    let mut opt_level = 2u8;
    let mut emit_ir = false;
    let mut target_wasm = false;
    let mut checked_arith = false;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-o" => {
                i += 1;
                if i < args.len() {
                    out_path = Some(PathBuf::from(&args[i]));
                }
            }
            "--dev" => opt_level = 0,
            "--release" => opt_level = 3,
            "--emit-ir" => emit_ir = true,
            "--checked-arith" => checked_arith = true,
            "--target" => {
                i += 1;
                if i < args.len() && args[i].contains("wasm") {
                    target_wasm = true;
                }
            }
            other if !other.starts_with('-') => file_arg = Some(other.to_string()),
            _ => {}
        }
        i += 1;
    }

    let Some(path) = resolve_entry_path(file_arg.as_deref()) else {
        eprintln!("usage: grace build [FILE.grace | DIR] [-o OUT] [--dev|--release] [--emit-ir] [--target wasm32]");
        return ExitCode::from(2);
    };
    let Ok(src) = fs::read_to_string(&path) else {
        eprintln!("error: cannot read `{}`", path.display());
        return ExitCode::FAILURE;
    };

    let mut sources = SourceMap::new();
    let fid = sources.add_disk_file(path.clone(), src.clone());
    let mut diags = DiagBag::new();
    let mut ast = Parser::parse_str(fid, &src, &mut diags);
    grace::stdlib::link_std_imports(&mut ast, &mut sources, &mut diags);
    let _ = run_comptime_pass(&ast, &mut diags);
    let _ = Checker::new(&mut diags).check_file(&ast, "main");
    let proofs = Verifier::new(&mut diags).verify_file(&ast);

    if diags.has_errors() {
        eprint!("{}", diags.render_all(&sources, true));
        return ExitCode::FAILURE;
    }

    if target_wasm {
        let mut emitter = WasmEmitter::new();
        match emitter.emit(&ast) {
            Ok(bytes) => {
                let out = out_path.unwrap_or_else(|| path.with_extension("wasm"));
                if let Err(e) = fs::write(&out, &bytes) {
                    eprintln!("error writing {}: {e}", out.display());
                    return ExitCode::FAILURE;
                }
                println!("built wasm32 module: {} ({} bytes)", out.display(), bytes.len());
                return ExitCode::SUCCESS;
            }
            Err(e) => {
                eprintln!("wasm codegen error: {e}");
                return ExitCode::FAILURE;
            }
        }
    }

    let mut cg = LlvmCodegen::new(&proofs).with_checked_arith(checked_arith);
    if emit_ir {
        let ir = cg.emit_module(&ast);
        if let Some(out) = out_path {
            let _ = fs::write(&out, &ir);
            println!("wrote LLVM IR to {}", out.display());
        } else {
            print!("{ir}");
        }
        return ExitCode::SUCCESS;
    }

    let out = out_path.unwrap_or_else(|| path.with_extension(""));
    let opts = LlvmBuildOptions {
        opt_level,
        keep_ir: false,
        checked_arith,
    };
    match cg.compile_to_binary(&ast, &out, &opts) {
        Ok(_) => {
            println!(
                "built native binary: {} (-O{}, DBM elided {} bounds + {} div0 checks)",
                out.display(),
                opt_level,
                cg.elided_bounds_checks,
                cg.elided_div0_checks
            );
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("build error: {e}");
            ExitCode::FAILURE
        }
    }
}

fn cmd_fmt(args: &[String]) -> ExitCode {
    let check_only = args.iter().any(|a| a == "--check");
    let Some(path_str) = args.iter().find(|a| !a.starts_with('-')) else {
        eprintln!("usage: grace fmt <FILE.grace> [--check]");
        return ExitCode::from(2);
    };
    let path = PathBuf::from(path_str);
    let Ok(src) = fs::read_to_string(&path) else {
        eprintln!("error: cannot read `{}`", path.display());
        return ExitCode::FAILURE;
    };
    let mut sources = SourceMap::new();
    let fid = sources.add_disk_file(path.clone(), src.clone());
    let mut diags = DiagBag::new();
    let ast = Parser::parse_str(fid, &src, &mut diags);
    if diags.has_errors() {
        eprint!("{}", diags.render_all(&sources, true));
        return ExitCode::FAILURE;
    }
    let formatted = format_source(&ast);
    if check_only {
        if formatted != src {
            eprintln!("{} is not formatted", path.display());
            return ExitCode::FAILURE;
        }
        return ExitCode::SUCCESS;
    }
    if let Err(e) = fs::write(&path, formatted) {
        eprintln!("error writing {}: {e}", path.display());
        return ExitCode::FAILURE;
    }
    println!("formatted {}", path.display());
    ExitCode::SUCCESS
}

fn cmd_lint(args: &[String]) -> ExitCode {
    let json = args.iter().any(|a| a == "--json");
    let Some(path_str) = args.iter().find(|a| !a.starts_with('-')) else {
        eprintln!("usage: grace lint <FILE.grace> [--json]");
        return ExitCode::from(2);
    };
    let path = PathBuf::from(path_str);
    let Ok(src) = fs::read_to_string(&path) else {
        eprintln!("error: cannot read `{}`", path.display());
        return ExitCode::FAILURE;
    };
    let mut sources = SourceMap::new();
    let fid = sources.add_disk_file(path.clone(), src.clone());
    let mut diags = DiagBag::new();
    let ast = Parser::parse_str(fid, &src, &mut diags);
    lint_file(&ast, &mut diags);
    if json {
        println!("{}", diags.to_json(&sources));
    } else if !diags.diags.is_empty() {
        eprint!("{}", diags.render_all(&sources, true));
    } else {
        println!("lint ok: {} (0 findings)", path.display());
    }
    if diags.has_errors() {
        ExitCode::FAILURE
    } else {
        ExitCode::SUCCESS
    }
}

fn cmd_audit(args: &[String]) -> ExitCode {
    let dir = args
        .iter()
        .find(|a| !a.starts_with('-'))
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."));
    let manifest_path = if dir.is_file() {
        dir
    } else {
        dir.join("package.grace")
    };
    let Ok(src) = fs::read_to_string(&manifest_path) else {
        eprintln!("error: no `package.grace` found at {}", manifest_path.display());
        return ExitCode::FAILURE;
    };
    let mut sources = SourceMap::new();
    let fid = sources.add_disk_file(manifest_path, src.clone());
    let mut diags = DiagBag::new();
    let m = PackageManifest::parse(fid, &src, &mut diags);
    if diags.has_errors() {
        eprint!("{}", diags.render_all(&sources, true));
        return ExitCode::FAILURE;
    }
    print!("{}", m.render_audit());
    ExitCode::SUCCESS
}

fn cmd_web(args: &[String]) -> ExitCode {
    let sub = args.first().map(|s| s.as_str()).unwrap_or("build");
    let rest = if args.is_empty() { &[][..] } else { &args[1..] };
    let mut site_dir: Option<PathBuf> = None;
    let mut out_dir: Option<PathBuf> = None;
    let mut port: u16 = 3000;
    let mut i = 0;
    while i < rest.len() {
        match rest[i].as_str() {
            "-o" | "--out" => {
                i += 1;
                if i < rest.len() {
                    out_dir = Some(PathBuf::from(&rest[i]));
                }
            }
            "--port" | "-p" => {
                i += 1;
                if i < rest.len() {
                    if let Ok(p) = rest[i].parse::<u16>() {
                        port = p;
                    }
                }
            }
            other if !other.starts_with('-') => {
                site_dir = Some(PathBuf::from(other));
            }
            _ => {}
        }
        i += 1;
    }
    let site_dir = site_dir.unwrap_or_else(|| PathBuf::from("site"));
    let out_dir = out_dir.unwrap_or_else(|| site_dir.join("dist"));

    match sub {
        "build" => build_web_site(&site_dir, &out_dir),
        "dev" | "serve" => {
            if sub == "dev" {
                let code = build_web_site(&site_dir, &out_dir);
                if code != ExitCode::SUCCESS {
                    return code;
                }
            }
            serve_static_http(&out_dir, port)
        }
        _ => {
            eprintln!("usage: grace web <build|dev|serve> [SITE_DIR] [-o OUT_DIR] [--port 3000]");
            ExitCode::from(2)
        }
    }
}

fn copy_dir_recursive(src: &Path, dst: &Path) -> std::io::Result<usize> {
    let mut count = 0;
    if !src.is_dir() {
        return Ok(0);
    }
    fs::create_dir_all(dst)?;
    for entry in fs::read_dir(src)? {
        let entry = entry?;
        let sp = entry.path();
        let dp = dst.join(entry.file_name());
        if sp.is_dir() {
            count += copy_dir_recursive(&sp, &dp)?;
        } else if sp.is_file() {
            fs::copy(&sp, &dp)?;
            count += 1;
        }
    }
    Ok(count)
}

fn build_web_site(site_dir: &Path, out_dir: &Path) -> ExitCode {
    let t0 = Instant::now();
    if let Err(e) = fs::create_dir_all(out_dir) {
        eprintln!("error: cannot create {}: {e}", out_dir.display());
        return ExitCode::FAILURE;
    }

    // 1. Compile all Wasm32 browser islands in parallel with pure-Rust WasmEmitter (ZERO clang / wasm-ld!)
    let islands_src = site_dir.join("islands");
    let islands_out = out_dir.join("islands");
    let mut island_count = 0usize;
    let mut island_bytes = 0usize;
    if islands_src.is_dir() {
        let _ = fs::create_dir_all(&islands_out);
        let mut entries: Vec<PathBuf> = fs::read_dir(&islands_src)
            .ok()
            .into_iter()
            .flatten()
            .filter_map(|e| e.ok().map(|x| x.path()))
            .filter(|p| p.extension().and_then(|s| s.to_str()) == Some("grace"))
            .collect();
        entries.sort();

        let results: Vec<Result<(String, PathBuf, usize), String>> = std::thread::scope(|s| {
            let handles: Vec<_> = entries
                .iter()
                .map(|path| {
                    let islands_out = &islands_out;
                    s.spawn(move || -> Result<(String, PathBuf, usize), String> {
                        let src = fs::read_to_string(path)
                            .map_err(|e| format!("error: cannot read island {}: {e}", path.display()))?;
                        let mut sources = SourceMap::new();
                        let fid = sources.add_disk_file(path.clone(), src.clone());
                        let mut diags = DiagBag::new();
                        let mut ast = Parser::parse_str(fid, &src, &mut diags);
                        grace::stdlib::link_std_imports(&mut ast, &mut sources, &mut diags);
                        let _ = Checker::new(&mut diags).check_file(&ast, "main");
                        if diags.has_errors() {
                            return Err(diags.render_all(&sources, true));
                        }
                        let mut emitter = WasmEmitter::new();
                        let bytes = emitter
                            .emit(&ast)
                            .map_err(|e| format!("wasm island error in {}: {e}", path.display()))?;
                        let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or("island");
                        let dest = islands_out.join(format!("{stem}.wasm"));
                        fs::write(&dest, &bytes)
                            .map_err(|e| format!("error writing {}: {e}", dest.display()))?;
                        Ok((path.display().to_string(), dest, bytes.len()))
                    })
                })
                .collect();
            handles
                .into_iter()
                .map(|h| h.join().unwrap_or_else(|_| Err("island worker panicked".into())))
                .collect()
        });

        for r in results {
            match r {
                Ok((src_disp, dest, len)) => {
                    println!("  island  {} -> {} ({} B)", src_disp, dest.display(), len);
                    island_count += 1;
                    island_bytes += len;
                }
                Err(msg) => {
                    eprintln!("{msg}");
                    return ExitCode::FAILURE;
                }
            }
        }
    }

    // 2. Copy static assets from `<site_dir>/public/`
    let public_dir = site_dir.join("public");
    let copied = copy_dir_recursive(&public_dir, out_dir).unwrap_or(0);

    // 3. Compile & execute `<site_dir>/site.grace` natively using cached runtime + IR-hash binary cache
    let site_entry = site_dir.join("site.grace");
    if !site_entry.is_file() {
        eprintln!("error: missing `{}`", site_entry.display());
        return ExitCode::FAILURE;
    }
    let Ok(src) = fs::read_to_string(&site_entry) else {
        eprintln!("error: cannot read `{}`", site_entry.display());
        return ExitCode::FAILURE;
    };
    let mut sources = SourceMap::new();
    let fid = sources.add_disk_file(site_entry.clone(), src.clone());
    let mut diags = DiagBag::new();
    let mut ast = Parser::parse_str(fid, &src, &mut diags);
    grace::stdlib::link_std_imports(&mut ast, &mut sources, &mut diags);
    let _ = run_comptime_pass(&ast, &mut diags);
    let _ = Checker::new(&mut diags).check_file(&ast, "main");
    let proofs = Verifier::new(&mut diags).verify_file(&ast);
    if diags.has_errors() {
        eprint!("{}", diags.render_all(&sources, true));
        return ExitCode::FAILURE;
    }

    let mut cg = LlvmCodegen::new(&proofs);
    // Use fast `--dev` LLVM codegen (`llc -O0` + `-O3` cached runtime) so site edits rebuild in ~18ms
    let opts = LlvmBuildOptions {
        opt_level: 0,
        keep_ir: false,
        checked_arith: false,
    };
    let (site_bin, _) = match cg.compile_to_cached_binary(&ast, &opts) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("site generator compile error: {e}");
            return ExitCode::FAILURE;
        }
    };

    let run_status = Command::new(&site_bin)
        .env("GRACE_WEB_OUT", out_dir)
        .status();

    match run_status {
        Ok(st) if st.success() => {
            let ms = t0.elapsed().as_secs_f64() * 1000.0;
            println!(
                "built Grace site -> {} in {:.1}ms ({} wasm islands = {:.2} KiB total, {} static assets, zero Node/wasm-ld)",
                out_dir.display(),
                ms,
                island_count,
                island_bytes as f64 / 1024.0,
                copied
            );
            ExitCode::SUCCESS
        }
        Ok(st) => {
            eprintln!("site generator exited with status {:?}", st.code());
            ExitCode::FAILURE
        }
        Err(e) => {
            eprintln!("failed to run site generator: {e}");
            ExitCode::FAILURE
        }
    }
}

fn serve_static_http(root_dir: &Path, port: u16) -> ExitCode {
    use std::io::{Read, Write};
    use std::net::TcpListener;

    let addr = format!("127.0.0.1:{port}");
    let Ok(listener) = TcpListener::bind(&addr) else {
        eprintln!("error: failed to bind http://{addr}");
        return ExitCode::FAILURE;
    };
    println!("Grace dev server listening on http://{addr} (serving {})", root_dir.display());
    for stream in listener.incoming().flatten() {
        let mut stream = stream;
        let mut buf = [0u8; 4096];
        let Ok(n) = stream.read(&mut buf) else { continue };
        if n == 0 {
            continue;
        }
        let req = String::from_utf8_lossy(&buf[..n]);
        let mut parts = req.split_whitespace();
        let _method = parts.next().unwrap_or("GET");
        let raw_path = parts.next().unwrap_or("/");
        let path_clean = raw_path.split('?').next().unwrap_or("/");
        if path_clean.contains("..") {
            let _ = stream.write_all(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 9\r\nConnection: close\r\n\r\nForbidden");
            continue;
        }
        let rel = path_clean.trim_start_matches('/');
        let mut target = if rel.is_empty() {
            root_dir.join("index.html")
        } else {
            root_dir.join(rel)
        };
        if target.is_dir() {
            target = target.join("index.html");
        }
        let (status, bytes, mime) = if target.is_file() {
            let b = fs::read(&target).unwrap_or_default();
            let m = match target.extension().and_then(|s| s.to_str()).unwrap_or("") {
                "html" | "htm" => "text/html; charset=utf-8",
                "css" => "text/css; charset=utf-8",
                "js" | "mjs" => "application/javascript; charset=utf-8",
                "wasm" => "application/wasm",
                "svg" => "image/svg+xml",
                "png" => "image/png",
                "jpg" | "jpeg" => "image/jpeg",
                "webp" => "image/webp",
                "json" => "application/json; charset=utf-8",
                "xml" => "application/xml; charset=utf-8",
                "txt" => "text/plain; charset=utf-8",
                "woff2" => "font/woff2",
                _ => "application/octet-stream",
            };
            ("200 OK", b, m)
        } else {
            let p404 = root_dir.join("404.html");
            if p404.is_file() {
                ("404 Not Found", fs::read(&p404).unwrap_or_default(), "text/html; charset=utf-8")
            } else {
                ("404 Not Found", b"404 Not Found\n".to_vec(), "text/plain; charset=utf-8")
            }
        };
        let hdr = format!(
            "HTTP/1.1 {status}\r\nContent-Type: {mime}\r\nContent-Length: {}\r\nCache-Control: no-cache\r\nX-Powered-By: Grace/0.1\r\nConnection: close\r\n\r\n",
            bytes.len()
        );
        let _ = stream.write_all(hdr.as_bytes());
        let _ = stream.write_all(&bytes);
    }
    ExitCode::SUCCESS
}
