//! The Grace Programming Language Compiler & Runtime Library.

pub mod ast;
pub mod checker;
pub mod comptime;
pub mod diag;
pub mod fmt;
pub mod hash;
pub mod html_dsl;
pub mod lexer;
pub mod lint;
pub mod llvm_codegen;
pub mod lsp;
pub mod manifest;
pub mod module;
pub mod parser;
pub mod prove;
pub mod repl;
pub mod runtime_c;
pub mod span;
pub mod stdlib;
pub mod token;
pub mod types;
pub mod vm;
pub mod vm_stdlib;
pub mod wasm_codegen;

use crate::checker::{CheckOutput, Checker};
use crate::comptime::run_comptime_pass;
use crate::diag::DiagBag;
use crate::manifest::PackageManifest;
use crate::parser::Parser;
use crate::prove::{ProofReport, Verifier};
use crate::span::SourceMap;

/// Full front-end compilation result (parse + comptime + type/provenance/must/effect check + DBM verifier).
pub struct CompiledUnit {
    pub sources: SourceMap,
    pub ast: ast::SourceFile,
    pub diags: DiagBag,
    pub check: CheckOutput,
    pub proofs: ProofReport,
}

/// Runs the complete static frontend pipeline on an in-memory Grace source string.
pub fn check_source(name: &str, src: &str, manifest: Option<&PackageManifest>) -> CompiledUnit {
    let mut sources = SourceMap::new();
    let fid = sources.add_file(name, src);
    let mut diags = DiagBag::new();
    let mut ast = Parser::parse_str(fid, src, &mut diags);
    stdlib::link_std_imports(&mut ast, &mut sources, &mut diags);
    let _derives = run_comptime_pass(&ast, &mut diags);
    let mut checker = Checker::new(&mut diags);
    if let Some(m) = manifest {
        checker = checker.with_manifest(m);
    }
    let check = checker.check_file(&ast, name);
    let proofs = Verifier::new(&mut diags).verify_file(&ast);
    CompiledUnit {
        sources,
        ast,
        diags,
        check,
        proofs,
    }
}
