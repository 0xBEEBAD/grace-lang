//! Pure-Rust SHA-256 + content-addressed definition-level incremental query cache.
//!
//! Unlike Blood's interprocedural cache where a body edit can alter a function's
//! inferred borrow summary and invalidate callers, Grace separates each definition's
//! `sig_hash` (strictly modular contract) from its `body_hash`. Editing a body
//! invalidates ONLY that definition and tests that transitively reach it.

use crate::ast::*;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::fmt;
use std::fs;
use std::path::{Path, PathBuf};

/// 256-bit cryptographic digest.
#[derive(Copy, Clone, PartialEq, Eq, Hash, PartialOrd, Ord, Default)]
pub struct Digest(pub [u8; 32]);

impl Digest {
    pub fn to_hex(&self) -> String {
        let mut s = String::with_capacity(64);
        for b in &self.0 {
            use std::fmt::Write;
            let _ = write!(s, "{:02x}", b);
        }
        s
    }

    pub fn from_hex(hex: &str) -> Option<Self> {
        if hex.len() != 64 {
            return None;
        }
        let mut out = [0u8; 32];
        for i in 0..32 {
            out[i] = u8::from_str_radix(&hex[i * 2..i * 2 + 2], 16).ok()?;
        }
        Some(Digest(out))
    }
}

impl fmt::Debug for Digest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "Digest({})", &self.to_hex()[..16])
    }
}

impl fmt::Display for Digest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.to_hex())
    }
}

/// Domain-separated, length-framed SHA-256 hasher (prevents raw-concatenation collisions).
pub struct Hasher {
    state: [u32; 8],
    buf: [u8; 64],
    buf_len: usize,
    total_bits: u64,
}

const K: [u32; 64] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

impl Hasher {
    pub fn with_domain(domain: &str) -> Self {
        let mut h = Self {
            state: [
                0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab,
                0x5be0cd19,
            ],
            buf: [0; 64],
            buf_len: 0,
            total_bits: 0,
        };
        h.write_str(domain);
        h
    }

    pub fn write_bytes(&mut self, mut data: &[u8]) {
        self.total_bits = self.total_bits.wrapping_add((data.len() as u64) * 8);
        if self.buf_len > 0 {
            let take = (64 - self.buf_len).min(data.len());
            self.buf[self.buf_len..self.buf_len + take].copy_from_slice(&data[..take]);
            self.buf_len += take;
            data = &data[take..];
            if self.buf_len == 64 {
                let block = self.buf;
                self.compress(&block);
                self.buf_len = 0;
            }
        }
        while data.len() >= 64 {
            let mut block = [0u8; 64];
            block.copy_from_slice(&data[..64]);
            self.compress(&block);
            data = &data[64..];
        }
        if !data.is_empty() {
            self.buf[..data.len()].copy_from_slice(data);
            self.buf_len = data.len();
        }
    }

    pub fn write_u64(&mut self, v: u64) {
        self.write_bytes(&v.to_le_bytes());
    }

    pub fn write_tag(&mut self, tag: u8) {
        self.write_bytes(&[tag]);
    }

    /// Length-framed string write (eliminates prefix concatenation collisions).
    pub fn write_str(&mut self, s: &str) {
        self.write_u64(s.len() as u64);
        self.write_bytes(s.as_bytes());
    }

    pub fn write_digest(&mut self, d: Digest) {
        self.write_bytes(&d.0);
    }

    pub fn finish(mut self) -> Digest {
        let bits = self.total_bits;
        self.write_bytes(&[0x80]);
        if self.buf_len > 56 {
            while self.buf_len < 64 {
                self.buf[self.buf_len] = 0;
                self.buf_len += 1;
            }
            let block = self.buf;
            self.compress(&block);
            self.buf_len = 0;
        }
        while self.buf_len < 56 {
            self.buf[self.buf_len] = 0;
            self.buf_len += 1;
        }
        self.buf[56..64].copy_from_slice(&bits.to_be_bytes());
        let block = self.buf;
        self.compress(&block);
        let mut out = [0u8; 32];
        for (i, w) in self.state.iter().enumerate() {
            out[i * 4..i * 4 + 4].copy_from_slice(&w.to_be_bytes());
        }
        Digest(out)
    }

