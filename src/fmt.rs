//! Canonical AST-based Grace source formatter (`grace fmt`).

use crate::ast::*;
use std::fmt::Write as _;

pub fn format_source(file: &SourceFile) -> String {
    let mut f = Formatter::new();
    f.fmt_file(file);
    f.out
}

struct Formatter {
    out: String,
    indent: usize,
}

impl Formatter {
    fn new() -> Self {
        Self {
            out: String::new(),
            indent: 0,
        }
    }

    fn pad(&mut self) {
        for _ in 0..self.indent {
            self.out.push_str("    ");
        }
    }

    fn fmt_file(&mut self, file: &SourceFile) {
        for d in &file.module_docs {
            let _ = writeln!(self.out, "//! {d}");
        }
        if !file.module_docs.is_empty() {
            self.out.push('\n');
        }
        for (i, item) in file.items.iter().enumerate() {
            if i > 0 {
                self.out.push('\n');
            }
            self.fmt_item(item);
        }
    }

    fn fmt_item(&mut self, item: &Item) {
        for d in &item.docs {
            self.pad();
            let _ = writeln!(self.out, "/// {d}");
        }
        for a in &item.attrs {
            self.pad();
            self.fmt_attr(a);
            self.out.push('\n');
        }
        self.pad();
        match item.vis {
            Visibility::Pub => self.out.push_str("pub "),
            Visibility::PubRead => self.out.push_str("pub(read) "),
            Visibility::Private => {}
        }
        match &item.kind {
            ItemKind::Import(tree) => {
                self.out.push_str("use ");
                self.fmt_import_tree(tree);
                self.out.push('\n');
            }
            ItemKind::Fn(f) => self.fmt_fn(f),
            ItemKind::Struct(s) => self.fmt_struct(s),
            ItemKind::Enum(e) => self.fmt_enum(e),
            ItemKind::TypeAlias(t) => {
                let _ = write!(self.out, "type {}", t.name.name);
                self.fmt_generics(&t.generics);
                self.out.push_str(" = ");
                self.fmt_type(&t.target);
                if let Some(r) = &t.refinement {
                    self.out.push_str(" where ");
                    self.fmt_expr(r);
                }
                self.out.push('\n');
            }
            ItemKind::Const(c) => {
                let _ = write!(self.out, "const {}: ", c.name.name);
                self.fmt_type(&c.ty);
                self.out.push_str(" = ");
                self.fmt_expr(&c.value);
                self.out.push('\n');
            }
            ItemKind::Effect(eff) => {
                let _ = write!(self.out, "effect {}", eff.name.name);
                self.fmt_generics(&eff.generics);
                self.out.push_str(" {\n");
                self.indent += 1;
                for op in &eff.ops {
                    self.pad();
                    let disc = match op.discipline {
                        OpDiscipline::Abort => "abort",
                        OpDiscipline::Sync => "sync",
                        OpDiscipline::Ctl => "ctl",
                    };
                    let _ = write!(self.out, "{disc} ");
                    self.fmt_fn(&op.sig);
                }
                self.indent -= 1;
                self.pad();
                self.out.push_str("}\n");
            }
            ItemKind::Impl(imp) => {
                self.out.push_str("impl");
                self.fmt_generics(&imp.generics);
                self.out.push(' ');
                if let Some(tr) = &imp.trait_ref {
                    self.fmt_type(tr);
                    self.out.push_str(" for ");
                }
                self.fmt_type(&imp.target);
                self.out.push_str(" {\n");
                self.indent += 1;
                for sub in &imp.items {
                    self.fmt_item(sub);
                }
                self.indent -= 1;
                self.pad();
                self.out.push_str("}\n");
            }
            ItemKind::Test(t) => {
                let _ = write!(self.out, "test \"{}\" ", t.name);
                self.fmt_block(&t.body);
                self.out.push('\n');
            }
            _ => {
                let _ = writeln!(self.out, "// item");
            }
        }
    }

    fn fmt_attr(&mut self, a: &Attr) {
        let _ = write!(self.out, "@{}", a.path.display());
        if !a.args.is_empty() {
            self.out.push('(');
            for (i, arg) in a.args.iter().enumerate() {
                if i > 0 {
                    self.out.push_str(", ");
                }
                if let Some(n) = &arg.name {
                    let _ = write!(self.out, "{}: ", n.name);
                }
                self.fmt_expr(&arg.value);
            }
            self.out.push(')');
        }
    }

