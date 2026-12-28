//! Semantic type system, provenance lattice, effect rows, and conditional resource tiers.

use crate::ast::{CallableKind, CallableStorage, ParamMode, ResourceQual, Visibility};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fmt;

/// A provenance set `of(a, b)` tracking which source bindings a borrow may point into.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash)]
pub struct ProvenanceSet {
    pub origins: BTreeSet<String>,
}

impl ProvenanceSet {
    pub fn empty() -> Self {
        Self::default()
    }

    pub fn single(name: impl Into<String>) -> Self {
        let mut s = BTreeSet::new();
        s.insert(name.into());
        Self { origins: s }
    }

    pub fn static_prov() -> Self {
        Self::single("static")
    }

    pub fn is_empty(&self) -> bool {
        self.origins.is_empty()
    }

    pub fn is_static_only(&self) -> bool {
        self.origins.len() == 1 && self.origins.contains("static")
    }

    pub fn union(&self, other: &Self) -> Self {
        let mut out = self.origins.clone();
        out.extend(other.origins.iter().cloned());
        Self { origins: out }
    }

    pub fn is_subset_of(&self, allowed: &Self) -> bool {
        self.origins
            .iter()
            .all(|o| o == "static" || allowed.origins.contains(o))
    }

    pub fn display(&self) -> String {
        let items: Vec<&str> = self.origins.iter().map(|s| s.as_str()).collect();
        format!("of({})", items.join(", "))
    }
}

/// Effect row conjunction `with A + B + e`.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct EffectSet {
    pub effects: BTreeSet<String>,
    pub row_vars: BTreeSet<String>,
}

impl EffectSet {
    pub fn pure() -> Self {
        Self::default()
    }

    pub fn is_pure(&self) -> bool {
        self.effects.is_empty() && self.row_vars.is_empty()
    }

    pub fn insert_effect(&mut self, eff: impl Into<String>) {
        self.effects.insert(eff.into());
    }

    pub fn insert_var(&mut self, var: impl Into<String>) {
        self.row_vars.insert(var.into());
    }

    pub fn union(&self, other: &Self) -> Self {
        let mut out = self.clone();
        out.effects.extend(other.effects.iter().cloned());
        out.row_vars.extend(other.row_vars.iter().cloned());
        out
    }

    pub fn contains_effect(&self, eff: &str) -> bool {
        if self.effects.contains(eff) || !self.row_vars.is_empty() {
            return true;
        }
        // Allow short unqualified match (`Clock` vs `std.time.Clock`)
        let leaf = eff.rsplit('.').next().unwrap_or(eff);
        self.effects
            .iter()
            .any(|e| e == eff || e.rsplit('.').next() == Some(leaf))
    }

    pub fn display(&self) -> String {
        if self.is_pure() {
            return "{}".to_string();
        }
        let mut parts: Vec<&str> = self.effects.iter().map(|s| s.as_str()).collect();
        parts.extend(self.row_vars.iter().map(|s| s.as_str()));
        parts.join(" + ")
    }
}

/// Semantic Grace type.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Ty {
    Bool,
    Char,
    Str,
    Bytes,
    I8,
    I16,
    I32,
    I64,
    I128,
    Isize,
    U8,
    U16,
    U32,
    U64,
    U128,
    Usize,
    F16,
    F32,
    F64,
    Unit,
    Never,
    Arena,
    Ref {
        mutable: bool,
        inner: Box<Ty>,
        prov: ProvenanceSet,
    },
    Slice {
        elem: Box<Ty>,
        prov: ProvenanceSet,
    },
    Array {
        elem: Box<Ty>,
        len: usize,
    },
    Tuple(Vec<Ty>),
    Named {
        name: String,
        args: Vec<Ty>,
        prov: ProvenanceSet,
    },
    Union(Vec<Ty>),
    Dyn(Vec<String>),
    Callable {
        storage: CallableStorage,
        kind: CallableKind,
        params: Vec<(ParamMode, Ty)>,
        ret: Box<Ty>,
        effects: EffectSet,
        throws: Vec<Ty>,
        prov: ProvenanceSet,
    },
    TypeVar(String),
    Unknown,
}

