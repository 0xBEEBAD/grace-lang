//! Embedded Grace Standard Library Loader (`use std.<module>`).
//!
//! Embeds all 19 `std/*.grace` modules directly into the compiler binary so
//! `grace check`, `grace test`, `grace run`, and `grace build` resolve `use std.*`
//! from any directory with zero external path configuration.

use crate::ast::*;
use crate::diag::DiagBag;
use crate::parser::Parser;
use crate::span::SourceMap;
use std::collections::HashSet;

pub const STD_MODULES: &[(&str, &str)] = &[
    ("prelude", include_str!("../std/prelude.grace")),
    ("effects", include_str!("../std/effects.grace")),
    ("mem", include_str!("../std/mem.grace")),
    ("math", include_str!("../std/math.grace")),
    ("bits", include_str!("../std/bits.grace")),
    ("bytes", include_str!("../std/bytes.grace")),
    ("str", include_str!("../std/str.grace")),
    ("collections", include_str!("../std/collections.grace")),
    ("sort", include_str!("../std/sort.grace")),
    ("hash", include_str!("../std/hash.grace")),
    ("crypto", include_str!("../std/crypto.grace")),
    ("enc", include_str!("../std/enc.grace")),
    ("json", include_str!("../std/json.grace")),
    ("io", include_str!("../std/io.grace")),
    ("fs", include_str!("../std/fs.grace")),
    ("time", include_str!("../std/time.grace")),
    ("rand", include_str!("../std/rand.grace")),
    ("sync", include_str!("../std/sync.grace")),
    ("test", include_str!("../std/test.grace")),
    ("web", include_str!("../std/web.grace")),
    ("http", include_str!("../std/http.grace")),
];

pub fn std_source(module_name: &str) -> Option<&'static str> {
    STD_MODULES
        .iter()
        .find(|(name, _)| *name == module_name)
        .map(|(_, src)| *src)
}

/// Scans `file` for `use std.<module>...` imports and links the corresponding
/// embedded `std/*.grace` declarations into `file.items` (deduplicated, preserving
/// user definitions on any name collision).
pub fn link_std_imports(file: &mut SourceFile, sources: &mut SourceMap, diags: &mut DiagBag) {
    let mut requested: Vec<String> = Vec::new();
    let mut seen_mods: HashSet<String> = HashSet::new();

    for item in &file.items {
        if let ItemKind::Import(tree) = &item.kind {
            collect_std_modules(&[], tree, &mut seen_mods, &mut requested);
        }
    }
    if requested.is_empty() {
        return;
    }

    // Collect existing top-level item names so user code never collides with stdlib.
    let mut defined_names: HashSet<String> = HashSet::new();
    for item in &file.items {
        if let Some(n) = item_defined_name(item) {
            defined_names.insert(n);
        }
    }

    let mut std_items: Vec<Item> = Vec::new();
    for mod_name in requested {
        let Some(src) = std_source(&mod_name) else {
            continue;
        };
        let fid = sources.add_file(format!("std/{mod_name}.grace"), src);
        let parsed = Parser::parse_str(fid, src, diags);
        for item in parsed.items {
            if matches!(item.kind, ItemKind::Import(_)) {
                continue;
            }
            if let Some(n) = item_defined_name(&item) {
                if !defined_names.insert(n) {
                    continue;
                }
            }
            std_items.push(item);
        }
    }

    if !std_items.is_empty() {
        std_items.append(&mut file.items);
        file.items = std_items;
    }
}

fn collect_std_modules(
    prefix: &[String],
    tree: &ImportTree,
    seen: &mut HashSet<String>,
    out: &mut Vec<String>,
) {
    match tree {
        ImportTree::Path { path, .. } => {
            let mut full = prefix.to_vec();
            for seg in &path.segments {
                full.push(seg.name.clone());
            }
            if full.first().map(|s| s.as_str()) == Some("std") {
                if let Some(mod_name) = full.get(1) {
                    if std_source(mod_name).is_some() && seen.insert(mod_name.clone()) {
                        out.push(mod_name.clone());
                    }
                }
            }
        }
        ImportTree::Group {
            prefix: gpref,
            items,
            ..
        } => {
            let mut next = prefix.to_vec();
            for seg in &gpref.segments {
                next.push(seg.name.clone());
            }
            for sub in items {
                collect_std_modules(&next, sub, seen, out);
            }
        }
    }
}

fn item_defined_name(item: &Item) -> Option<String> {
    match &item.kind {
        ItemKind::Fn(f) => Some(format!("fn:{}", f.name.name)),
        ItemKind::Struct(s) => Some(format!("type:{}", s.name.name)),
        ItemKind::Enum(e) => Some(format!("type:{}", e.name.name)),
        ItemKind::TypeAlias(t) => Some(format!("type:{}", t.name.name)),
        ItemKind::Trait(t) => Some(format!("trait:{}", t.name.name)),
        ItemKind::Effect(e) => Some(format!("effect:{}", e.name.name)),
        ItemKind::Const(c) => Some(format!("const:{}", c.name.name)),
        _ => None,
    }
}
