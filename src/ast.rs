//! Complete Abstract Syntax Tree for Grace (GRACE.md §3).

use crate::span::Span;

#[derive(Clone, Debug, PartialEq)]
pub struct SourceFile {
    pub module_docs: Vec<String>,
    pub inner_attrs: Vec<Attr>,
    pub items: Vec<Item>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Ident {
    pub name: String,
    pub span: Span,
}

impl Ident {
    pub fn new(name: impl Into<String>, span: Span) -> Self {
        Self {
            name: name.into(),
            span,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Path {
    pub segments: Vec<Ident>,
    pub span: Span,
}

impl Path {
    pub fn single(id: Ident) -> Self {
        let span = id.span;
        Self {
            segments: vec![id],
            span,
        }
    }

    pub fn display(&self) -> String {
        self.segments
            .iter()
            .map(|s| s.name.as_str())
            .collect::<Vec<_>>()
            .join(".")
    }

    pub fn last_name(&self) -> &str {
        self.segments.last().map(|s| s.name.as_str()).unwrap_or("")
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Attr {
    pub path: Path,
    pub args: Vec<AttrArg>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct AttrArg {
    pub name: Option<Ident>,
    pub value: Expr,
    pub span: Span,
}

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum Visibility {
    Private,
    Pub,
    PubRead,
}

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum ResourceQual {
    Affine,
    Copy,
    Must,
}

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum ParamMode {
    Borrow,
    Mut,
    Take,
}

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum OpDiscipline {
    Abort,
    Sync,
    Ctl,
}

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum FfiTier {
    SandboxWasm,
    TrustedNative,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Item {
    pub docs: Vec<String>,
    pub attrs: Vec<Attr>,
    pub vis: Visibility,
    pub kind: ItemKind,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub enum ItemKind {
    Import(ImportTree),
    Fn(FnDecl),
    Struct(StructDecl),
    Enum(EnumDecl),
    Union(UnionDecl),
    TypeAlias(TypeAliasDecl),
    Trait(TraitDecl),
    Impl(ImplDecl),
    Effect(EffectDecl),
    Handler(HandlerDecl),
    Const(ConstDecl),
    Static(StaticDecl),
    Extern(ExternDecl),
    Test(TestDecl),
    Bench(BenchDecl),
}

#[derive(Clone, Debug, PartialEq)]
pub enum ImportTree {
    Path {
        path: Path,
        alias: Option<Ident>,
        span: Span,
    },
    Group {
        prefix: Path,
        items: Vec<ImportTree>,
        span: Span,
    },
}

#[derive(Clone, Debug, PartialEq)]
pub struct GenericParam {
    pub kind: GenericParamKind,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub enum GenericParamKind {
    Type {
        name: Ident,
        bounds: Vec<TypeBound>,
        default: Option<TypeExpr>,
    },
    Origin(Ident),
    Effect(Ident),
    Const {
        name: Ident,
        ty: TypeExpr,
        default: Option<Expr>,
    },
}

#[derive(Clone, Debug, PartialEq)]
pub enum GenericArg {
    Provenance(ProvenanceClause),
    Type(TypeExpr),
    Expr(Expr),
}

#[derive(Clone, Debug, PartialEq)]
pub struct FieldProjItem {
    pub mutable: bool,
    pub path: Vec<Ident>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct FieldProj {
    pub items: Vec<FieldProjItem>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Param {
    pub attrs: Vec<Attr>,
    pub is_comptime: bool,
    pub mode: ParamMode,
    pub name: Ident,
    pub is_self: bool,
    pub proj: Option<FieldProj>,
    pub ty: Option<TypeExpr>,
    pub default: Option<Expr>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct EffectItem {
    pub path: Path,
    pub args: Vec<GenericArg>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct EffectRow {
    pub items: Vec<EffectItem>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub enum WherePred {
    Bound {
        ty: TypeExpr,
        bounds: Vec<TypeBound>,
        span: Span,
    },
    Eq {
        lhs: TypeExpr,
        rhs: TypeExpr,
        span: Span,
    },
    Refinement(Expr),
}

#[derive(Clone, Debug, PartialEq)]
pub struct EnsuresClause {
    pub binder: Option<Ident>,
    pub cond: Expr,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct FnDecl {
    pub is_comptime: bool,
    pub name: Ident,
    pub generics: Vec<GenericParam>,
    pub params: Vec<Param>,
    pub ret: Option<TypeExpr>,
    pub effects: Option<EffectRow>,
    pub throws: Option<TypeExpr>,
    pub where_preds: Vec<WherePred>,
    pub requires: Vec<Expr>,
    pub ensures: Vec<EnsuresClause>,
    pub body: Option<FnBody>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub enum FnBody {
    Block(Block),
    Expr(Expr),
}

#[derive(Clone, Debug, PartialEq)]
pub struct FieldDecl {
    pub docs: Vec<String>,
    pub attrs: Vec<Attr>,
    pub vis: Visibility,
    pub name: Ident,
    pub ty: TypeExpr,
    pub default: Option<Expr>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct TupleField {
    pub attrs: Vec<Attr>,
    pub vis: Visibility,
    pub ty: TypeExpr,
    pub default: Option<Expr>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub enum StructBody {
    Named(Vec<FieldDecl>),
    Tuple(Vec<TupleField>),
    Unit,
}

#[derive(Clone, Debug, PartialEq)]
pub struct StructDecl {
    pub qual: ResourceQual,
    pub name: Ident,
    pub generics: Vec<GenericParam>,
    pub where_preds: Vec<WherePred>,
    pub body: StructBody,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct EnumVariant {
    pub docs: Vec<String>,
    pub attrs: Vec<Attr>,
    pub name: Ident,
    pub body: StructBody,
    pub discriminant: Option<Expr>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct EnumDecl {
    pub qual: ResourceQual,
    pub name: Ident,
    pub generics: Vec<GenericParam>,
    pub where_preds: Vec<WherePred>,
    pub variants: Vec<EnumVariant>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct UnionDecl {
    pub is_copy: bool,
    pub name: Ident,
    pub generics: Vec<GenericParam>,
    pub where_preds: Vec<WherePred>,
    pub fields: Vec<FieldDecl>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct TypeAliasDecl {
    pub name: Ident,
    pub generics: Vec<GenericParam>,
    pub target: TypeExpr,
    pub refinement: Option<Expr>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct TraitDecl {
    pub name: Ident,
    pub generics: Vec<GenericParam>,
    pub supertraits: Vec<TypeBound>,
    pub where_preds: Vec<WherePred>,
    pub items: Vec<TraitItem>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub enum TraitItem {
    Fn(FnDecl),
    AssocType {
        name: Ident,
        bounds: Vec<TypeBound>,
        default: Option<TypeExpr>,
        span: Span,
    },
    AssocConst {
        name: Ident,
        ty: TypeExpr,
        default: Option<Expr>,
        span: Span,
    },
}

#[derive(Clone, Debug, PartialEq)]
pub struct ImplDecl {
    pub generics: Vec<GenericParam>,
    pub trait_ref: Option<TypeExpr>,
    pub target: TypeExpr,
    pub where_preds: Vec<WherePred>,
    pub items: Vec<Item>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct EffectOp {
    pub docs: Vec<String>,
    pub attrs: Vec<Attr>,
    pub discipline: OpDiscipline,
    pub sig: FnDecl,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct EffectDecl {
    pub name: Ident,
    pub generics: Vec<GenericParam>,
    pub where_preds: Vec<WherePred>,
    pub ops: Vec<EffectOp>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub enum HandlerMember {
    Stmt(Stmt),
    Arm(HandlerArm),
}

#[derive(Clone, Debug, PartialEq)]
pub struct HandlerArm {
    pub discipline: Option<OpDiscipline>, // None for `return x => ...`
    pub name: Ident,
    pub params: Vec<Pattern>,
    pub typed_params: Vec<Param>,
    pub body: Expr,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct HandlerDecl {
    pub path: Path,
    pub generics: Vec<GenericParam>,
    pub params: Vec<Param>,
    pub handles: EffectRow,
    pub effects: Option<EffectRow>,
    pub throws: Option<TypeExpr>,
    pub members: Vec<HandlerMember>,
    pub forwards_rest: bool,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ConstDecl {
    pub name: Ident,
    pub ty: TypeExpr,
    pub value: Expr,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct StaticDecl {
    pub name: Ident,
    pub ty: TypeExpr,
    pub value: Expr,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ExternFn {
    pub attrs: Vec<Attr>,
    pub name: Ident,
    pub params: Vec<Param>,
    pub ret: Option<TypeExpr>,
    pub throws: Option<TypeExpr>,
    pub link_name: Option<String>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ExternDecl {
    pub tier: FfiTier,
    pub name: Ident,
    pub fns: Vec<ExternFn>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct TestDecl {
    pub name: String,
    pub params: Vec<Param>,
    pub body: Block,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct BenchDecl {
    pub name: String,
    pub params: Vec<Param>,
    pub body: Block,
    pub span: Span,
}

// ---------- Types & Provenance ----------

#[derive(Clone, Debug, PartialEq)]
pub struct ProvenanceClause {
    pub items: Vec<Ident>,
    pub span: Span,
}

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum CallableStorage {
    Scoped,
    Ref,
    Own,
}

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum CallableKind {
    Shared,
    Mut,
    Once,
}

#[derive(Clone, Debug, PartialEq)]
pub struct CallableParam {
    pub mode: ParamMode,
    pub ty: TypeExpr,
}

#[derive(Clone, Debug, PartialEq)]
pub struct TypeExpr {
    pub kind: TypeKind,
    pub provenance: Option<ProvenanceClause>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub enum TypeKind {
    Path {
        path: Path,
        args: Vec<GenericArg>,
    },
    Slice(Box<TypeExpr>),
    Array {
        elem: Box<TypeExpr>,
        len: Box<Expr>,
    },
    Unit,
    Tuple(Vec<TypeExpr>),
    Ref {
        mutable: bool,
        inner: Box<TypeExpr>,
    },
    Dyn(Vec<TypeBound>),
    Callable {
        storage: CallableStorage,
        kind: CallableKind,
        params: Vec<CallableParam>,
        ret: Option<Box<TypeExpr>>,
        effects: Option<EffectRow>,
        throws: Option<Box<TypeExpr>>,
    },
    Union(Vec<TypeExpr>),
    Never,
    SelfType,
    Infer,
}

#[derive(Clone, Debug, PartialEq)]
pub enum TypeBound {
    Trait {
        path: Path,
        args: Vec<GenericArg>,
        span: Span,
    },
    Callable(TypeExpr),
}

// ---------- Patterns ----------

#[derive(Clone, Debug, PartialEq)]
pub struct Pattern {
    pub kind: PatternKind,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub enum PatternKind {
    Wildcard,
    Rest,
    Literal(Literal),
    Range {
        lo: Literal,
        hi: Literal,
        inclusive: bool,
    },
    Ident {
        mode: ParamMode,
        name: Ident,
        subpat: Option<Box<Pattern>>,
    },
    Tuple(Vec<Pattern>),
    Slice(Vec<SlicePatItem>),
    Struct {
        path: Path,
        fields: Vec<FieldPat>,
        has_rest: bool,
    },
    Variant {
        path: Option<Path>, // None => leading-dot `.Variant`
        variant: Ident,
        args: VariantPatArgs,
    },
    Or(Vec<Pattern>),
}

#[derive(Clone, Debug, PartialEq)]
pub enum SlicePatItem {
    Rest(Option<Ident>),
    Pat(Pattern),
}

#[derive(Clone, Debug, PartialEq)]
pub struct FieldPat {
    pub mode: ParamMode,
    pub name: Ident,
    pub pat: Option<Pattern>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub enum VariantPatArgs {
    Unit,
    Tuple(Vec<Pattern>),
    Struct {
        fields: Vec<FieldPat>,
        has_rest: bool,
    },
}

// ---------- Statements & Expressions ----------

#[derive(Clone, Debug, PartialEq)]
pub struct Block {
    pub stmts: Vec<Stmt>,
    pub tail: Option<Box<Expr>>,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Stmt {
    pub kind: StmtKind,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub enum StmtKind {
    Let {
        pat: Pattern,
        ty: Option<TypeExpr>,
        init: Expr,
        else_block: Option<Block>,
    },
    Var {
        pat: Pattern,
        ty: Option<TypeExpr>,
        init: Expr,
        is_ref_alias: bool,
    },
    Use {
        mutable: bool,
        pat: Pattern,
        ty: Option<TypeExpr>,
        init: Expr,
        on_close: Option<Expr>,
    },
    Defer(Expr),
    ErrDefer(Expr),
    Check {
        cond: Expr,
        else_expr: Expr,
    },
    Assert {
        cond: Expr,
        message: Option<Expr>,
    },
    Item(Box<Item>),
    Expr(Expr),
}

#[derive(Clone, Debug, PartialEq)]
pub enum Literal {
    Int(i128, Option<String>),
    Float(f64, Option<String>),
    Char(char),
    Byte(u8),
    Str(String),
    ByteStr(Vec<u8>),
    CStr(String),
    Bool(bool),
}

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum UnaryOp {
    Neg,
    Not,
    BitNot,
    Take,
    Mut,
}

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum BinaryOp {
    Add,
    Sub,
    Mul,
    Div,
    Rem,
    BitAnd,
    BitOr,
    BitXor,
    Shl,
    Shr,
    Eq,
    Ne,
    Lt,
    Le,
    Gt,
    Ge,
    And,
    Or,
    Coalesce,
}

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum AssignOp {
    Assign,
    AddAssign,
    SubAssign,
    MulAssign,
    DivAssign,
    RemAssign,
    BitAndAssign,
    BitOrAssign,
    BitXorAssign,
    ShlAssign,
    ShrAssign,
}

#[derive(Clone, Debug, PartialEq)]
pub struct CallArg {
    pub label: Option<Ident>,
    pub mode: ParamMode,
    pub value: Expr,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct FieldInit {
    pub name: Ident,
    pub value: Expr,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ClosureParam {
    pub mode: ParamMode,
    pub pat: Pattern,
    pub ty: Option<TypeExpr>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct MatchArm {
    pub pat: Pattern,
    pub guard: Option<Expr>,
    pub body: Expr,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct WithBinding {
    pub effect_path: Option<Path>,
    pub handler: Expr,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub enum InterpPart {
    Literal(String),
    Expr(Expr),
}

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum ViewKind {
    /// Compile-time coalesced, auto-XSS-escaped HTML5/SVG/Wasm-Island view -> `str`
    Html,
    /// Declarative native UI widget tree -> `UiNode`
    Ui,
}

#[derive(Clone, Debug, PartialEq)]
pub enum ViewAttrValue {
    /// Bare boolean attribute/flag, e.g. `disabled`, `hidden`, `defer`
    Flag,
    /// Attribute/prop with a static or dynamic expression value
    Expr(Expr),
}

#[derive(Clone, Debug, PartialEq)]
pub struct ViewAttr {
    pub name: String,
    pub value: ViewAttrValue,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ViewElement {
    pub tag: String,
    pub id: Option<String>,
    pub classes: Vec<String>,
    pub attrs: Vec<ViewAttr>,
    pub children: Vec<ViewNode>,
    pub is_island: bool,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub enum ViewNode {
    Element(ViewElement),
    Text(Expr),
    Expr(Expr),
    Raw(Expr),
    CodeGrace(Expr),
    Component(Expr),
    If {
        cond: Box<Expr>,
        then_nodes: Vec<ViewNode>,
        else_nodes: Vec<ViewNode>,
        span: Span,
    },
    For {
        pat: Pattern,
        iter: Box<Expr>,
        body: Vec<ViewNode>,
        span: Span,
    },
    Stmt(Box<Stmt>),
}

#[derive(Clone, Debug, PartialEq)]
pub struct Expr {
    pub kind: ExprKind,
    pub span: Span,
}

#[derive(Clone, Debug, PartialEq)]
pub enum ExprKind {
    Literal(Literal),
    InterpStr(Vec<InterpPart>),
    TaggedStr {
        tag: String,
        parts: Vec<InterpPart>,
    },
    View {
        kind: ViewKind,
        nodes: Vec<ViewNode>,
    },
    Path {
        path: Path,
        args: Vec<GenericArg>,
    },
    LeadingDot {
        variant: Ident,
        args: Option<Vec<CallArg>>,
        fields: Option<Vec<FieldInit>>,
    },
    SelfVal,
    Unit,
    Tuple(Vec<Expr>),
    Array(Vec<Expr>),
    RepeatArray {
        val: Box<Expr>,
        count: Box<Expr>,
    },
    Comprehension {
        elem: Box<Expr>,
        pat: Pattern,
        iter: Box<Expr>,
        cond: Option<Box<Expr>>,
    },
    MapLit(Vec<(Expr, Expr)>),
    StructLit {
        path: Path,
        args: Vec<GenericArg>,
        fields: Vec<FieldInit>,
        spread: Option<Box<Expr>>,
    },
    Unary {
        op: UnaryOp,
        expr: Box<Expr>,
    },
    Binary {
        op: BinaryOp,
        lhs: Box<Expr>,
        rhs: Box<Expr>,
    },
    Assign {
        op: AssignOp,
        target: Box<Expr>,
        value: Box<Expr>,
    },
    Range {
        start: Option<Box<Expr>>,
        end: Option<Box<Expr>>,
        inclusive: bool,
    },
    Is {
        expr: Box<Expr>,
        pat: Pattern,
    },
    TryOp(Box<Expr>),
    Field {
        base: Box<Expr>,
        field: Ident,
    },
    TupleIndex {
        base: Box<Expr>,
        index: usize,
    },
    ComptimeField {
        base: Box<Expr>,
        field_expr: Box<Expr>,
    },
    MethodCall {
        receiver: Box<Expr>,
        method: Ident,
        type_args: Vec<GenericArg>,
        args: Vec<CallArg>,
    },
    Call {
        callee: Box<Expr>,
        type_args: Vec<GenericArg>,
        args: Vec<CallArg>,
    },
    Index {
        base: Box<Expr>,
        index: Box<Expr>,
    },
    Block(Block),
    Closure {
        params: Vec<ClosureParam>,
        ret: Option<TypeExpr>,
        body: Box<Expr>,
    },
    If {
        cond: Box<Expr>,
        then_block: Block,
        else_branch: Option<Box<Expr>>,
    },
    Match {
        take_scrutinee: bool,
        scrutinee: Box<Expr>,
        arms: Vec<MatchArm>,
    },
    For {
        mode: ParamMode,
        mutable: bool,
        pat: Pattern,
        iter: Box<Expr>,
        body: Block,
        else_block: Option<Block>,
    },
    While {
        cond: Box<Expr>,
        body: Block,
    },
    Loop {
        body: Block,
    },
    Try {
        body: Box<Expr>,
        catch_arms: Option<Vec<MatchArm>>,
    },
    Handle {
        expr: Box<Expr>,
        effects: EffectRow,
        arms: Vec<HandlerArm>,
    },
    With {
        bindings: Vec<WithBinding>,
        body: Block,
    },
    Comptime(Box<Expr>),
    Return(Option<Box<Expr>>),
    Become(Box<Expr>),
    Break(Option<Box<Expr>>),
    Continue,
    Throw(Box<Expr>),
    Resume(Option<Box<Expr>>),
}