impl Ty {
    pub fn is_int(&self) -> bool {
        matches!(
            self,
            Ty::I8
                | Ty::I16
                | Ty::I32
                | Ty::I64
                | Ty::I128
                | Ty::Isize
                | Ty::U8
                | Ty::U16
                | Ty::U32
                | Ty::U64
                | Ty::U128
                | Ty::Usize
        )
    }

    pub fn is_unsigned(&self) -> bool {
        matches!(
            self,
            Ty::U8 | Ty::U16 | Ty::U32 | Ty::U64 | Ty::U128 | Ty::Usize
        )
    }

    pub fn is_float(&self) -> bool {
        matches!(self, Ty::F16 | Ty::F32 | Ty::F64)
    }

    pub fn is_numeric(&self) -> bool {
        self.is_int() || self.is_float()
    }

    pub fn is_primitive_copy(&self) -> bool {
        self.is_numeric() || matches!(self, Ty::Bool | Ty::Char | Ty::Unit | Ty::Never)
    }

    pub fn provenance(&self) -> ProvenanceSet {
        match self {
            Ty::Ref { inner, prov, .. } => prov.union(&inner.provenance()),
            Ty::Slice { prov, .. } | Ty::Named { prov, .. } | Ty::Callable { prov, .. } => {
                prov.clone()
            }
            Ty::Tuple(ts) => {
                let mut p = ProvenanceSet::empty();
                for t in ts {
                    p = p.union(&t.provenance());
                }
                p
            }
            _ => ProvenanceSet::empty(),
        }
    }

    pub fn with_provenance(mut self, prov: ProvenanceSet) -> Self {
        match &mut self {
            Ty::Ref { prov: p, .. }
            | Ty::Slice { prov: p, .. }
            | Ty::Named { prov: p, .. }
            | Ty::Callable { prov: p, .. } => {
                *p = prov;
            }
            _ => {}
        }
        self
    }

    pub fn strip_ref(&self) -> &Ty {
        match self {
            Ty::Ref { inner, .. } => inner.strip_ref(),
            other => other,
        }
    }

    pub fn is_ref(&self) -> bool {
        matches!(self, Ty::Ref { .. } | Ty::Slice { .. })
    }

    pub fn is_mut_ref(&self) -> bool {
        matches!(self, Ty::Ref { mutable: true, .. })
    }

    /// Structural type compatibility (handles `Unknown`, `Never`, `ref` coercion, numeric literals).
    pub fn compatible_with(&self, expected: &Ty) -> bool {
        if self == expected
            || matches!(self, Ty::Unknown | Ty::Never)
            || matches!(expected, Ty::Unknown)
        {
            return true;
        }
        if matches!(self, Ty::TypeVar(_)) || matches!(expected, Ty::TypeVar(_)) {
            return true;
        }
        match (self, expected) {
            // Auto-borrow `T` to `ref T`, `[T; N]` / `Vec[T]` / `Bytes` to `[T]`, `str` to `ref str`
            (a, Ty::Ref { mutable: false, inner, .. }) => a.compatible_with(inner),
            (Ty::Ref { inner, .. }, b) => inner.compatible_with(b),
            (Ty::Array { elem, .. }, Ty::Slice { elem: se, .. }) => elem.compatible_with(se),
            (Ty::Array { elem, .. }, Ty::Named { name, args, .. })
                if (name == "Vec" || name == "std.Vec") && args.len() == 1 =>
            {
                elem.compatible_with(&args[0])
            }
            (Ty::Named { name, args, .. }, Ty::Slice { elem: se, .. })
                if (name == "Vec" || name == "std.Vec") && args.len() == 1 =>
            {
                args[0].compatible_with(se)
            }
            (Ty::Bytes, Ty::Slice { elem, .. }) if **elem == Ty::U8 => true,
            (Ty::Str, Ty::Slice { elem, .. }) if **elem == Ty::U8 => true,
            (Ty::Slice { elem: a, .. }, Ty::Slice { elem: b, .. }) => a.compatible_with(b),
            (Ty::Array { elem: a, .. }, Ty::Array { elem: b, .. }) => a.compatible_with(b),
            (Ty::Tuple(a), Ty::Tuple(b)) if a.len() == b.len() => {
                a.iter().zip(b.iter()).all(|(x, y)| x.compatible_with(y))
            }
            (
                Ty::Named {
                    name: n1,
                    args: a1,
                    ..
                },
                Ty::Named {
                    name: n2,
                    args: a2,
                    ..
                },
            ) => {
                let l1 = n1.rsplit('.').next().unwrap_or(n1);
                let l2 = n2.rsplit('.').next().unwrap_or(n2);
                l1 == l2
                    && (a1.is_empty()
                        || a2.is_empty()
                        || (a1.len() == a2.len()
                            && a1.iter().zip(a2.iter()).all(|(x, y)| x.compatible_with(y))))
            }
            (Ty::Union(ms), other) => ms.iter().all(|m| m.compatible_with(other)),
            (other, Ty::Union(ms)) => ms.iter().any(|m| other.compatible_with(m)),
            (a, b) if a.is_int() && b.is_int() => true,
            (a, b) if a.is_float() && b.is_float() => true,
            (Ty::Callable { .. }, Ty::Callable { .. }) => true,
            _ => false,
        }
    }
}