    fn fmt_import_tree(&mut self, tree: &ImportTree) {
        match tree {
            ImportTree::Path { path, alias, .. } => {
                self.out.push_str(&path.display());
                if let Some(a) = alias {
                    let _ = write!(self.out, " as {}", a.name);
                }
            }
            ImportTree::Group { prefix, items, .. } => {
                let _ = write!(self.out, "{}.{{", prefix.display());
                for (i, it) in items.iter().enumerate() {
                    if i > 0 {
                        self.out.push_str(", ");
                    }
                    self.fmt_import_tree(it);
                }
                self.out.push('}');
            }
        }
    }

    fn fmt_generics(&mut self, gs: &[GenericParam]) {
        if gs.is_empty() {
            return;
        }
        self.out.push('[');
        for (i, g) in gs.iter().enumerate() {
            if i > 0 {
                self.out.push_str(", ");
            }
            match &g.kind {
                GenericParamKind::Origin(id) => {
                    let _ = write!(self.out, "origin {}", id.name);
                }
                GenericParamKind::Effect(id) => {
                    let _ = write!(self.out, "effect {}", id.name);
                }
                GenericParamKind::Const { name, ty, .. } => {
                    let _ = write!(self.out, "const {}: ", name.name);
                    self.fmt_type(ty);
                }
                GenericParamKind::Type { name, .. } => self.out.push_str(&name.name),
            }
        }
        self.out.push(']');
    }

    fn fmt_fn(&mut self, f: &FnDecl) {
        if f.is_comptime {
            self.out.push_str("comptime ");
        }
        let _ = write!(self.out, "fn {}", f.name.name);
        self.fmt_generics(&f.generics);
        self.out.push('(');
        for (i, p) in f.params.iter().enumerate() {
            if i > 0 {
                self.out.push_str(", ");
            }
            match p.mode {
                ParamMode::Mut => self.out.push_str("mut "),
                ParamMode::Take => self.out.push_str("take "),
                ParamMode::Borrow => {}
            }
            self.out.push_str(&p.name.name);
            if let Some(proj) = &p.proj {
                self.out.push_str(".{");
                for (j, it) in proj.items.iter().enumerate() {
                    if j > 0 {
                        self.out.push_str(", ");
                    }
                    if it.mutable {
                        self.out.push_str("mut ");
                    }
                    let path: Vec<&str> = it.path.iter().map(|x| x.name.as_str()).collect();
                    self.out.push_str(&path.join("."));
                }
                self.out.push('}');
            }
            if let Some(ty) = &p.ty {
                self.out.push_str(": ");
                self.fmt_type(ty);
            }
        }
        self.out.push(')');
        if let Some(r) = &f.ret {
            self.out.push_str(" -> ");
            self.fmt_type(r);
        }
        if let Some(eff) = &f.effects {
            let names: Vec<String> = eff.items.iter().map(|e| e.path.display()).collect();
            let _ = write!(self.out, " with {}", names.join(" + "));
        }
        if let Some(th) = &f.throws {
            self.out.push_str(" throws ");
            self.fmt_type(th);
        }
        for req in &f.requires {
            self.out.push_str("\n");
            self.indent += 1;
            self.pad();
            self.out.push_str("requires ");
            self.fmt_expr(req);
            self.indent -= 1;
        }
        match &f.body {
            Some(FnBody::Block(b)) => {
                self.out.push(' ');
                self.fmt_block(b);
                self.out.push('\n');
            }
            Some(FnBody::Expr(e)) => {
                self.out.push_str(" = ");
                self.fmt_expr(e);
                self.out.push('\n');
            }
            None => self.out.push('\n'),
        }
    }