    fn compress(&mut self, block: &[u8; 64]) {
        let mut w = [0u32; 64];
        for i in 0..16 {
            w[i] = u32::from_be_bytes([
                block[i * 4],
                block[i * 4 + 1],
                block[i * 4 + 2],
                block[i * 4 + 3],
            ]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16]
                .wrapping_add(s0)
                .wrapping_add(w[i - 7])
                .wrapping_add(s1);
        }
        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut h] = self.state;
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let t1 = h
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(K[i])
                .wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let t2 = s0.wrapping_add(maj);

            h = g;
            g = f;
            f = e;
            e = d.wrapping_add(t1);
            d = c;
            c = b;
            b = a;
            a = t1.wrapping_add(t2);
        }
        self.state[0] = self.state[0].wrapping_add(a);
        self.state[1] = self.state[1].wrapping_add(b);
        self.state[2] = self.state[2].wrapping_add(c);
        self.state[3] = self.state[3].wrapping_add(d);
        self.state[4] = self.state[4].wrapping_add(e);
        self.state[5] = self.state[5].wrapping_add(f);
        self.state[6] = self.state[6].wrapping_add(g);
        self.state[7] = self.state[7].wrapping_add(h);
    }
}

/// Content-addressed fingerprint of a single definition's signature vs body.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DefFingerprint {
    pub name: String,
    pub sig_hash: Digest,
    pub body_hash: Digest,
    /// Direct symbol names referenced inside this definition's body.
    pub deps: BTreeSet<String>,
}

/// Cached verdict for a definition or test.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CachedVerdict {
    pub key: Digest,
    pub passed: bool,
    pub message: String,
}

/// Disk-backed transparent incremental query cache (disk `.grace` files remain sole source of truth).
#[derive(Clone, Debug, Default)]
pub struct IncrementalCache {
    pub defs: BTreeMap<String, DefFingerprint>,
    pub check_verdicts: HashMap<String, CachedVerdict>,
    pub test_verdicts: HashMap<String, CachedVerdict>,
    pub cache_dir: Option<PathBuf>,
}

/// Diff result between previous cache snapshot and newly parsed AST.
#[derive(Clone, Debug, Default)]
pub struct IncrementalPlan {
    pub unchanged_defs: Vec<String>,
    pub body_only_changed: Vec<String>,
    pub sig_changed: Vec<String>,
    pub defs_to_recheck: BTreeSet<String>,
    pub tests_to_run: BTreeSet<String>,
    pub tests_skipped: BTreeSet<String>,
}

impl IncrementalCache {
    pub fn open(dir: Option<PathBuf>) -> Self {
        let mut cache = Self {
            defs: BTreeMap::new(),
            check_verdicts: HashMap::new(),
            test_verdicts: HashMap::new(),
            cache_dir: dir.clone(),
        };
        if let Some(ref d) = dir {
            let _ = cache.load_from_disk(d);
        }
        cache
    }

    pub fn fingerprint_file(file: &SourceFile) -> BTreeMap<String, DefFingerprint> {
        let mut out = BTreeMap::new();
        for item in &file.items {
            match &item.kind {
                ItemKind::Fn(f) => {
                    let mut sh = Hasher::with_domain("grace.v1.fn_sig");
                    hash_fn_sig(item.vis, f, &mut sh);
                    let sig_hash = sh.finish();

                    let mut bh = Hasher::with_domain("grace.v1.fn_body");
                    hash_fn_body(f, &mut bh);
                    let body_hash = bh.finish();

                    let mut deps = BTreeSet::new();
                    if let Some(body) = &f.body {
                        match body {
                            FnBody::Block(b) => collect_block_deps(b, &mut deps),
                            FnBody::Expr(e) => collect_expr_deps(e, &mut deps),
                        }
                    }

                    out.insert(
                        f.name.name.clone(),
                        DefFingerprint {
                            name: f.name.name.clone(),
                            sig_hash,
                            body_hash,
                            deps,
                        },
                    );
                }
                ItemKind::Test(t) => {
                    let name = format!("test::{}", t.name);
                    let mut sh = Hasher::with_domain("grace.v1.test_sig");
                    sh.write_str(&t.name);
                    for p in &t.params {
                        sh.write_str(&p.name.name);
                    }
                    let sig_hash = sh.finish();

                    let mut bh = Hasher::with_domain("grace.v1.test_body");
                    hash_block_spanfree(&t.body, &mut bh);
                    let body_hash = bh.finish();

                    let mut deps = BTreeSet::new();
                    collect_block_deps(&t.body, &mut deps);

                    out.insert(
                        name.clone(),
                        DefFingerprint {
                            name,
                            sig_hash,
                            body_hash,
                            deps,
                        },
                    );
                }
                ItemKind::Struct(s) => {
                    let mut sh = Hasher::with_domain("grace.v1.struct");
                    sh.write_str(&s.name.name);
                    sh.write_tag(s.qual as u8);
                    let d = sh.finish();
                    out.insert(
                        s.name.name.clone(),
                        DefFingerprint {
                            name: s.name.name.clone(),
                            sig_hash: d,
                            body_hash: d,
                            deps: BTreeSet::new(),
                        },
                    );
                }
                ItemKind::Enum(e) => {
                    let mut sh = Hasher::with_domain("grace.v1.enum");
                    sh.write_str(&e.name.name);
                    sh.write_tag(e.qual as u8);
                    let d = sh.finish();
                    out.insert(
                        e.name.name.clone(),
                        DefFingerprint {
                            name: e.name.name.clone(),
                            sig_hash: d,
                            body_hash: d,
                            deps: BTreeSet::new(),
                        },
                    );
                }
                _ => {}
            }
        }
        out
    }