impl fmt::Display for Ty {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Ty::Bool => write!(f, "bool"),
            Ty::Char => write!(f, "char"),
            Ty::Str => write!(f, "str"),
            Ty::Bytes => write!(f, "Bytes"),
            Ty::I8 => write!(f, "i8"),
            Ty::I16 => write!(f, "i16"),
            Ty::I32 => write!(f, "i32"),
            Ty::I64 => write!(f, "i64"),
            Ty::I128 => write!(f, "i128"),
            Ty::Isize => write!(f, "isize"),
            Ty::U8 => write!(f, "u8"),
            Ty::U16 => write!(f, "u16"),
            Ty::U32 => write!(f, "u32"),
            Ty::U64 => write!(f, "u64"),
            Ty::U128 => write!(f, "u128"),
            Ty::Usize => write!(f, "usize"),
            Ty::F16 => write!(f, "f16"),
            Ty::F32 => write!(f, "f32"),
            Ty::F64 => write!(f, "f64"),
            Ty::Unit => write!(f, "()"),
            Ty::Never => write!(f, "never"),
            Ty::Arena => write!(f, "Arena"),
            Ty::Ref {
                mutable,
                inner,
                prov,
            } => {
                if *mutable {
                    write!(f, "ref mut {inner}")?;
                } else {
                    write!(f, "ref {inner}")?;
                }
                if !prov.is_empty() {
                    write!(f, " {}", prov.display())?;
                }
                Ok(())
            }
            Ty::Slice { elem, prov } => {
                write!(f, "[{elem}]")?;
                if !prov.is_empty() {
                    write!(f, " {}", prov.display())?;
                }
                Ok(())
            }
            Ty::Array { elem, len } => write!(f, "[{elem}; {len}]"),
            Ty::Tuple(ts) => {
                let s: Vec<String> = ts.iter().map(|t| t.to_string()).collect();
                write!(f, "({})", s.join(", "))
            }
            Ty::Named { name, args, prov } => {
                write!(f, "{name}")?;
                if !args.is_empty() {
                    let s: Vec<String> = args.iter().map(|t| t.to_string()).collect();
                    write!(f, "[{}]", s.join(", "))?;
                }
                if !prov.is_empty() {
                    write!(f, " {}", prov.display())?;
                }
                Ok(())
            }
            Ty::Union(ms) => {
                let s: Vec<String> = ms.iter().map(|t| t.to_string()).collect();
                write!(f, "{}", s.join(" | "))
            }
            Ty::Dyn(bs) => write!(f, "dyn {}", bs.join(" + ")),
            Ty::Callable {
                storage,
                kind,
                params,
                ret,
                effects,
                throws,
                ..
            } => {
                match storage {
                    CallableStorage::Own => write!(f, "own ")?,
                    CallableStorage::Ref => write!(f, "ref ")?,
                    CallableStorage::Scoped => {}
                }
                match kind {
                    CallableKind::Mut => write!(f, "mut ")?,
                    CallableKind::Once => write!(f, "once ")?,
                    CallableKind::Shared => {}
                }
                let ps: Vec<String> = params
                    .iter()
                    .map(|(m, t)| match m {
                        ParamMode::Borrow => t.to_string(),
                        ParamMode::Mut => format!("mut {t}"),
                        ParamMode::Take => format!("take {t}"),
                    })
                    .collect();
                write!(f, "fn({}) -> {ret}", ps.join(", "))?;
                if !effects.is_pure() {
                    write!(f, " with {}", effects.display())?;
                }
                if !throws.is_empty() {
                    let ts: Vec<String> = throws.iter().map(|t| t.to_string()).collect();
                    write!(f, " throws {}", ts.join(" | "))?;
                }
                Ok(())
            }
            Ty::TypeVar(v) => write!(f, "{v}"),
            Ty::Unknown => write!(f, "_"),
        }
    }
}