    fn fmt_struct(&mut self, s: &StructDecl) {
        match s.qual {
            ResourceQual::Copy => self.out.push_str("copy "),
            ResourceQual::Must => self.out.push_str("must "),
            ResourceQual::Affine => {}
        }
        let _ = write!(self.out, "struct {}", s.name.name);
        self.fmt_generics(&s.generics);
        match &s.body {
            StructBody::Named(fs) => {
                self.out.push_str(" {\n");
                self.indent += 1;
                for f in fs {
                    self.pad();
                    match f.vis {
                        Visibility::Pub => self.out.push_str("pub "),
                        Visibility::PubRead => self.out.push_str("pub(read) "),
                        Visibility::Private => {}
                    }
                    let _ = write!(self.out, "{}: ", f.name.name);
                    self.fmt_type(&f.ty);
                    if let Some(d) = &f.default {
                        self.out.push_str(" = ");
                        self.fmt_expr(d);
                    }
                    self.out.push('\n');
                }
                self.indent -= 1;
                self.pad();
                self.out.push_str("}\n");
            }
            StructBody::Tuple(fs) => {
                self.out.push('(');
                for (i, f) in fs.iter().enumerate() {
                    if i > 0 {
                        self.out.push_str(", ");
                    }
                    self.fmt_type(&f.ty);
                }
                self.out.push_str(")\n");
            }
            StructBody::Unit => self.out.push('\n'),
        }
    }

    fn fmt_enum(&mut self, e: &EnumDecl) {
        match e.qual {
            ResourceQual::Copy => self.out.push_str("copy "),
            ResourceQual::Must => self.out.push_str("must "),
            ResourceQual::Affine => {}
        }
        let _ = write!(self.out, "enum {}", e.name.name);
        self.fmt_generics(&e.generics);
        self.out.push_str(" {\n");
        self.indent += 1;
        for v in &e.variants {
            self.pad();
            self.out.push_str(&v.name.name);
            match &v.body {
                StructBody::Unit => {}
                StructBody::Tuple(fs) => {
                    self.out.push('(');
                    for (i, f) in fs.iter().enumerate() {
                        if i > 0 {
                            self.out.push_str(", ");
                        }
                        self.fmt_type(&f.ty);
                    }
                    self.out.push(')');
                }
                StructBody::Named(fs) => {
                    self.out.push_str(" { ");
                    for (i, f) in fs.iter().enumerate() {
                        if i > 0 {
                            self.out.push_str(", ");
                        }
                        let _ = write!(self.out, "{}: ", f.name.name);
                        self.fmt_type(&f.ty);
                    }
                    self.out.push_str(" }");
                }
            }
            self.out.push('\n');
        }
        self.indent -= 1;
        self.pad();
        self.out.push_str("}\n");
    }

    fn fmt_type(&mut self, t: &TypeExpr) {
        match &t.kind {
            TypeKind::Unit => self.out.push_str("()"),
            TypeKind::Never => self.out.push_str("never"),
            TypeKind::SelfType => self.out.push_str("Self"),
            TypeKind::Infer => self.out.push('_'),
            TypeKind::Slice(e) => {
                self.out.push('[');
                self.fmt_type(e);
                self.out.push(']');
            }
            TypeKind::Array { elem, len } => {
                self.out.push('[');
                self.fmt_type(elem);
                self.out.push_str("; ");
                self.fmt_expr(len);
                self.out.push(']');
            }
            TypeKind::Ref { mutable, inner } => {
                self.out.push_str(if *mutable { "ref mut " } else { "ref " });
                self.fmt_type(inner);
            }
            TypeKind::Path { path, args } => {
                self.out.push_str(&path.display());
                if !args.is_empty() {
                    self.out.push('[');
                    for (i, a) in args.iter().enumerate() {
                        if i > 0 {
                            self.out.push_str(", ");
                        }
                        match a {
                            GenericArg::Type(ty) => self.fmt_type(ty),
                            GenericArg::Provenance(p) => {
                                let ns: Vec<&str> = p.items.iter().map(|x| x.name.as_str()).collect();
                                let _ = write!(self.out, "of({})", ns.join(", "));
                            }
                            GenericArg::Expr(e) => self.fmt_expr(e),
                        }
                    }
                    self.out.push(']');
                }
            }
            TypeKind::Union(ms) => {
                for (i, m) in ms.iter().enumerate() {
                    if i > 0 {
                        self.out.push_str(" | ");
                    }
                    self.fmt_type(m);
                }
            }
            TypeKind::Tuple(ts) => {
                self.out.push('(');
                for (i, x) in ts.iter().enumerate() {
                    if i > 0 {
                        self.out.push_str(", ");
                    }
                    self.fmt_type(x);
                }
                self.out.push(')');
            }
            _ => self.out.push_str("_"),
        }
        if let Some(p) = &t.provenance {
            let ns: Vec<&str> = p.items.iter().map(|x| x.name.as_str()).collect();
            let _ = write!(self.out, " of({})", ns.join(", "));
        }
    }