    /// Computes minimal re-check & reaching-test plan using Grace's modular signature firewall.
    pub fn plan_incremental(&self, next: &BTreeMap<String, DefFingerprint>) -> IncrementalPlan {
        let mut plan = IncrementalPlan::default();
        let mut sig_dirty = HashSet::new();
        let mut behavior_dirty = HashSet::new();

        for (name, fp) in next {
            match self.defs.get(name) {
                None => {
                    plan.sig_changed.push(name.clone());
                    sig_dirty.insert(name.clone());
                    behavior_dirty.insert(name.clone());
                }
                Some(old) => {
                    if old.sig_hash != fp.sig_hash {
                        plan.sig_changed.push(name.clone());
                        sig_dirty.insert(name.clone());
                        behavior_dirty.insert(name.clone());
                    } else if old.body_hash != fp.body_hash {
                        plan.body_only_changed.push(name.clone());
                        behavior_dirty.insert(name.clone());
                    } else {
                        plan.unchanged_defs.push(name.clone());
                    }
                }
            }
        }
        for old_name in self.defs.keys() {
            if !next.contains_key(old_name) {
                sig_dirty.insert(old_name.clone());
                behavior_dirty.insert(old_name.clone());
            }
        }

        // 1. Type/provenance recheck set:
        //    - Every def whose own sig or body changed
        //    - Direct dependents of any def whose *signature* changed (body-only edits NEVER trigger caller rechecks!)
        for (name, fp) in next {
            if behavior_dirty.contains(name)
                || fp.deps.iter().any(|d| sig_dirty.contains(d))
                || !self.check_verdicts.contains_key(name)
            {
                plan.defs_to_recheck.insert(name.clone());
            }
        }

        // 2. Reaching tests: a test must re-run iff ANY transitively reachable def changed in sig OR body
        for (name, _) in next {
            if !name.starts_with("test::") {
                continue;
            }
            let reachable = transitive_deps(name, next);
            let needs_run = behavior_dirty.contains(name)
                || reachable.iter().any(|d| behavior_dirty.contains(d))
                || !self
                    .test_verdicts
                    .get(name)
                    .is_some_and(|v| v.passed);
            if needs_run {
                plan.tests_to_run.insert(name.clone());
            } else {
                plan.tests_skipped.insert(name.clone());
            }
        }

        plan
    }

    pub fn commit(&mut self, next: BTreeMap<String, DefFingerprint>) {
        self.defs = next;
        if let Some(ref d) = self.cache_dir {
            let _ = self.save_to_disk(d);
        }
    }

    pub fn record_check(&mut self, def: &str, key: Digest, passed: bool, message: String) {
        self.check_verdicts.insert(
            def.to_string(),
            CachedVerdict {
                key,
                passed,
                message,
            },
        );
    }

    pub fn record_test(&mut self, test_name: &str, key: Digest, passed: bool, message: String) {
        self.test_verdicts.insert(
            test_name.to_string(),
            CachedVerdict {
                key,
                passed,
                message,
            },
        );
    }