/// Struct field descriptor stored in the type environment.
#[derive(Clone, Debug)]
pub struct FieldInfo {
    pub name: String,
    pub ty: Ty,
    pub vis: Visibility,
    pub has_default: bool,
}

/// Struct declaration metadata.
#[derive(Clone, Debug)]
pub struct StructInfo {
    pub name: String,
    pub qual: ResourceQual,
    pub fields: Vec<FieldInfo>,
    pub defining_module: String,
    pub has_close_method: bool,
}

/// Enum declaration metadata.
#[derive(Clone, Debug)]
pub struct EnumInfo {
    pub name: String,
    pub qual: ResourceQual,
    pub variants: BTreeMap<String, Vec<Ty>>,
}

/// Split-borrow field projection summary attached to a function parameter.
#[derive(Clone, Debug, Default)]
pub struct ParamProjection {
    /// If empty, whole parameter is borrowed with its `ParamMode`.
    /// Otherwise only the named field paths are borrowed (with per-field mutability).
    pub fields: Vec<(String, bool)>,
}

/// Modular function signature summary (SOLE input to caller type & borrow checking!).
#[derive(Clone, Debug)]
pub struct FnSig {
    pub name: String,
    pub owner_type: Option<String>,
    pub params: Vec<(String, ParamMode, Ty, ParamProjection)>,
    pub ret: Ty,
    pub effects: EffectSet,
    pub throws: Vec<Ty>,
    pub is_comptime: bool,
    pub has_requires: bool,
}

/// Effect declaration metadata.
#[derive(Clone, Debug)]
pub struct EffectInfo {
    pub name: String,
    pub ops: HashMap<String, (crate::ast::OpDiscipline, FnSig)>,
}

/// Refined type alias metadata (`type Percent = u8 where self <= 100`).
#[derive(Clone, Debug)]
pub struct RefinedTypeInfo {
    pub name: String,
    pub base: Ty,
    pub pred: crate::ast::Expr,
}

/// Registry of all declared types, functions, methods, traits, effects, and refinements.
#[derive(Clone, Debug, Default)]
pub struct TypeEnv {
    pub structs: HashMap<String, StructInfo>,
    pub enums: HashMap<String, EnumInfo>,
    pub functions: HashMap<String, FnSig>,
    pub methods: HashMap<(String, String), FnSig>,
    pub effects: HashMap<String, EffectInfo>,
    pub handlers: HashMap<String, Vec<String>>, // handler_name -> handled effects
    pub refined_types: HashMap<String, RefinedTypeInfo>,
    pub traits: BTreeSet<String>,
    pub trait_impls: BTreeSet<(String, String)>, // (Trait, Type)
}

