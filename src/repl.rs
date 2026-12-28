//! Interactive Grace REPL (`grace repl`).

use crate::diag::DiagBag;
use crate::parser::Parser;
use crate::span::SourceMap;
use crate::vm::{Env, Vm};
use std::io::{self, BufRead, Write};

pub fn run_repl() -> io::Result<()> {
    println!("Grace v0.1.0 REPL — type expressions, `let x = ...`, or `:quit`");
    let stdin = io::stdin();
    let mut stdout = io::stdout();
    let mut sources = SourceMap::new();
    let empty_id = sources.add_file("<repl>", "");
    let mut diags = DiagBag::new();
    let empty_ast = Parser::parse_str(empty_id, "", &mut diags);
    let mut vm = Vm::new(&empty_ast);
    let mut env = Env::new();
    let mut line = String::new();

    loop {
        print!("grace> ");
        stdout.flush()?;
        line.clear();
        if stdin.lock().read_line(&mut line)? == 0 {
            break;
        }
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if trimmed == ":quit" || trimmed == ":q" {
            break;
        }
        let wrapped = format!("fn __repl() {{\n{trimmed}\n}}");
        let fid = sources.add_file("<repl>", &wrapped);
        let mut d = DiagBag::new();
        let ast = Parser::parse_str(fid, &wrapped, &mut d);
        if d.has_errors() {
            eprint!("{}", d.render_all(&sources, true));
            continue;
        }
        if let Some(crate::ast::ItemKind::Fn(f)) = ast.items.first().map(|i| &i.kind) {
            if let Some(crate::ast::FnBody::Block(blk)) = &f.body {
                match vm.eval_block(blk, &mut env) {
                    Ok(v) => {
                        if v != crate::vm::Value::Unit {
                            println!("=> {}", v.display_str());
                        }
                    }
                    Err(e) => eprintln!("runtime error: {e:?}"),
                }
            }
        }
    }
    Ok(())
}