    fn save_to_disk(&self, dir: &Path) -> std::io::Result<()> {
        fs::create_dir_all(dir)?;
        let mut out = String::new();
        out.push_str("GRACE_CACHE_V1\n");
        for (name, fp) in &self.defs {
            let deps: Vec<&str> = fp.deps.iter().map(|s| s.as_str()).collect();
            out.push_str(&format!(
                "DEF\t{}\t{}\t{}\t{}\n",
                name,
                fp.sig_hash.to_hex(),
                fp.body_hash.to_hex(),
                deps.join(",")
            ));
        }
        for (name, v) in &self.check_verdicts {
            out.push_str(&format!(
                "CHK\t{}\t{}\t{}\n",
                name,
                v.key.to_hex(),
                if v.passed { 1 } else { 0 }
            ));
        }
        for (name, v) in &self.test_verdicts {
            out.push_str(&format!(
                "TST\t{}\t{}\t{}\n",
                name,
                v.key.to_hex(),
                if v.passed { 1 } else { 0 }
            ));
        }
        fs::write(dir.join("index.v1"), out)
    }

    fn load_from_disk(&mut self, dir: &Path) -> std::io::Result<()> {
        let text = fs::read_to_string(dir.join("index.v1"))?;
        let mut lines = text.lines();
        if lines.next() != Some("GRACE_CACHE_V1") {
            return Ok(());
        }
        for line in lines {
            let parts: Vec<&str> = line.split('\t').collect();
            match parts.as_slice() {
                ["DEF", name, sig, body, deps_str] => {
                    if let (Some(sh), Some(bh)) = (Digest::from_hex(sig), Digest::from_hex(body)) {
                        let deps = if deps_str.is_empty() {
                            BTreeSet::new()
                        } else {
                            deps_str.split(',').map(|s| s.to_string()).collect()
                        };
                        self.defs.insert(
                            (*name).to_string(),
                            DefFingerprint {
                                name: (*name).to_string(),
                                sig_hash: sh,
                                body_hash: bh,
                                deps,
                            },
                        );
                    }
                }
                ["CHK", name, key, passed] => {
                    if let Some(k) = Digest::from_hex(key) {
                        self.check_verdicts.insert(
                            (*name).to_string(),
                            CachedVerdict {
                                key: k,
                                passed: *passed == "1",
                                message: String::new(),
                            },
                        );
                    }
                }
                ["TST", name, key, passed] => {
                    if let Some(k) = Digest::from_hex(key) {
                        self.test_verdicts.insert(
                            (*name).to_string(),
                            CachedVerdict {
                                key: k,
                                passed: *passed == "1",
                                message: String::new(),
                            },
                        );
                    }
                }
                _ => {}
            }
        }
        Ok(())
    }
}

fn hash_fn_sig(vis: Visibility, f: &FnDecl, h: &mut Hasher) {
    h.write_tag(vis as u8);
    h.write_tag(if f.is_comptime { 1 } else { 0 });
    h.write_str(&f.name.name);
    h.write_u64(f.generics.len() as u64);
    for g in &f.generics {
        match &g.kind {
            GenericParamKind::Type { name, .. } => {
                h.write_tag(1);
                h.write_str(&name.name);
            }
            GenericParamKind::Origin(id) => {
                h.write_tag(2);
                h.write_str(&id.name);
            }
            GenericParamKind::Effect(id) => {
                h.write_tag(3);
                h.write_str(&id.name);
            }
            GenericParamKind::Const { name, ty, .. } => {
                h.write_tag(4);
                h.write_str(&name.name);
                hash_type_spanfree(ty, h);
            }
        }
    }
    h.write_u64(f.params.len() as u64);
    for p in &f.params {
        h.write_tag(p.mode as u8);
        h.write_str(&p.name.name);
        if let Some(proj) = &p.proj {
            h.write_tag(1);
            for item in &proj.items {
                h.write_tag(if item.mutable { 1 } else { 0 });
                for seg in &item.path {
                    h.write_str(&seg.name);
                }
            }
        } else {
            h.write_tag(0);
        }
        if let Some(ty) = &p.ty {
            h.write_tag(1);
            hash_type_spanfree(ty, h);
        } else {
            h.write_tag(0);
        }
    }
    if let Some(ret) = &f.ret {
        h.write_tag(1);
        hash_type_spanfree(ret, h);
    } else {
        h.write_tag(0);
    }
    if let Some(effs) = &f.effects {
        h.write_tag(1);
        for e in &effs.items {
            h.write_str(&e.path.display());
        }
    } else {
        h.write_tag(0);
    }
    if let Some(th) = &f.throws {
        h.write_tag(1);
        hash_type_spanfree(th, h);
    } else {
        h.write_tag(0);
    }
    h.write_u64(f.requires.len() as u64);
    for r in &f.requires {
        hash_expr_spanfree(r, h);
    }
    h.write_u64(f.ensures.len() as u64);
    for e in &f.ensures {
        hash_expr_spanfree(&e.cond, h);
    }
}

