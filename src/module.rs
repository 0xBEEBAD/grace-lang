//! Folder = Module loader, explicit `use` import table, and two-level visibility rules.

use crate::ast::*;
use crate::diag::DiagBag;
use crate::parser::Parser;
use crate::span::{FileId, SourceMap};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};

/// Resolved import binding from `use a.b.C as Alias`.
#[derive(Clone, Debug)]
pub struct ResolvedImport {
    pub local_name: String,
    pub full_path: Vec<String>,
}

/// A loaded Grace module (one directory or single file).
#[derive(Clone, Debug)]
pub struct LoadedModule {
    pub module_path: String,
    pub files: Vec<(FileId, SourceFile)>,
    pub imports: HashMap<String, ResolvedImport>,
}

/// Loads either a single `.grace` file or an entire folder-based module tree.
pub fn load_project_sources(
    entry: &Path,
    sources: &mut SourceMap,
    diags: &mut DiagBag,
) -> std::io::Result<Vec<LoadedModule>> {
    if entry.is_file() {
        let src = fs::read_to_string(entry)?;
        let fid = sources.add_disk_file(entry.to_path_buf(), src.clone());
        let ast = Parser::parse_str(fid, &src, diags);
        let imports = extract_imports(&ast);
        let mod_name = entry
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("main")
            .to_string();
        return Ok(vec![LoadedModule {
            module_path: mod_name,
            files: vec![(fid, ast)],
            imports,
        }]);
    }

    let mut by_dir: HashMap<PathBuf, Vec<PathBuf>> = HashMap::new();
    collect_grace_files(entry, &mut by_dir)?;

    let mut dirs: Vec<PathBuf> = by_dir.keys().cloned().collect();
    dirs.sort();

    let mut modules = Vec::new();
    for dir in dirs {
        let mut paths = by_dir.remove(&dir).unwrap();
        paths.sort();
        let rel = dir.strip_prefix(entry).unwrap_or(&dir);
        let mod_path = if rel.as_os_str().is_empty() {
            "root".to_string()
        } else {
            rel.components()
                .map(|c| c.as_os_str().to_string_lossy().to_string())
                .collect::<Vec<_>>()
                .join(".")
        };
        let mut files = Vec::new();
        let mut imports = HashMap::new();
        for p in paths {
            let src = fs::read_to_string(&p)?;
            let fid = sources.add_disk_file(p, src.clone());
            let ast = Parser::parse_str(fid, &src, diags);
            imports.extend(extract_imports(&ast));
            files.push((fid, ast));
        }
        modules.push(LoadedModule {
            module_path: mod_path,
            files,
            imports,
        });
    }

    Ok(modules)
}

fn collect_grace_files(
    dir: &Path,
    out: &mut HashMap<PathBuf, Vec<PathBuf>>,
) -> std::io::Result<()> {
    for entry in fs::read_dir(dir)? {
        let entry = entry?;
        let path = entry.path();
        if path.is_dir() {
            let name = path.file_name().and_then(|s| s.to_str()).unwrap_or("");
            if name.starts_with('.') || name == "target" || name == "node_modules" {
                continue;
            }
            collect_grace_files(&path, out)?;
        } else if path.extension().and_then(|s| s.to_str()) == Some("grace") {
            let name = path.file_name().and_then(|s| s.to_str()).unwrap_or("");
            if name == "package.grace" || name == "workspace.grace" {
                continue;
            }
            let parent = path.parent().unwrap_or(dir).to_path_buf();
            out.entry(parent).or_default().push(path);
        }
    }
    Ok(())
}

pub fn extract_imports(file: &SourceFile) -> HashMap<String, ResolvedImport> {
    let mut map = HashMap::new();
    for item in &file.items {
        if let ItemKind::Import(tree) = &item.kind {
            flatten_import_tree(&[], tree, &mut map);
        }
    }
    map
}

fn flatten_import_tree(
    prefix: &[String],
    tree: &ImportTree,
    out: &mut HashMap<String, ResolvedImport>,
) {
    match tree {
        ImportTree::Path { path, alias, .. } => {
            let mut full = prefix.to_vec();
            for s in &path.segments {
                full.push(s.name.clone());
            }
            let local_name = alias
                .as_ref()
                .map(|a| a.name.clone())
                .unwrap_or_else(|| full.last().cloned().unwrap_or_default());
            out.insert(
                local_name.clone(),
                ResolvedImport {
                    local_name,
                    full_path: full,
                },
            );
        }
        ImportTree::Group {
            prefix: group_prefix,
            items,
            ..
        } => {
            let mut next = prefix.to_vec();
            for s in &group_prefix.segments {
                next.push(s.name.clone());
            }
            for item in items {
                flatten_import_tree(&next, item, out);
            }
        }
    }
}