    fn fmt_block(&mut self, b: &Block) {
        self.out.push_str("{\n");
        self.indent += 1;
        for s in &b.stmts {
            self.pad();
            self.fmt_stmt(s);
            self.out.push('\n');
        }
        if let Some(tail) = &b.tail {
            self.pad();
            self.fmt_expr(tail);
            self.out.push('\n');
        }
        self.indent -= 1;
        self.pad();
        self.out.push('}');
    }

    fn fmt_stmt(&mut self, s: &Stmt) {
        match &s.kind {
            StmtKind::Let { pat, ty, init, .. } => {
                self.out.push_str("let ");
                self.fmt_pat(pat);
                if let Some(t) = ty {
                    self.out.push_str(": ");
                    self.fmt_type(t);
                }
                self.out.push_str(" = ");
                self.fmt_expr(init);
            }
            StmtKind::Var { pat, ty, init, .. } => {
                self.out.push_str("var ");
                self.fmt_pat(pat);
                if let Some(t) = ty {
                    self.out.push_str(": ");
                    self.fmt_type(t);
                }
                self.out.push_str(" = ");
                self.fmt_expr(init);
            }
            StmtKind::Use { mutable, pat, init, .. } => {
                self.out.push_str(if *mutable { "use mut " } else { "use " });
                self.fmt_pat(pat);
                self.out.push_str(" = ");
                self.fmt_expr(init);
            }
            StmtKind::Defer(e) => {
                self.out.push_str("defer ");
                self.fmt_expr(e);
            }
            StmtKind::ErrDefer(e) => {
                self.out.push_str("errdefer ");
                self.fmt_expr(e);
            }
            StmtKind::Check { cond, else_expr } => {
                self.out.push_str("check ");
                self.fmt_expr(cond);
                self.out.push_str(" else ");
                self.fmt_expr(else_expr);
            }
            StmtKind::Assert { cond, .. } => {
                self.out.push_str("assert ");
                self.fmt_expr(cond);
            }
            StmtKind::Expr(e) => self.fmt_expr(e),
            StmtKind::Item(it) => self.fmt_item(it),
        }
    }

    fn fmt_pat(&mut self, p: &Pattern) {
        match &p.kind {
            PatternKind::Wildcard => self.out.push('_'),
            PatternKind::Rest => self.out.push_str(".."),
            PatternKind::Ident { name, .. } => self.out.push_str(&name.name),
            PatternKind::Tuple(ps) => {
                self.out.push('(');
                for (i, x) in ps.iter().enumerate() {
                    if i > 0 {
                        self.out.push_str(", ");
                    }
                    self.fmt_pat(x);
                }
                self.out.push(')');
            }
            _ => self.out.push('_'),
        }
    }