fn hash_fn_body(f: &FnDecl, h: &mut Hasher) {
    match &f.body {
        None => h.write_tag(0),
        Some(FnBody::Block(b)) => {
            h.write_tag(1);
            hash_block_spanfree(b, h);
        }
        Some(FnBody::Expr(e)) => {
            h.write_tag(2);
            hash_expr_spanfree(e, h);
        }
    }
}

fn hash_type_spanfree(t: &TypeExpr, h: &mut Hasher) {
    match &t.kind {
        TypeKind::Path { path, args } => {
            h.write_tag(1);
            h.write_str(&path.display());
            h.write_u64(args.len() as u64);
            for a in args {
                match a {
                    GenericArg::Type(ty) => {
                        h.write_tag(1);
                        hash_type_spanfree(ty, h);
                    }
                    GenericArg::Provenance(p) => {
                        h.write_tag(2);
                        for id in &p.items {
                            h.write_str(&id.name);
                        }
                    }
                    GenericArg::Expr(e) => {
                        h.write_tag(3);
                        hash_expr_spanfree(e, h);
                    }
                }
            }
        }
        TypeKind::Slice(e) => {
            h.write_tag(2);
            hash_type_spanfree(e, h);
        }
        TypeKind::Array { elem, len } => {
            h.write_tag(3);
            hash_type_spanfree(elem, h);
            hash_expr_spanfree(len, h);
        }
        TypeKind::Ref { mutable, inner } => {
            h.write_tag(4);
            h.write_tag(if *mutable { 1 } else { 0 });
            hash_type_spanfree(inner, h);
        }
        TypeKind::Union(ms) => {
            h.write_tag(5);
            for m in ms {
                hash_type_spanfree(m, h);
            }
        }
        TypeKind::Tuple(ts) => {
            h.write_tag(6);
            for x in ts {
                hash_type_spanfree(x, h);
            }
        }
        TypeKind::Unit => h.write_tag(7),
        TypeKind::Never => h.write_tag(8),
        TypeKind::SelfType => h.write_tag(9),
        TypeKind::Infer => h.write_tag(10),
        TypeKind::Dyn(bs) => {
            h.write_tag(11);
            h.write_u64(bs.len() as u64);
        }
        TypeKind::Callable {
            storage,
            kind,
            params,
            ret,
            ..
        } => {
            h.write_tag(12);
            h.write_tag(*storage as u8);
            h.write_tag(*kind as u8);
            for (p_idx, cp) in params.iter().enumerate() {
                h.write_u64(p_idx as u64);
                h.write_tag(cp.mode as u8);
                hash_type_spanfree(&cp.ty, h);
            }
            if let Some(r) = ret {
                hash_type_spanfree(r, h);
            }
        }
    }
    if let Some(p) = &t.provenance {
        h.write_tag(1);
        for id in &p.items {
            h.write_str(&id.name);
        }
    } else {
        h.write_tag(0);
    }
}

fn hash_block_spanfree(b: &Block, h: &mut Hasher) {
    h.write_u64(b.stmts.len() as u64);
    for s in &b.stmts {
        match &s.kind {
            StmtKind::Let { init, .. } => {
                h.write_tag(1);
                hash_expr_spanfree(init, h);
            }
            StmtKind::Var { init, .. } => {
                h.write_tag(2);
                hash_expr_spanfree(init, h);
            }
            StmtKind::Use { init, .. } => {
                h.write_tag(3);
                hash_expr_spanfree(init, h);
            }
            StmtKind::Defer(e) => {
                h.write_tag(4);
                hash_expr_spanfree(e, h);
            }
            StmtKind::ErrDefer(e) => {
                h.write_tag(5);
                hash_expr_spanfree(e, h);
            }
            StmtKind::Check { cond, else_expr } => {
                h.write_tag(6);
                hash_expr_spanfree(cond, h);
                hash_expr_spanfree(else_expr, h);
            }
            StmtKind::Assert { cond, .. } => {
                h.write_tag(7);
                hash_expr_spanfree(cond, h);
            }
            StmtKind::Expr(e) => {
                h.write_tag(8);
                hash_expr_spanfree(e, h);
            }
            StmtKind::Item(_) => h.write_tag(9),
        }
    }
    if let Some(t) = &b.tail {
        h.write_tag(1);
        hash_expr_spanfree(t, h);
    } else {
        h.write_tag(0);
    }
}

