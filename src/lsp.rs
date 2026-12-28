//! JSON-RPC 2.0 Language Server Protocol implementation (`grace lsp`).
//!
//! Supports `initialize`, `textDocument/didOpen`, `textDocument/didChange`,
//! live `textDocument/publishDiagnostics`, and `textDocument/documentSymbol`.

use crate::ast::ItemKind;
use crate::checker::Checker;
use crate::comptime::run_comptime_pass;
use crate::diag::{json_escape, DiagBag};
use crate::parser::Parser;
use crate::prove::Verifier;
use crate::span::SourceMap;
use std::collections::HashMap;
use std::io::{self, BufRead, Read, Write};

pub fn run_lsp_stdio() -> io::Result<()> {
    let stdin = io::stdin();
    let mut reader = stdin.lock();
    let stdout = io::stdout();
    let mut writer = stdout.lock();
    let mut docs: HashMap<String, String> = HashMap::new();

    loop {
        let mut content_len: usize = 0;
        let mut line = String::new();
        loop {
            line.clear();
            let n = reader.read_line(&mut line)?;
            if n == 0 {
                return Ok(());
            }
            let trimmed = line.trim();
            if trimmed.is_empty() {
                break;
            }
            if let Some(rest) = trimmed.strip_prefix("Content-Length:") {
                content_len = rest.trim().parse().unwrap_or(0);
            }
        }
        if content_len == 0 {
            continue;
        }
        let mut buf = vec![0u8; content_len];
        reader.read_exact(&mut buf)?;
        let msg = String::from_utf8_lossy(&buf);

        if msg.contains("\"method\":\"initialize\"") {
            let id = extract_json_id(&msg).unwrap_or_else(|| "1".to_string());
            let resp = format!(
                "{{\"jsonrpc\":\"2.0\",\"id\":{id},\"result\":{{\"capabilities\":{{\"textDocumentSync\":1,\"documentSymbolProvider\":true}},\"serverInfo\":{{\"name\":\"grace-lsp\",\"version\":\"{}\"}}}}}}",
                env!("CARGO_PKG_VERSION")
            );
            send_lsp(&mut writer, &resp)?;
        } else if msg.contains("\"method\":\"shutdown\"") {
            let id = extract_json_id(&msg).unwrap_or_else(|| "1".to_string());
            send_lsp(&mut writer, &format!("{{\"jsonrpc\":\"2.0\",\"id\":{id},\"result\":null}}"))?;
        } else if msg.contains("\"method\":\"exit\"") {
            return Ok(());
        } else if msg.contains("\"method\":\"textDocument/didOpen\"")
            || msg.contains("\"method\":\"textDocument/didChange\"")
        {
            if let (Some(uri), Some(text)) =
                (extract_json_str(&msg, "uri"), extract_json_str(&msg, "text"))
            {
                docs.insert(uri.clone(), text.clone());
                let notif = compute_diagnostics_notification(&uri, &text);
                send_lsp(&mut writer, &notif)?;
            }
        } else if msg.contains("\"method\":\"textDocument/documentSymbol\"") {
            let id = extract_json_id(&msg).unwrap_or_else(|| "1".to_string());
            let uri = extract_json_str(&msg, "uri").unwrap_or_default();
            let syms = docs
                .get(&uri)
                .map(|t| compute_symbols(t))
                .unwrap_or_else(|| "[]".to_string());
            send_lsp(
                &mut writer,
                &format!("{{\"jsonrpc\":\"2.0\",\"id\":{id},\"result\":{syms}}}"),
            )?;
        }
    }
}

fn send_lsp(w: &mut impl Write, payload: &str) -> io::Result<()> {
    write!(w, "Content-Length: {}\r\n\r\n{}", payload.len(), payload)?;
    w.flush()
}