impl TypeEnv {
    pub fn with_builtins() -> Self {
        let mut env = Self::default();
        // Built-in `must` types: `File`, `Task`, `Secret`
        env.structs.insert(
            "File".to_string(),
            StructInfo {
                name: "File".to_string(),
                qual: ResourceQual::Must,
                fields: vec![],
                defining_module: "std.fs".to_string(),
                has_close_method: true,
            },
        );
        env.structs.insert(
            "Task".to_string(),
            StructInfo {
                name: "Task".to_string(),
                qual: ResourceQual::Must,
                fields: vec![],
                defining_module: "std.task".to_string(),
                has_close_method: false,
            },
        );
        env.structs.insert(
            "Secret".to_string(),
            StructInfo {
                name: "Secret".to_string(),
                qual: ResourceQual::Must,
                fields: vec![],
                defining_module: "std.crypto".to_string(),
                has_close_method: false,
            },
        );
        // Built-in affine `Drop` sync types (auto-released, NOT `must`!)
        for name in ["Shared", "Mutex", "Channel", "Sender", "Receiver", "Arena", "Path", "Regex", "Duration", "Instant", "IoError"] {
            env.structs.insert(
                name.to_string(),
                StructInfo {
                    name: name.to_string(),
                    qual: if matches!(name, "Duration" | "Instant") {
                        ResourceQual::Copy
                    } else {
                        ResourceQual::Affine
                    },
                    fields: vec![],
                    defining_module: "std".to_string(),
                    has_close_method: false,
                },
            );
        }
        // Built-in Option & Result enums
        let mut opt_v = BTreeMap::new();
        opt_v.insert("None".to_string(), vec![]);
        opt_v.insert("Some".to_string(), vec![Ty::TypeVar("T".into())]);
        env.enums.insert(
            "Option".to_string(),
            EnumInfo {
                name: "Option".to_string(),
                qual: ResourceQual::Affine,
                variants: opt_v,
            },
        );
        let mut res_v = BTreeMap::new();
        res_v.insert("Ok".to_string(), vec![Ty::TypeVar("T".into())]);
        res_v.insert("Err".to_string(), vec![Ty::TypeVar("E".into())]);
        env.enums.insert(
            "Result".to_string(),
            EnumInfo {
                name: "Result".to_string(),
                qual: ResourceQual::Affine,
                variants: res_v,
            },
        );
        // Built-in stdlib handlers -> effects they satisfy
        env.handlers.insert("fs.memory".into(), vec!["fs.Read".into(), "fs.Write".into()]);
        env.handlers.insert("fs.scoped_dir".into(), vec!["fs.Read".into(), "fs.Write".into()]);
        env.handlers.insert("net.allow_hosts".into(), vec!["net.Http".into()]);
        env.handlers.insert(
            "task.deterministic".into(),
            vec!["task.Async".into(), "Clock".into(), "Random".into()],
        );
        env.handlers.insert("task.multi_thread".into(), vec!["task.Async".into()]);
        env.handlers.insert("Clock.fixed".into(), vec!["Clock".into()]);
        env.handlers.insert("sql.sqlite.memory".into(), vec!["sql.Db".into()]);
        env
    }

    /// Conditional resource tier determination!
    /// `Vec[File]` automatically becomes `Must`; `Vec[i64]` is `Affine`; `copy struct` is `Copy`.
    pub fn resource_tier(&self, ty: &Ty) -> ResourceQual {
        match ty {
            t if t.is_primitive_copy() => ResourceQual::Copy,
            Ty::Ref { .. } | Ty::Slice { .. } => ResourceQual::Copy,
            Ty::Str | Ty::Bytes | Ty::Arena => ResourceQual::Affine,
            Ty::Array { elem, .. } => self.resource_tier(elem),
            Ty::Tuple(ts) => {
                if ts.iter().any(|t| self.resource_tier(t) == ResourceQual::Must) {
                    ResourceQual::Must
                } else if ts.iter().all(|t| self.resource_tier(t) == ResourceQual::Copy) {
                    ResourceQual::Copy
                } else {
                    ResourceQual::Affine
                }
            }
            Ty::Named { name, args, .. } => {
                let leaf = name.rsplit('.').next().unwrap_or(name);
                // Conditional linearity: if ANY owned type argument is `Must`, the container is `Must`!
                if args.iter().any(|a| self.resource_tier(a) == ResourceQual::Must) {
                    return ResourceQual::Must;
                }
                if let Some(s) = self.structs.get(leaf) {
                    if s.qual == ResourceQual::Must {
                        return ResourceQual::Must;
                    }
                    if s.fields
                        .iter()
                        .any(|f| self.resource_tier(&f.ty) == ResourceQual::Must)
                    {
                        return ResourceQual::Must;
                    }
                    return s.qual;
                }
                if let Some(e) = self.enums.get(leaf) {
                    return e.qual;
                }
                ResourceQual::Affine
            }
            Ty::Union(ms) => {
                if ms.iter().any(|m| self.resource_tier(m) == ResourceQual::Must) {
                    ResourceQual::Must
                } else if ms.iter().all(|m| self.resource_tier(m) == ResourceQual::Copy) {
                    ResourceQual::Copy
                } else {
                    ResourceQual::Affine
                }
            }
            _ => ResourceQual::Affine,
        }
    }

    pub fn is_copy(&self, ty: &Ty) -> bool {
        self.resource_tier(ty) == ResourceQual::Copy
    }

    pub fn is_must(&self, ty: &Ty) -> bool {
        self.resource_tier(ty) == ResourceQual::Must
    }
}