fn hash_expr_spanfree(e: &Expr, h: &mut Hasher) {
    match &e.kind {
        ExprKind::Literal(l) => {
            h.write_tag(1);
            match l {
                Literal::Int(v, s) => {
                    h.write_tag(1);
                    h.write_bytes(&v.to_le_bytes());
                    h.write_str(s.as_deref().unwrap_or(""));
                }
                Literal::Float(v, _) => {
                    h.write_tag(2);
                    h.write_bytes(&v.to_le_bytes());
                }
                Literal::Bool(b) => {
                    h.write_tag(3);
                    h.write_tag(if *b { 1 } else { 0 });
                }
                Literal::Str(s) | Literal::CStr(s) => {
                    h.write_tag(4);
                    h.write_str(s);
                }
                Literal::Char(c) => {
                    h.write_tag(5);
                    h.write_u64(*c as u64);
                }
                Literal::Byte(b) => {
                    h.write_tag(6);
                    h.write_tag(*b);
                }
                Literal::ByteStr(bs) => {
                    h.write_tag(7);
                    h.write_bytes(bs);
                }
            }
        }
        ExprKind::Path { path, .. } => {
            h.write_tag(2);
            h.write_str(&path.display());
        }
        ExprKind::Binary { op, lhs, rhs } => {
            h.write_tag(3);
            h.write_tag(*op as u8);
            hash_expr_spanfree(lhs, h);
            hash_expr_spanfree(rhs, h);
        }
        ExprKind::Unary { op, expr } => {
            h.write_tag(4);
            h.write_tag(*op as u8);
            hash_expr_spanfree(expr, h);
        }
        ExprKind::Call { callee, args, .. } => {
            h.write_tag(5);
            hash_expr_spanfree(callee, h);
            h.write_u64(args.len() as u64);
            for a in args {
                hash_expr_spanfree(&a.value, h);
            }
        }
        ExprKind::MethodCall {
            receiver,
            method,
            args,
            ..
        } => {
            h.write_tag(6);
            hash_expr_spanfree(receiver, h);
            h.write_str(&method.name);
            for a in args {
                hash_expr_spanfree(&a.value, h);
            }
        }
        ExprKind::Block(b) => {
            h.write_tag(7);
            hash_block_spanfree(b, h);
        }
        ExprKind::If {
            cond,
            then_block,
            else_branch,
        } => {
            h.write_tag(8);
            hash_expr_spanfree(cond, h);
            hash_block_spanfree(then_block, h);
            if let Some(eb) = else_branch {
                hash_expr_spanfree(eb, h);
            }
        }
        ExprKind::Return(v) => {
            h.write_tag(9);
            if let Some(x) = v {
                hash_expr_spanfree(x, h);
            }
        }
        ExprKind::Assign { op, target, value } => {
            h.write_tag(10);
            h.write_tag(*op as u8);
            hash_expr_spanfree(target, h);
            hash_expr_spanfree(value, h);
        }
        ExprKind::Field { base, field } => {
            h.write_tag(11);
            hash_expr_spanfree(base, h);
            h.write_str(&field.name);
        }
        ExprKind::Index { base, index } => {
            h.write_tag(12);
            hash_expr_spanfree(base, h);
            hash_expr_spanfree(index, h);
        }
        ExprKind::View { kind, nodes } => {
            h.write_tag(13);
            h.write_tag(*kind as u8);
            hash_view_nodes(nodes, h);
        }
        _ => h.write_tag(99),
    }
}