fn compute_diagnostics_notification(uri: &str, src: &str) -> String {
    let mut sources = SourceMap::new();
    let fid = sources.add_file(uri, src);
    let mut diags = DiagBag::new();
    let ast = Parser::parse_str(fid, src, &mut diags);
    let _ = run_comptime_pass(&ast, &mut diags);
    let _ = Checker::new(&mut diags).check_file(&ast, "lsp");
    let _ = Verifier::new(&mut diags).verify_file(&ast);

    let items: Vec<String> = diags
        .diags
        .iter()
        .map(|d| {
            let (line, col) = sources
                .get(d.span.file)
                .map(|f| {
                    let lc = f.line_col(d.span.start);
                    (lc.line.saturating_sub(1), lc.col.saturating_sub(1))
                })
                .unwrap_or((0, 0));
            let sev = match d.severity {
                crate::diag::Severity::Error => 1,
                crate::diag::Severity::Warning => 2,
                _ => 3,
            };
            format!(
                "{{\"range\":{{\"start\":{{\"line\":{line},\"character\":{col}}},\"end\":{{\"line\":{line},\"character\":{}}}}},\"severity\":{sev},\"code\":\"{}\",\"source\":\"grace\",\"message\":\"{}\"}}",
                col + 1,
                json_escape(&d.code),
                json_escape(&d.message)
            )
        })
        .collect();

    format!(
        "{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{{\"uri\":\"{}\",\"diagnostics\":[{}]}}}}",
        json_escape(uri),
        items.join(",")
    )
}

fn compute_symbols(src: &str) -> String {
    let mut sources = SourceMap::new();
    let fid = sources.add_file("doc", src);
    let mut diags = DiagBag::new();
    let ast = Parser::parse_str(fid, src, &mut diags);
    let file = sources.get(fid).unwrap();
    let mut out = Vec::new();
    for item in &ast.items {
        let (name, kind) = match &item.kind {
            ItemKind::Fn(f) => (&f.name.name, 12),
            ItemKind::Struct(s) => (&s.name.name, 23),
            ItemKind::Enum(e) => (&e.name.name, 10),
            ItemKind::Effect(ef) => (&ef.name.name, 11),
            ItemKind::Trait(t) => (&t.name.name, 11),
            _ => continue,
        };
        let lc = file.line_col(item.span.start);
        let l = lc.line.saturating_sub(1);
        out.push(format!(
            "{{\"name\":\"{}\",\"kind\":{kind},\"range\":{{\"start\":{{\"line\":{l},\"character\":0}},\"end\":{{\"line\":{l},\"character\":1}}}},\"selectionRange\":{{\"start\":{{\"line\":{l},\"character\":0}},\"end\":{{\"line\":{l},\"character\":1}}}}}}",
            json_escape(name)
        ));
    }
    format!("[{}]", out.join(","))
}

fn extract_json_id(s: &str) -> Option<String> {
    let idx = s.find("\"id\"")?;
    let rest = &s[idx + 4..];
    let colon = rest.find(':')?;
    let val = rest[colon + 1..].trim_start();
    let end = val.find([',', '}', ' ']).unwrap_or(val.len());
    Some(val[..end].to_string())
}

fn extract_json_str(s: &str, key: &str) -> Option<String> {
    let pat = format!("\"{key}\"");
    let idx = s.find(&pat)?;
    let rest = &s[idx + pat.len()..];
    let colon = rest.find(':')?;
    let after = rest[colon + 1..].trim_start();
    if !after.starts_with('"') {
        return None;
    }
    let mut out = String::new();
    let mut chars = after[1..].chars();
    while let Some(c) = chars.next() {
        if c == '\\' {
            match chars.next() {
                Some('n') => out.push('\n'),
                Some('r') => out.push('\r'),
                Some('t') => out.push('\t'),
                Some('"') => out.push('"'),
                Some('\\') => out.push('\\'),
                Some(o) => out.push(o),
                None => break,
            }
        } else if c == '"' {
            return Some(out);
        } else {
            out.push(c);
        }
    }
    None
}