    fn fmt_expr(&mut self, e: &Expr) {
        match &e.kind {
            ExprKind::Literal(l) => match l {
                Literal::Int(v, s) => {
                    let _ = write!(self.out, "{v}{}", s.as_deref().unwrap_or(""));
                }
                Literal::Float(v, s) => {
                    let _ = write!(self.out, "{v}{}", s.as_deref().unwrap_or(""));
                }
                Literal::Bool(b) => self.out.push_str(if *b { "true" } else { "false" }),
                Literal::Char(c) => {
                    let _ = write!(self.out, "'{c}'");
                }
                Literal::Byte(b) => {
                    let _ = write!(self.out, "b'{}'", *b as char);
                }
                Literal::Str(s) => {
                    let _ = write!(self.out, "\"{}\"", crate::diag::json_escape(s));
                }
                Literal::CStr(s) => {
                    let _ = write!(self.out, "c\"{}\"", crate::diag::json_escape(s));
                }
                Literal::ByteStr(bs) => {
                    let _ = write!(self.out, "b\"{}\"", String::from_utf8_lossy(bs));
                }
            },
            ExprKind::Path { path, .. } => self.out.push_str(&path.display()),
            ExprKind::SelfVal => self.out.push_str("self"),
            ExprKind::Unit => self.out.push_str("()"),
            ExprKind::Binary { op, lhs, rhs } => {
                self.fmt_expr(lhs);
                let sym = match op {
                    BinaryOp::Add => "+",
                    BinaryOp::Sub => "-",
                    BinaryOp::Mul => "*",
                    BinaryOp::Div => "/",
                    BinaryOp::Rem => "%",
                    BinaryOp::Eq => "==",
                    BinaryOp::Ne => "!=",
                    BinaryOp::Lt => "<",
                    BinaryOp::Le => "<=",
                    BinaryOp::Gt => ">",
                    BinaryOp::Ge => ">=",
                    BinaryOp::And => "&&",
                    BinaryOp::Or => "||",
                    BinaryOp::Coalesce => "??",
                    BinaryOp::BitAnd => "&",
                    BinaryOp::BitOr => "|",
                    BinaryOp::BitXor => "^",
                    BinaryOp::Shl => "<<",
                    BinaryOp::Shr => ">>",
                };
                let _ = write!(self.out, " {sym} ");
                self.fmt_expr(rhs);
            }
            ExprKind::Assign { op, target, value } => {
                self.fmt_expr(target);
                let sym = match op {
                    AssignOp::Assign => "=",
                    AssignOp::AddAssign => "+=",
                    AssignOp::SubAssign => "-=",
                    AssignOp::MulAssign => "*=",
                    AssignOp::DivAssign => "/=",
                    _ => "=",
                };
                let _ = write!(self.out, " {sym} ");
                self.fmt_expr(value);
            }
            ExprKind::Call { callee, args, .. } => {
                self.fmt_expr(callee);
                self.out.push('(');
                for (i, a) in args.iter().enumerate() {
                    if i > 0 {
                        self.out.push_str(", ");
                    }
                    if a.mode == ParamMode::Mut {
                        self.out.push_str("mut ");
                    } else if a.mode == ParamMode::Take {
                        self.out.push_str("take ");
                    }
                    self.fmt_expr(&a.value);
                }
                self.out.push(')');
            }
            ExprKind::MethodCall {
                receiver,
                method,
                args,
                ..
            } => {
                self.fmt_expr(receiver);
                let _ = write!(self.out, ".{}(", method.name);
                for (i, a) in args.iter().enumerate() {
                    if i > 0 {
                        self.out.push_str(", ");
                    }
                    self.fmt_expr(&a.value);
                }
                self.out.push(')');
            }
            ExprKind::Field { base, field } => {
                self.fmt_expr(base);
                let _ = write!(self.out, ".{}", field.name);
            }
            ExprKind::Index { base, index } => {
                self.fmt_expr(base);
                self.out.push('[');
                self.fmt_expr(index);
                self.out.push(']');
            }
            ExprKind::TryOp(inner) => {
                self.fmt_expr(inner);
                self.out.push('?');
            }
            ExprKind::Return(v) => {
                self.out.push_str("return");
                if let Some(e) = v {
                    self.out.push(' ');
                    self.fmt_expr(e);
                }
            }
            ExprKind::Become(c) => {
                self.out.push_str("become ");
                self.fmt_expr(c);
            }
            ExprKind::Throw(e) => {
                self.out.push_str("throw ");
                self.fmt_expr(e);
            }
            ExprKind::Block(b) => self.fmt_block(b),
            ExprKind::If {
                cond,
                then_block,
                else_branch,
            } => {
                self.out.push_str("if ");
                self.fmt_expr(cond);
                self.out.push(' ');
                self.fmt_block(then_block);
                if let Some(eb) = else_branch {
                    self.out.push_str(" else ");
                    self.fmt_expr(eb);
                }
            }
            ExprKind::Tuple(xs) => {
                self.out.push('(');
                for (i, x) in xs.iter().enumerate() {
                    if i > 0 {
                        self.out.push_str(", ");
                    }
                    self.fmt_expr(x);
                }
                self.out.push(')');
            }
            ExprKind::Array(xs) => {
                self.out.push('[');
                for (i, x) in xs.iter().enumerate() {
                    if i > 0 {
                        self.out.push_str(", ");
                    }
                    self.fmt_expr(x);
                }
                self.out.push(']');
            }
            ExprKind::Try { body, catch_arms } => {
                self.out.push_str("try ");
                self.fmt_expr(body);
                if let Some(arms) = catch_arms {
                    self.out.push_str(" catch {\n");
                    self.indent += 1;
                    for arm in arms {
                        self.pad();
                        self.fmt_pat(&arm.pat);
                        self.out.push_str(" => ");
                        self.fmt_expr(&arm.body);
                        self.out.push('\n');
                    }
                    self.indent -= 1;
                    self.pad();
                    self.out.push('}');
                }
            }
            ExprKind::Unary { op, expr } => {
                match op {
                    UnaryOp::Neg => self.out.push('-'),
                    UnaryOp::Not => self.out.push('!'),
                    UnaryOp::BitNot => self.out.push('~'),
                    UnaryOp::Take => self.out.push_str("take "),
                    UnaryOp::Mut => self.out.push_str("mut "),
                }
                self.fmt_expr(expr);
            }
            ExprKind::View { kind, nodes } => {
                self.out.push_str(match kind {
                    ViewKind::Html => "html {\n",
                    ViewKind::Ui => "ui {\n",
                });
                self.indent += 1;
                self.fmt_view_nodes(nodes);
                self.indent -= 1;
                self.pad();
                self.out.push('}');
            }
            _ => self.out.push_str("()"),
        }
    }