fn hash_view_nodes(nodes: &[ViewNode], h: &mut Hasher) {
    h.write_u64(nodes.len() as u64);
    for n in nodes {
        match n {
            ViewNode::Element(el) => {
                h.write_tag(1);
                h.write_str(&el.tag);
                h.write_tag(if el.is_island { 1 } else { 0 });
                h.write_str(el.id.as_deref().unwrap_or(""));
                h.write_u64(el.classes.len() as u64);
                for c in &el.classes {
                    h.write_str(c);
                }
                h.write_u64(el.attrs.len() as u64);
                for a in &el.attrs {
                    h.write_str(&a.name);
                    match &a.value {
                        ViewAttrValue::Flag => h.write_tag(0),
                        ViewAttrValue::Expr(e) => {
                            h.write_tag(1);
                            hash_expr_spanfree(e, h);
                        }
                    }
                }
                hash_view_nodes(&el.children, h);
            }
            ViewNode::Text(e) => {
                h.write_tag(2);
                hash_expr_spanfree(e, h);
            }
            ViewNode::Expr(e) => {
                h.write_tag(3);
                hash_expr_spanfree(e, h);
            }
            ViewNode::Raw(e) => {
                h.write_tag(4);
                hash_expr_spanfree(e, h);
            }
            ViewNode::CodeGrace(e) => {
                h.write_tag(5);
                hash_expr_spanfree(e, h);
            }
            ViewNode::Component(e) => {
                h.write_tag(6);
                hash_expr_spanfree(e, h);
            }
            ViewNode::If {
                cond,
                then_nodes,
                else_nodes,
                ..
            } => {
                h.write_tag(7);
                hash_expr_spanfree(cond, h);
                hash_view_nodes(then_nodes, h);
                hash_view_nodes(else_nodes, h);
            }
            ViewNode::For { iter, body, .. } => {
                h.write_tag(8);
                hash_expr_spanfree(iter, h);
                hash_view_nodes(body, h);
            }
            ViewNode::Stmt(s) => {
                h.write_tag(9);
                match &s.kind {
                    StmtKind::Let { init, .. } | StmtKind::Var { init, .. } => {
                        hash_expr_spanfree(init, h);
                    }
                    StmtKind::Expr(e) => hash_expr_spanfree(e, h),
                    _ => {}
                }
            }
        }
    }
}

fn transitive_deps(start: &str, graph: &BTreeMap<String, DefFingerprint>) -> HashSet<String> {
    let mut visited = HashSet::new();
    let mut stack = vec![start.to_string()];
    while let Some(cur) = stack.pop() {
        if let Some(fp) = graph.get(&cur) {
            for dep in &fp.deps {
                if visited.insert(dep.clone()) {
                    stack.push(dep.clone());
                }
            }
        }
    }
    visited
}

fn collect_block_deps(block: &Block, out: &mut BTreeSet<String>) {
    for stmt in &block.stmts {
        match &stmt.kind {
            StmtKind::Let { init, else_block, .. } => {
                collect_expr_deps(init, out);
                if let Some(eb) = else_block {
                    collect_block_deps(eb, out);
                }
            }
            StmtKind::Var { init, .. } => collect_expr_deps(init, out),
            StmtKind::Use { init, on_close, .. } => {
                collect_expr_deps(init, out);
                if let Some(oc) = on_close {
                    collect_expr_deps(oc, out);
                }
            }
            StmtKind::Defer(e) | StmtKind::ErrDefer(e) | StmtKind::Expr(e) => {
                collect_expr_deps(e, out)
            }
            StmtKind::Check { cond, else_expr } => {
                collect_expr_deps(cond, out);
                collect_expr_deps(else_expr, out);
            }
            StmtKind::Assert { cond, message } => {
                collect_expr_deps(cond, out);
                if let Some(m) = message {
                    collect_expr_deps(m, out);
                }
            }
            StmtKind::Item(_) => {}
        }
    }
    if let Some(tail) = &block.tail {
        collect_expr_deps(tail, out);
    }
}

fn collect_expr_deps(expr: &Expr, out: &mut BTreeSet<String>) {
    match &expr.kind {
        ExprKind::Path { path, .. } => {
            if let Some(first) = path.segments.first() {
                out.insert(first.name.clone());
            }
        }
        ExprKind::Call { callee, args, .. } => {
            collect_expr_deps(callee, out);
            for a in args {
                collect_expr_deps(&a.value, out);
            }
        }
        ExprKind::MethodCall {
            receiver,
            method,
            args,
            ..
        } => {
            collect_expr_deps(receiver, out);
            out.insert(method.name.clone());
            for a in args {
                collect_expr_deps(&a.value, out);
            }
        }
        ExprKind::Binary { lhs, rhs, .. } => {
            collect_expr_deps(lhs, out);
            collect_expr_deps(rhs, out);
        }
        ExprKind::Unary { expr, .. }
        | ExprKind::TryOp(expr)
        | ExprKind::Comptime(expr)
        | ExprKind::Throw(expr)
        | ExprKind::Become(expr) => collect_expr_deps(expr, out),
        ExprKind::Assign { target, value, .. } => {
            collect_expr_deps(target, out);
            collect_expr_deps(value, out);
        }
        ExprKind::Block(b) | ExprKind::Loop { body: b } => collect_block_deps(b, out),
        ExprKind::If {
            cond,
            then_block,
            else_branch,
        } => {
            collect_expr_deps(cond, out);
            collect_block_deps(then_block, out);
            if let Some(e) = else_branch {
                collect_expr_deps(e, out);
            }
        }
        ExprKind::While { cond, body } => {
            collect_expr_deps(cond, out);
            collect_block_deps(body, out);
        }
        ExprKind::For {
            iter,
            body,
            else_block,
            ..
        } => {
            collect_expr_deps(iter, out);
            collect_block_deps(body, out);
            if let Some(eb) = else_block {
                collect_block_deps(eb, out);
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            collect_expr_deps(scrutinee, out);
            for arm in arms {
                if let Some(g) = &arm.guard {
                    collect_expr_deps(g, out);
                }
                collect_expr_deps(&arm.body, out);
            }
        }
        ExprKind::Closure { body, .. } => collect_expr_deps(body, out),
        ExprKind::With { bindings, body } => {
            for b in bindings {
                collect_expr_deps(&b.handler, out);
            }
            collect_block_deps(body, out);
        }
        ExprKind::Handle { expr, arms, .. } => {
            collect_expr_deps(expr, out);
            for arm in arms {
                collect_expr_deps(&arm.body, out);
            }
        }
        ExprKind::Try { body, catch_arms } => {
            collect_expr_deps(body, out);
            if let Some(arms) = catch_arms {
                for arm in arms {
                    collect_expr_deps(&arm.body, out);
                }
            }
        }
        ExprKind::Return(Some(e)) | ExprKind::Break(Some(e)) | ExprKind::Resume(Some(e)) => {
            collect_expr_deps(e, out);
        }
        ExprKind::Array(xs) | ExprKind::Tuple(xs) => {
            for x in xs {
                collect_expr_deps(x, out);
            }
        }
        ExprKind::StructLit {
            path,
            fields,
            spread,
            ..
        } => {
            out.insert(path.display());
            for f in fields {
                collect_expr_deps(&f.value, out);
            }
            if let Some(sp) = spread {
                collect_expr_deps(sp, out);
            }
        }
        ExprKind::Field { base, .. } | ExprKind::TupleIndex { base, .. } => {
            collect_expr_deps(base, out);
        }
        ExprKind::Index { base, index } => {
            collect_expr_deps(base, out);
            collect_expr_deps(index, out);
        }
        ExprKind::InterpStr(parts) | ExprKind::TaggedStr { parts, .. } => {
            for p in parts {
                if let InterpPart::Expr(e) = p {
                    collect_expr_deps(e, out);
                }
            }
        }
        ExprKind::View { nodes, .. } => collect_view_deps(nodes, out),
        _ => {}
    }
}

fn collect_view_deps(nodes: &[ViewNode], out: &mut BTreeSet<String>) {
    for n in nodes {
        match n {
            ViewNode::Element(el) => {
                for a in &el.attrs {
                    if let ViewAttrValue::Expr(e) = &a.value {
                        collect_expr_deps(e, out);
                    }
                }
                collect_view_deps(&el.children, out);
            }
            ViewNode::Text(e)
            | ViewNode::Expr(e)
            | ViewNode::Raw(e)
            | ViewNode::CodeGrace(e)
            | ViewNode::Component(e) => collect_expr_deps(e, out),
            ViewNode::If {
                cond,
                then_nodes,
                else_nodes,
                ..
            } => {
                collect_expr_deps(cond, out);
                collect_view_deps(then_nodes, out);
                collect_view_deps(else_nodes, out);
            }
            ViewNode::For { iter, body, .. } => {
                collect_expr_deps(iter, out);
                collect_view_deps(body, out);
            }
            ViewNode::Stmt(s) => match &s.kind {
                StmtKind::Let { init, .. } | StmtKind::Var { init, .. } => {
                    collect_expr_deps(init, out);
                }
                StmtKind::Expr(e) => collect_expr_deps(e, out),
                _ => {}
            },
        }
    }
}