    fn fmt_view_nodes(&mut self, nodes: &[ViewNode]) {
        for n in nodes {
            self.pad();
            self.fmt_view_node(n);
            self.out.push('\n');
        }
    }

    fn fmt_view_node(&mut self, n: &ViewNode) {
        match n {
            ViewNode::Element(el) => {
                if el.is_island {
                    self.out.push_str("island");
                } else if el.tag != "div" || (el.id.is_none() && el.classes.is_empty()) {
                    self.out.push_str(&el.tag);
                }
                if let Some(id) = &el.id {
                    self.out.push('#');
                    self.out.push_str(id);
                }
                for c in &el.classes {
                    self.out.push('.');
                    self.out.push_str(c);
                }
                if !el.attrs.is_empty() {
                    self.out.push('(');
                    for (i, a) in el.attrs.iter().enumerate() {
                        if i > 0 {
                            self.out.push_str(", ");
                        }
                        self.out.push_str(&a.name);
                        if let ViewAttrValue::Expr(e) = &a.value {
                            self.out.push_str(": ");
                            self.fmt_expr(e);
                        }
                    }
                    self.out.push(')');
                }
                if !el.children.is_empty() {
                    if el.children.len() == 1
                        && matches!(el.children[0], ViewNode::Text(_) | ViewNode::Expr(_))
                    {
                        self.out.push_str(" { ");
                        self.fmt_view_node(&el.children[0]);
                        self.out.push_str(" }");
                    } else {
                        self.out.push_str(" {\n");
                        self.indent += 1;
                        self.fmt_view_nodes(&el.children);
                        self.indent -= 1;
                        self.pad();
                        self.out.push('}');
                    }
                }
            }
            ViewNode::Text(e) => self.fmt_expr(e),
            ViewNode::Expr(e) => {
                self.out.push('{');
                self.fmt_expr(e);
                self.out.push('}');
            }
            ViewNode::Raw(e) => {
                self.out.push_str("@raw(");
                self.fmt_expr(e);
                self.out.push(')');
            }
            ViewNode::CodeGrace(e) => {
                self.out.push_str("@code(");
                self.fmt_expr(e);
                self.out.push(')');
            }
            ViewNode::Component(e) => {
                self.out.push('@');
                self.fmt_expr(e);
            }
            ViewNode::If {
                cond,
                then_nodes,
                else_nodes,
                ..
            } => {
                self.out.push_str("if ");
                self.fmt_expr(cond);
                self.out.push_str(" {\n");
                self.indent += 1;
                self.fmt_view_nodes(then_nodes);
                self.indent -= 1;
                self.pad();
                self.out.push('}');
                if !else_nodes.is_empty() {
                    self.out.push_str(" else {\n");
                    self.indent += 1;
                    self.fmt_view_nodes(else_nodes);
                    self.indent -= 1;
                    self.pad();
                    self.out.push('}');
                }
            }
            ViewNode::For { pat, iter, body, .. } => {
                self.out.push_str("for ");
                self.fmt_pat(pat);
                self.out.push_str(" in ");
                self.fmt_expr(iter);
                self.out.push_str(" {\n");
                self.indent += 1;
                self.fmt_view_nodes(body);
                self.indent -= 1;
                self.pad();
                self.out.push('}');
            }
            ViewNode::Stmt(s) => self.fmt_stmt(s),
        }
    }
}
