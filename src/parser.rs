//! Complete recursive-descent + Pratt parser for Grace (GRACE.md §3 & §4).

use crate::ast::*;
use crate::diag::DiagBag;
use crate::lexer::Lexer;
use crate::span::{FileId, Span};
use crate::token::{StrPiece, Token, TokenKind};

pub struct Parser<'a> {
    file: FileId,
    tokens: Vec<Token>,
    pos: usize,
    /// When true (inside `if`, `while`, `for`, `match` headers), bare `{` opens the header body
    /// rather than a struct literal or trailing closure.
    no_struct_or_trailing_brace: bool,
    diags: &'a mut DiagBag,
}

impl<'a> Parser<'a> {
    pub fn parse_str(file: FileId, src: &str, diags: &'a mut DiagBag) -> SourceFile {
        let tokens = Lexer::new(file, src, diags).lex_all();
        let mut p = Self::new(file, tokens, diags);
        p.parse_source_file()
    }

    pub fn new(file: FileId, tokens: Vec<Token>, diags: &'a mut DiagBag) -> Self {
        Self {
            file,
            tokens,
            pos: 0,
            no_struct_or_trailing_brace: false,
            diags,
        }
    }

    pub fn parse_single_expr(file: FileId, src: &str, offset: usize, diags: &'a mut DiagBag) -> Expr {
        let tokens = Lexer::with_offset(file, src, offset, diags).lex_all();
        let mut p = Self::new(file, tokens, diags);
        p.parse_expr()
    }

    // ---------- Token cursor utilities ----------

    #[inline]
    fn cur(&self) -> &Token {
        self.tokens.get(self.pos).unwrap_or_else(|| self.tokens.last().unwrap())
    }

    #[inline]
    fn peek_kind(&self) -> &TokenKind {
        &self.cur().kind
    }

    #[inline]
    fn peek_n(&self, n: usize) -> &Token {
        self.tokens
            .get(self.pos + n)
            .unwrap_or_else(|| self.tokens.last().unwrap())
    }

    #[inline]
    fn prev_span(&self) -> Span {
        if self.pos > 0 {
            self.tokens[self.pos - 1].span
        } else {
            self.cur().span
        }
    }

    #[inline]
    fn at_eof(&self) -> bool {
        matches!(self.peek_kind(), TokenKind::Eof)
    }

    #[inline]
    fn at(&self, kind: &TokenKind) -> bool {
        self.peek_kind() == kind
    }

    #[inline]
    fn at_contextual(&self, kw: &str) -> bool {
        matches!(self.peek_kind(), TokenKind::Ident(s) if s == kw)
    }

    fn bump(&mut self) -> Token {
        let tok = self.cur().clone();
        if self.pos + 1 < self.tokens.len() {
            self.pos += 1;
        }
        tok
    }

    fn eat(&mut self, kind: &TokenKind) -> bool {
        if self.at(kind) {
            self.bump();
            true
        } else {
            false
        }
    }

    fn eat_contextual(&mut self, kw: &str) -> bool {
        if self.at_contextual(kw) {
            self.bump();
            true
        } else {
            false
        }
    }

    fn expect(&mut self, kind: &TokenKind, expected_desc: &str) -> Span {
        if self.at(kind) {
            self.bump().span
        } else {
            let span = self.cur().span;
            self.diags.error(
                "syntax_error",
                format!("expected {expected_desc}, found `{:?}`", self.peek_kind()),
                span,
            );
            span
        }
    }

    fn eat_semi(&mut self) {
        while self.eat(&TokenKind::Semi) {}
    }

    /// True if a newline between the previous token and the current token terminates a statement.
    fn newline_terminates(&self) -> bool {
        if self.at_eof() || !self.cur().newline_before {
            return false;
        }
        if self.cur().kind.continues_from_newline() {
            return false;
        }
        if self.pos > 0 && self.tokens[self.pos - 1].kind.suppresses_trailing_newline() {
            return false;
        }
        true
    }

    fn skip_doc_comments(&mut self) -> Vec<String> {
        let mut docs = Vec::new();
        while let TokenKind::DocComment(text) = self.peek_kind().clone() {
            self.bump();
            docs.push(text);
        }
        docs
    }

    fn parse_ident(&mut self) -> Ident {
        let tok = self.cur().clone();
        match tok.kind {
            TokenKind::Ident(name) => {
                self.bump();
                Ident {
                    name,
                    span: tok.span,
                }
            }
            // Allow contextual/field names after `.` or in certain slots when recovered
            _ => {
                self.diags.error(
                    "expected_ident",
                    format!("expected identifier, found `{:?}`", tok.kind),
                    tok.span,
                );
                Ident {
                    name: "<error>".to_string(),
                    span: tok.span,
                }
            }
        }
    }

    fn parse_member_ident(&mut self) -> Ident {
        let tok = self.cur().clone();
        match tok.kind {
            TokenKind::Ident(name) => {
                self.bump();
                Ident {
                    name,
                    span: tok.span,
                }
            }
            TokenKind::KwCopy => {
                self.bump();
                Ident::new("copy", tok.span)
            }
            TokenKind::KwType => {
                self.bump();
                Ident::new("type", tok.span)
            }
            TokenKind::KwTest => {
                self.bump();
                Ident::new("test", tok.span)
            }
            TokenKind::KwIn => {
                self.bump();
                Ident::new("in", tok.span)
            }
            TokenKind::KwMatch => {
                self.bump();
                Ident::new("match", tok.span)
            }
            _ => self.parse_ident(),
        }
    }

    fn parse_path(&mut self) -> Path {
        let first = self.parse_ident();
        let mut span = first.span;
        let mut segments = vec![first];
        while self.at(&TokenKind::Dot) {
            // Do not consume `.{` (import group or field projection) or `..`
            if matches!(self.peek_n(1).kind, TokenKind::LBrace | TokenKind::LParen) {
                break;
            }
            if matches!(
                self.peek_n(1).kind,
                TokenKind::Ident(_) | TokenKind::KwTest | TokenKind::KwType
            ) {
                self.bump(); // `.`
                let seg = self.parse_member_ident();
                span = span.merge(seg.span);
                segments.push(seg);
            } else {
                break;
            }
        }
        Path { segments, span }
    }

    // ---------- Top-level source file & items ----------

    pub fn parse_source_file(&mut self) -> SourceFile {
        let start = self.cur().span;
        let mut module_docs = Vec::new();
        let mut inner_attrs = Vec::new();
        loop {
            match self.peek_kind().clone() {
                TokenKind::ModuleDoc(text) => {
                    self.bump();
                    module_docs.push(text);
                }
                TokenKind::AtBang => {
                    inner_attrs.push(self.parse_attr(true));
                }
                _ => break,
            }
        }

        let mut items = Vec::new();
        while !self.at_eof() {
            if self.eat(&TokenKind::Semi) {
                continue;
            }
            let before = self.pos;
            if let Some(item) = self.parse_item() {
                items.push(item);
            }
            if self.pos == before && !self.at_eof() {
                let bad = self.bump();
                self.diags.error(
                    "unexpected_token",
                    format!("unexpected token `{:?}` at top level", bad.kind),
                    bad.span,
                );
            }
        }
        let end = self.prev_span();
        SourceFile {
            module_docs,
            inner_attrs,
            items,
            span: start.merge(end),
        }
    }

    fn parse_attrs(&mut self) -> Vec<Attr> {
        let mut attrs = Vec::new();
        while self.at(&TokenKind::At) {
            attrs.push(self.parse_attr(false));
        }
        attrs
    }

    fn parse_attr(&mut self, inner: bool) -> Attr {
        let start = self.bump().span; // `@` or `@!`
        let _ = inner;
        let path = self.parse_path();
        let mut args = Vec::new();
        let mut end = path.span;
        if self.eat(&TokenKind::LParen) {
            while !self.at(&TokenKind::RParen) && !self.at_eof() {
                let a_start = self.cur().span;
                let (name, value) = if matches!(self.peek_kind(), TokenKind::Ident(_))
                    && self.peek_n(1).kind == TokenKind::Colon
                {
                    let id = self.parse_ident();
                    self.bump(); // `:`
                    let val = self.parse_expr();
                    (Some(id), val)
                } else {
                    (None, self.parse_expr())
                };
                let a_span = a_start.merge(value.span);
                args.push(AttrArg {
                    name,
                    value,
                    span: a_span,
                });
                if !self.eat(&TokenKind::Comma) {
                    break;
                }
            }
            end = self.expect(&TokenKind::RParen, "`)`");
        }
        Attr {
            path,
            args,
            span: start.merge(end),
        }
    }

    fn parse_visibility(&mut self) -> Visibility {
        if self.eat(&TokenKind::KwPub) {
            if self.at(&TokenKind::LParen) && matches!(self.peek_n(1).kind, TokenKind::Ident(ref s) if s == "read") {
                self.bump(); // `(`
                self.bump(); // `read`
                self.expect(&TokenKind::RParen, "`)`");
                Visibility::PubRead
            } else {
                Visibility::Pub
            }
        } else {
            Visibility::Private
        }
    }

    fn is_item_start(&self) -> bool {
        let mut i = 0usize;
        while matches!(self.peek_n(i).kind, TokenKind::DocComment(_) | TokenKind::At) {
            if self.peek_n(i).kind == TokenKind::At {
                i += 1;
                while matches!(self.peek_n(i).kind, TokenKind::Ident(_) | TokenKind::Dot) {
                    i += 1;
                }
                if self.peek_n(i).kind == TokenKind::LParen {
                    let mut depth = 1usize;
                    i += 1;
                    while depth > 0 && self.peek_n(i).kind != TokenKind::Eof {
                        match self.peek_n(i).kind {
                            TokenKind::LParen => depth += 1,
                            TokenKind::RParen => depth -= 1,
                            _ => {}
                        }
                        i += 1;
                    }
                }
            } else {
                i += 1;
            }
        }
        if self.peek_n(i).kind == TokenKind::KwPub {
            return true;
        }
        match &self.peek_n(i).kind {
            TokenKind::KwFn
            | TokenKind::KwStruct
            | TokenKind::KwEnum
            | TokenKind::KwUnion
            | TokenKind::KwType
            | TokenKind::KwTrait
            | TokenKind::KwImpl
            | TokenKind::KwEffect
            | TokenKind::KwHandler
            | TokenKind::KwConst
            | TokenKind::KwExtern
            | TokenKind::KwTest
            | TokenKind::KwCopy
            | TokenKind::KwMust => true,
            TokenKind::KwComptime => self.peek_n(i + 1).kind == TokenKind::KwFn,
            TokenKind::KwUse => {
                // Top-level import vs block `use x = expr`
                let mut j = i + 1;
                if self.peek_n(j).kind == TokenKind::KwMut {
                    return false;
                }
                while matches!(self.peek_n(j).kind, TokenKind::Ident(_) | TokenKind::Dot) {
                    j += 1;
                }
                !matches!(self.peek_n(j).kind, TokenKind::Eq | TokenKind::Colon)
            }
            TokenKind::Ident(s) if s == "static" || s == "bench" => true,
            _ => false,
        }
    }

    pub fn parse_item(&mut self) -> Option<Item> {
        let docs = self.skip_doc_comments();
        let attrs = self.parse_attrs();
        let start = self.cur().span;

        if self.at(&TokenKind::KwUse) {
            let tree = self.parse_import_decl();
            let span = start.merge(self.prev_span());
            return Some(Item {
                docs,
                attrs,
                vis: Visibility::Private,
                kind: ItemKind::Import(tree),
                span,
            });
        }

        if self.at(&TokenKind::KwImpl) {
            let imp = self.parse_impl_decl();
            let span = start.merge(imp.span);
            return Some(Item {
                docs,
                attrs,
                vis: Visibility::Private,
                kind: ItemKind::Impl(imp),
                span,
            });
        }

        if self.at(&TokenKind::KwTest) {
            let t = self.parse_test_decl();
            let span = start.merge(t.span);
            return Some(Item {
                docs,
                attrs,
                vis: Visibility::Private,
                kind: ItemKind::Test(t),
                span,
            });
        }

        if self.at_contextual("bench") {
            let b = self.parse_bench_decl();
            let span = start.merge(b.span);
            return Some(Item {
                docs,
                attrs,
                vis: Visibility::Private,
                kind: ItemKind::Bench(b),
                span,
            });
        }

        let vis = self.parse_visibility();

        let kind = match self.peek_kind() {
            TokenKind::KwFn | TokenKind::KwComptime => ItemKind::Fn(self.parse_fn_decl()),
            TokenKind::KwCopy | TokenKind::KwMust => {
                let qual = if self.eat(&TokenKind::KwCopy) {
                    ResourceQual::Copy
                } else {
                    self.bump();
                    ResourceQual::Must
                };
                match self.peek_kind() {
                    TokenKind::KwStruct => ItemKind::Struct(self.parse_struct_decl(qual)),
                    TokenKind::KwEnum => ItemKind::Enum(self.parse_enum_decl(qual)),
                    TokenKind::KwUnion if qual == ResourceQual::Copy => {
                        ItemKind::Union(self.parse_union_decl(true))
                    }
                    _ => {
                        self.diags.error(
                            "syntax_error",
                            "expected `struct`, `enum`, or `union` after resource qualifier",
                            self.cur().span,
                        );
                        return None;
                    }
                }
            }
            TokenKind::KwStruct => ItemKind::Struct(self.parse_struct_decl(ResourceQual::Affine)),
            TokenKind::KwEnum => ItemKind::Enum(self.parse_enum_decl(ResourceQual::Affine)),
            TokenKind::KwUnion => ItemKind::Union(self.parse_union_decl(false)),
            TokenKind::KwType => ItemKind::TypeAlias(self.parse_type_alias_decl()),
            TokenKind::KwTrait => ItemKind::Trait(self.parse_trait_decl()),
            TokenKind::KwEffect => ItemKind::Effect(self.parse_effect_decl()),
            TokenKind::KwHandler => ItemKind::Handler(self.parse_handler_decl()),
            TokenKind::KwConst => ItemKind::Const(self.parse_const_decl()),
            TokenKind::Ident(s) if s == "static" => ItemKind::Static(self.parse_static_decl()),
            TokenKind::KwExtern => ItemKind::Extern(self.parse_extern_decl()),
            _ => {
                self.diags.error(
                    "syntax_error",
                    format!("expected item declaration, found `{:?}`", self.peek_kind()),
                    self.cur().span,
                );
                return None;
            }
        };

        let span = start.merge(self.prev_span());
        Some(Item {
            docs,
            attrs,
            vis,
            kind,
            span,
        })
    }

    fn parse_import_decl(&mut self) -> ImportTree {
        self.expect(&TokenKind::KwUse, "`use`");
        let tree = self.parse_import_tree();
        self.eat_semi();
        tree
    }

    fn parse_import_tree(&mut self) -> ImportTree {
        let start = self.cur().span;
        let path = self.parse_path();
        if self.at(&TokenKind::Dot) && self.peek_n(1).kind == TokenKind::LBrace {
            self.bump(); // `.`
            self.bump(); // `{`
            let mut items = Vec::new();
            while !self.at(&TokenKind::RBrace) && !self.at_eof() {
                items.push(self.parse_import_tree());
                if !self.eat(&TokenKind::Comma) {
                    break;
                }
            }
            let end = self.expect(&TokenKind::RBrace, "`}`");
            ImportTree::Group {
                prefix: path,
                items,
                span: start.merge(end),
            }
        } else {
            let alias = if self.eat(&TokenKind::KwAs) {
                Some(self.parse_ident())
            } else {
                None
            };
            let end = alias.as_ref().map(|a| a.span).unwrap_or(path.span);
            ImportTree::Path {
                path,
                alias,
                span: start.merge(end),
            }
        }
    }

    // ---------- Generics, Params, Clauses ----------

    fn parse_generic_params(&mut self) -> Vec<GenericParam> {
        let mut params = Vec::new();
        if !self.eat(&TokenKind::LBracket) {
            return params;
        }
        while !self.at(&TokenKind::RBracket) && !self.at_eof() {
            let start = self.cur().span;
            let kind = if self.eat_contextual("origin") {
                GenericParamKind::Origin(self.parse_ident())
            } else if self.eat(&TokenKind::KwEffect) {
                GenericParamKind::Effect(self.parse_ident())
            } else if self.eat(&TokenKind::KwConst) {
                let name = self.parse_ident();
                self.expect(&TokenKind::Colon, "`:`");
                let ty = self.parse_type();
                let default = if self.eat(&TokenKind::Eq) {
                    Some(self.parse_expr())
                } else {
                    None
                };
                GenericParamKind::Const { name, ty, default }
            } else {
                let name = self.parse_ident();
                let bounds = if self.eat(&TokenKind::Colon) {
                    self.parse_type_bounds()
                } else {
                    Vec::new()
                };
                let default = if self.eat(&TokenKind::Eq) {
                    Some(self.parse_type())
                } else {
                    None
                };
                GenericParamKind::Type {
                    name,
                    bounds,
                    default,
                }
            };
            let span = start.merge(self.prev_span());
            params.push(GenericParam { kind, span });
            if !self.eat(&TokenKind::Comma) {
                break;
            }
        }
        self.expect(&TokenKind::RBracket, "`]`");
        params
    }

    fn parse_generic_args(&mut self) -> Vec<GenericArg> {
        let mut args = Vec::new();
        if !self.eat(&TokenKind::LBracket) {
            return args;
        }
        while !self.at(&TokenKind::RBracket) && !self.at_eof() {
            if self.at_contextual("of") && self.peek_n(1).kind == TokenKind::LParen {
                args.push(GenericArg::Provenance(self.parse_provenance_clause()));
            } else if matches!(
                self.peek_kind(),
                TokenKind::IntLit { .. } | TokenKind::KwTrue | TokenKind::KwFalse
            ) {
                args.push(GenericArg::Expr(self.parse_expr()));
            } else {
                args.push(GenericArg::Type(self.parse_type()));
            }
            if !self.eat(&TokenKind::Comma) {
                break;
            }
        }
        self.expect(&TokenKind::RBracket, "`]`");
        args
    }

    fn parse_field_proj(&mut self) -> Option<FieldProj> {
        if !(self.at(&TokenKind::Dot) && self.peek_n(1).kind == TokenKind::LBrace) {
            return None;
        }
        let start = self.bump().span; // `.`
        self.bump(); // `{`
        let mut items = Vec::new();
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            let i_start = self.cur().span;
            let mutable = self.eat(&TokenKind::KwMut);
            let mut path = vec![self.parse_ident()];
            while self.eat(&TokenKind::Dot) {
                path.push(self.parse_ident());
            }
            let i_span = i_start.merge(self.prev_span());
            items.push(FieldProjItem {
                mutable,
                path,
                span: i_span,
            });
            if !self.eat(&TokenKind::Comma) {
                break;
            }
        }
        let end = self.expect(&TokenKind::RBrace, "`}`");
        Some(FieldProj {
            items,
            span: start.merge(end),
        })
    }

    fn parse_param_list(&mut self) -> Vec<Param> {
        let mut params = Vec::new();
        self.expect(&TokenKind::LParen, "`(`");
        while !self.at(&TokenKind::RParen) && !self.at_eof() {
            let start = self.cur().span;
            let attrs = self.parse_attrs();
            let is_comptime = self.eat(&TokenKind::KwComptime);
            let mode = if self.eat(&TokenKind::KwMut) {
                ParamMode::Mut
            } else if self.eat(&TokenKind::KwTake) {
                ParamMode::Take
            } else {
                ParamMode::Borrow
            };

            if self.eat(&TokenKind::KwSelfLower) {
                let name = Ident::new("self", self.prev_span());
                let proj = self.parse_field_proj();
                let ty = if self.eat(&TokenKind::Colon) {
                    Some(self.parse_type())
                } else {
                    None
                };
                params.push(Param {
                    attrs,
                    is_comptime,
                    mode,
                    name,
                    is_self: true,
                    proj,
                    ty,
                    default: None,
                    span: start.merge(self.prev_span()),
                });
            } else {
                let name = self.parse_ident();
                let proj = self.parse_field_proj();
                let ty = if self.eat(&TokenKind::Colon) {
                    Some(self.parse_type())
                } else {
                    self.diags.error(
                        "missing_param_type",
                        format!("parameter `{}` requires a type annotation", name.name),
                        name.span,
                    );
                    None
                };
                let default = if self.eat(&TokenKind::Eq) {
                    Some(self.parse_expr())
                } else {
                    None
                };
                params.push(Param {
                    attrs,
                    is_comptime,
                    mode,
                    name,
                    is_self: false,
                    proj,
                    ty,
                    default,
                    span: start.merge(self.prev_span()),
                });
            }

            if !self.eat(&TokenKind::Comma) {
                break;
            }
        }
        self.expect(&TokenKind::RParen, "`)`");
        params
    }

    fn parse_effect_row(&mut self) -> EffectRow {
        let start = self.cur().span;
        if self.at(&TokenKind::LBrace) && self.peek_n(1).kind == TokenKind::RBrace {
            self.bump();
            let end = self.bump().span;
            return EffectRow {
                items: Vec::new(),
                span: start.merge(end),
            };
        }
        let mut items = Vec::new();
        loop {
            let i_start = self.cur().span;
            let path = self.parse_path();
            let args = if self.at(&TokenKind::LBracket) {
                self.parse_generic_args()
            } else {
                Vec::new()
            };
            let i_span = i_start.merge(self.prev_span());
            items.push(EffectItem {
                path,
                args,
                span: i_span,
            });
            if !self.eat(&TokenKind::Plus) {
                break;
            }
        }
        EffectRow {
            items,
            span: start.merge(self.prev_span()),
        }
    }

    fn parse_where_clause(&mut self) -> Vec<WherePred> {
        let mut preds = Vec::new();
        if !self.eat(&TokenKind::KwWhere) {
            return preds;
        }
        loop {
            let start = self.cur().span;
            // Distinguish `Type : Bounds` / `Type == Type` from refinement expr
            if matches!(self.peek_kind(), TokenKind::Ident(_))
                && matches!(self.peek_n(1).kind, TokenKind::Colon | TokenKind::EqEq)
            {
                let ty = self.parse_type();
                if self.eat(&TokenKind::Colon) {
                    let bounds = self.parse_type_bounds();
                    let span = start.merge(self.prev_span());
                    preds.push(WherePred::Bound { ty, bounds, span });
                } else {
                    self.expect(&TokenKind::EqEq, "`==`");
                    let rhs = self.parse_type();
                    let span = start.merge(rhs.span);
                    preds.push(WherePred::Eq {
                        lhs: ty,
                        rhs,
                        span,
                    });
                }
            } else {
                let saved = self.no_struct_or_trailing_brace;
                self.no_struct_or_trailing_brace = true;
                let expr = self.parse_expr();
                self.no_struct_or_trailing_brace = saved;
                preds.push(WherePred::Refinement(expr));
            }
            if !self.eat(&TokenKind::Comma) {
                break;
            }
            if self.at(&TokenKind::LBrace) || self.at(&TokenKind::Semi) || self.at_eof() {
                break;
            }
        }
        preds
    }

    fn parse_fn_decl(&mut self) -> FnDecl {
        let start = self.cur().span;
        let is_comptime = self.eat(&TokenKind::KwComptime);
        self.expect(&TokenKind::KwFn, "`fn`");
        let name = self.parse_ident();
        let generics = self.parse_generic_params();
        let params = self.parse_param_list();
        let ret = if self.eat(&TokenKind::Arrow) {
            Some(self.parse_type())
        } else {
            None
        };

        let mut effects = None;
        let mut throws = None;
        let mut where_preds = Vec::new();
        let mut requires = Vec::new();
        let mut ensures = Vec::new();

        loop {
            if self.eat(&TokenKind::KwWith) {
                effects = Some(self.parse_effect_row());
            } else if self.eat(&TokenKind::KwThrows) {
                throws = Some(self.parse_union_type());
            } else if self.at(&TokenKind::KwWhere) {
                where_preds.extend(self.parse_where_clause());
            } else if self.eat_contextual("requires") {
                let saved = self.no_struct_or_trailing_brace;
                self.no_struct_or_trailing_brace = true;
                requires.push(self.parse_expr());
                self.no_struct_or_trailing_brace = saved;
            } else if self.eat_contextual("ensures") {
                let e_start = self.prev_span();
                if self.at(&TokenKind::LBrace)
                    && matches!(self.peek_n(1).kind, TokenKind::Ident(_))
                    && self.peek_n(2).kind == TokenKind::FatArrow
                {
                    self.bump(); // `{`
                    let binder = self.parse_ident();
                    self.bump(); // `=>`
                    let cond = self.parse_expr();
                    let end = self.expect(&TokenKind::RBrace, "`}`");
                    ensures.push(EnsuresClause {
                        binder: Some(binder),
                        cond,
                        span: e_start.merge(end),
                    });
                } else {
                    let saved = self.no_struct_or_trailing_brace;
                    self.no_struct_or_trailing_brace = true;
                    let cond = self.parse_expr();
                    self.no_struct_or_trailing_brace = saved;
                    let end = cond.span;
                    ensures.push(EnsuresClause {
                        binder: None,
                        cond,
                        span: e_start.merge(end),
                    });
                }
            } else {
                break;
            }
        }

        let body = if self.at(&TokenKind::LBrace) {
            Some(FnBody::Block(self.parse_block()))
        } else if self.eat(&TokenKind::Eq) {
            let expr = self.parse_expr();
            self.eat_semi();
            Some(FnBody::Expr(expr))
        } else {
            self.eat_semi();
            None
        };

        FnDecl {
            is_comptime,
            name,
            generics,
            params,
            ret,
            effects,
            throws,
            where_preds,
            requires,
            ensures,
            body,
            span: start.merge(self.prev_span()),
        }
    }

    // ---------- Struct, Enum, Union, TypeAlias, Trait, Impl ----------

    fn parse_field_decls(&mut self) -> Vec<FieldDecl> {
        let mut fields = Vec::new();
        self.expect(&TokenKind::LBrace, "`{`");
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            let docs = self.skip_doc_comments();
            let attrs = self.parse_attrs();
            if self.at(&TokenKind::RBrace) {
                break;
            }
            let start = self.cur().span;
            let vis = self.parse_visibility();
            let name = self.parse_ident();
            self.expect(&TokenKind::Colon, "`:`");
            let ty = self.parse_type();
            let default = if self.eat(&TokenKind::Eq) {
                Some(self.parse_expr())
            } else {
                None
            };
            fields.push(FieldDecl {
                docs,
                attrs,
                vis,
                name,
                ty,
                default,
                span: start.merge(self.prev_span()),
            });
            self.eat(&TokenKind::Comma);
        }
        self.expect(&TokenKind::RBrace, "`}`");
        fields
    }

    fn parse_tuple_fields(&mut self) -> Vec<TupleField> {
        let mut fields = Vec::new();
        self.expect(&TokenKind::LParen, "`(`");
        while !self.at(&TokenKind::RParen) && !self.at_eof() {
            let start = self.cur().span;
            let attrs = self.parse_attrs();
            let vis = self.parse_visibility();
            let ty = self.parse_type();
            let default = if self.eat(&TokenKind::Eq) {
                Some(self.parse_expr())
            } else {
                None
            };
            fields.push(TupleField {
                attrs,
                vis,
                ty,
                default,
                span: start.merge(self.prev_span()),
            });
            if !self.eat(&TokenKind::Comma) {
                break;
            }
        }
        self.expect(&TokenKind::RParen, "`)`");
        fields
    }

    fn parse_struct_decl(&mut self, qual: ResourceQual) -> StructDecl {
        let start = self.cur().span;
        self.expect(&TokenKind::KwStruct, "`struct`");
        let name = self.parse_ident();
        let generics = self.parse_generic_params();
        let where_preds = self.parse_where_clause();
        let body = if self.at(&TokenKind::LBrace) {
            StructBody::Named(self.parse_field_decls())
        } else if self.at(&TokenKind::LParen) {
            let f = self.parse_tuple_fields();
            self.eat_semi();
            StructBody::Tuple(f)
        } else {
            self.eat_semi();
            StructBody::Unit
        };
        StructDecl {
            qual,
            name,
            generics,
            where_preds,
            body,
            span: start.merge(self.prev_span()),
        }
    }

    fn parse_enum_decl(&mut self, qual: ResourceQual) -> EnumDecl {
        let start = self.cur().span;
        self.expect(&TokenKind::KwEnum, "`enum`");
        let name = self.parse_ident();
        let generics = self.parse_generic_params();
        let where_preds = self.parse_where_clause();
        self.expect(&TokenKind::LBrace, "`{`");
        let mut variants = Vec::new();
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            let docs = self.skip_doc_comments();
            let attrs = self.parse_attrs();
            if self.at(&TokenKind::RBrace) {
                break;
            }
            let v_start = self.cur().span;
            let v_name = self.parse_ident();
            let body = if self.at(&TokenKind::LParen) && !self.cur().newline_before {
                StructBody::Tuple(self.parse_tuple_fields())
            } else if self.at(&TokenKind::LBrace) && !self.cur().newline_before {
                StructBody::Named(self.parse_field_decls())
            } else {
                StructBody::Unit
            };
            let discriminant = if self.eat(&TokenKind::Eq) {
                Some(self.parse_expr())
            } else {
                None
            };
            variants.push(EnumVariant {
                docs,
                attrs,
                name: v_name,
                body,
                discriminant,
                span: v_start.merge(self.prev_span()),
            });
            self.eat(&TokenKind::Comma);
        }
        self.expect(&TokenKind::RBrace, "`}`");
        EnumDecl {
            qual,
            name,
            generics,
            where_preds,
            variants,
            span: start.merge(self.prev_span()),
        }
    }

    fn parse_union_decl(&mut self, is_copy: bool) -> UnionDecl {
        let start = self.cur().span;
        self.expect(&TokenKind::KwUnion, "`union`");
        let name = self.parse_ident();
        let generics = self.parse_generic_params();
        let where_preds = self.parse_where_clause();
        let fields = self.parse_field_decls();
        UnionDecl {
            is_copy,
            name,
            generics,
            where_preds,
            fields,
            span: start.merge(self.prev_span()),
        }
    }

    fn parse_type_alias_decl(&mut self) -> TypeAliasDecl {
        let start = self.cur().span;
        self.expect(&TokenKind::KwType, "`type`");
        let name = self.parse_ident();
        let generics = self.parse_generic_params();
        self.expect(&TokenKind::Eq, "`=`");
        let target = self.parse_type();
        let refinement = if self.eat(&TokenKind::KwWhere) {
            Some(self.parse_expr())
        } else {
            None
        };
        self.eat_semi();
        TypeAliasDecl {
            name,
            generics,
            target,
            refinement,
            span: start.merge(self.prev_span()),
        }
    }

    fn parse_trait_decl(&mut self) -> TraitDecl {
        let start = self.cur().span;
        self.expect(&TokenKind::KwTrait, "`trait`");
        let name = self.parse_ident();
        let generics = self.parse_generic_params();
        let supertraits = if self.eat(&TokenKind::Colon) {
            self.parse_type_bounds()
        } else {
            Vec::new()
        };
        let where_preds = self.parse_where_clause();
        self.expect(&TokenKind::LBrace, "`{`");
        let mut items = Vec::new();
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            let _docs = self.skip_doc_comments();
            let _attrs = self.parse_attrs();
            if self.at(&TokenKind::RBrace) {
                break;
            }
            if self.at(&TokenKind::KwFn) || self.at(&TokenKind::KwComptime) {
                items.push(TraitItem::Fn(self.parse_fn_decl()));
            } else if self.eat(&TokenKind::KwType) {
                let ts = self.prev_span();
                let tname = self.parse_ident();
                let bounds = if self.eat(&TokenKind::Colon) {
                    self.parse_type_bounds()
                } else {
                    Vec::new()
                };
                let default = if self.eat(&TokenKind::Eq) {
                    Some(self.parse_type())
                } else {
                    None
                };
                self.eat_semi();
                items.push(TraitItem::AssocType {
                    name: tname,
                    bounds,
                    default,
                    span: ts.merge(self.prev_span()),
                });
            } else if self.eat(&TokenKind::KwConst) {
                let cs = self.prev_span();
                let cname = self.parse_ident();
                self.expect(&TokenKind::Colon, "`:`");
                let ty = self.parse_type();
                let default = if self.eat(&TokenKind::Eq) {
                    Some(self.parse_expr())
                } else {
                    None
                };
                self.eat_semi();
                items.push(TraitItem::AssocConst {
                    name: cname,
                    ty,
                    default,
                    span: cs.merge(self.prev_span()),
                });
            } else {
                let bad = self.bump();
                self.diags.error(
                    "syntax_error",
                    format!("unexpected token `{:?}` in trait body", bad.kind),
                    bad.span,
                );
            }
        }
        self.expect(&TokenKind::RBrace, "`}`");
        TraitDecl {
            name,
            generics,
            supertraits,
            where_preds,
            items,
            span: start.merge(self.prev_span()),
        }
    }

    fn parse_impl_decl(&mut self) -> ImplDecl {
        let start = self.cur().span;
        self.expect(&TokenKind::KwImpl, "`impl`");
        let generics = self.parse_generic_params();
        let first_ty = self.parse_type();
        let (trait_ref, target) = if self.eat(&TokenKind::KwFor) {
            (Some(first_ty), self.parse_type())
        } else {
            (None, first_ty)
        };
        let where_preds = self.parse_where_clause();
        self.expect(&TokenKind::LBrace, "`{`");
        let mut items = Vec::new();
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            if self.eat(&TokenKind::Semi) {
                continue;
            }
            let before = self.pos;
            if let Some(it) = self.parse_item() {
                items.push(it);
            }
            if self.pos == before {
                self.bump();
            }
        }
        self.expect(&TokenKind::RBrace, "`}`");
        ImplDecl {
            generics,
            trait_ref,
            target,
            where_preds,
            items,
            span: start.merge(self.prev_span()),
        }
    }

    // ---------- Effects, Handlers, Const, Static, Extern, Test, Bench ----------

    fn parse_op_discipline(&mut self) -> Option<OpDiscipline> {
        if self.eat_contextual("abort") {
            Some(OpDiscipline::Abort)
        } else if self.eat_contextual("sync") {
            Some(OpDiscipline::Sync)
        } else if self.eat_contextual("ctl") {
            Some(OpDiscipline::Ctl)
        } else {
            None
        }
    }

    fn parse_effect_decl(&mut self) -> EffectDecl {
        let start = self.cur().span;
        self.expect(&TokenKind::KwEffect, "`effect`");
        let name = self.parse_ident();
        let generics = self.parse_generic_params();
        let where_preds = self.parse_where_clause();
        self.expect(&TokenKind::LBrace, "`{`");
        let mut ops = Vec::new();
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            let docs = self.skip_doc_comments();
            let attrs = self.parse_attrs();
            if self.at(&TokenKind::RBrace) {
                break;
            }
            let op_start = self.cur().span;
            let discipline = self.parse_op_discipline().unwrap_or_else(|| {
                self.diags.error(
                    "missing_effect_discipline",
                    "effect operation must declare `abort`, `sync`, or `ctl`",
                    self.cur().span,
                );
                OpDiscipline::Sync
            });
            let sig = self.parse_fn_decl();
            ops.push(EffectOp {
                docs,
                attrs,
                discipline,
                span: op_start.merge(sig.span),
                sig,
            });
        }
        self.expect(&TokenKind::RBrace, "`}`");
        EffectDecl {
            name,
            generics,
            where_preds,
            ops,
            span: start.merge(self.prev_span()),
        }
    }

    fn parse_handler_arm(&mut self) -> HandlerArm {
        let start = self.cur().span;
        if self.eat(&TokenKind::KwReturn) {
            let binder = self.parse_ident();
            let pat = Pattern {
                kind: PatternKind::Ident {
                    mode: ParamMode::Borrow,
                    name: binder.clone(),
                    subpat: None,
                },
                span: binder.span,
            };
            self.expect(&TokenKind::FatArrow, "`=>`");
            let body = self.parse_expr();
            self.eat_semi();
            return HandlerArm {
                discipline: None,
                name: Ident::new("return", start),
                params: vec![pat],
                typed_params: Vec::new(),
                span: start.merge(body.span),
                body,
            };
        }

        let discipline = self.parse_op_discipline().or(Some(OpDiscipline::Sync));
        if self.eat(&TokenKind::KwFn) {
            let name = self.parse_ident();
            let typed_params = self.parse_param_list();
            if self.eat(&TokenKind::Arrow) {
                let _ = self.parse_type();
            }
            let blk = self.parse_block();
            let span = start.merge(blk.span);
            let params = typed_params
                .iter()
                .map(|p| Pattern {
                    kind: PatternKind::Ident {
                        mode: p.mode,
                        name: p.name.clone(),
                        subpat: None,
                    },
                    span: p.name.span,
                })
                .collect();
            HandlerArm {
                discipline,
                name,
                params,
                typed_params,
                body: Expr {
                    span: blk.span,
                    kind: ExprKind::Block(blk),
                },
                span,
            }
        } else {
            let name = self.parse_ident();
            let mut params = Vec::new();
            self.expect(&TokenKind::LParen, "`(`");
            while !self.at(&TokenKind::RParen) && !self.at_eof() {
                params.push(self.parse_pattern());
                if !self.eat(&TokenKind::Comma) {
                    break;
                }
            }
            self.expect(&TokenKind::RParen, "`)`");
            self.expect(&TokenKind::FatArrow, "`=>`");
            let body = self.parse_expr();
            self.eat_semi();
            HandlerArm {
                discipline,
                name,
                params,
                typed_params: Vec::new(),
                span: start.merge(body.span),
                body,
            }
        }
    }

    fn parse_handler_decl(&mut self) -> HandlerDecl {
        let start = self.cur().span;
        self.expect(&TokenKind::KwHandler, "`handler`");
        let path = self.parse_path();
        let generics = self.parse_generic_params();
        let params = if self.at(&TokenKind::LParen) {
            self.parse_param_list()
        } else {
            Vec::new()
        };
        self.expect(&TokenKind::KwFor, "`for`");
        let handles = self.parse_effect_row();
        let mut effects = None;
        let mut throws = None;
        loop {
            if self.eat(&TokenKind::KwWith) {
                effects = Some(self.parse_effect_row());
            } else if self.eat(&TokenKind::KwThrows) {
                throws = Some(self.parse_union_type());
            } else {
                break;
            }
        }
        self.expect(&TokenKind::LBrace, "`{`");
        let mut members = Vec::new();
        let mut forwards_rest = false;
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            if self.eat(&TokenKind::DotDot) {
                forwards_rest = true;
                self.eat_semi();
                break;
            }
            if matches!(
                self.peek_kind(),
                TokenKind::KwLet
                    | TokenKind::KwVar
                    | TokenKind::KwUse
                    | TokenKind::KwDefer
                    | TokenKind::KwErrdefer
            ) {
                members.push(HandlerMember::Stmt(self.parse_stmt()));
            } else {
                members.push(HandlerMember::Arm(self.parse_handler_arm()));
            }
        }
        self.expect(&TokenKind::RBrace, "`}`");
        HandlerDecl {
            path,
            generics,
            params,
            handles,
            effects,
            throws,
            members,
            forwards_rest,
            span: start.merge(self.prev_span()),
        }
    }

    fn parse_const_decl(&mut self) -> ConstDecl {
        let start = self.cur().span;
        self.expect(&TokenKind::KwConst, "`const`");
        let name = self.parse_ident();
        let ty = if self.eat(&TokenKind::Colon) {
            self.parse_type()
        } else {
            TypeExpr {
                kind: TypeKind::Infer,
                provenance: None,
                span: name.span,
            }
        };
        self.expect(&TokenKind::Eq, "`=`");
        let value = self.parse_expr();
        self.eat_semi();
        ConstDecl {
            name,
            ty,
            value,
            span: start.merge(self.prev_span()),
        }
    }

    fn parse_static_decl(&mut self) -> StaticDecl {
        let start = self.bump().span; // contextual `static`
        let name = self.parse_ident();
        self.expect(&TokenKind::Colon, "`:`");
        let ty = self.parse_type();
        self.expect(&TokenKind::Eq, "`=`");
        let value = self.parse_expr();
        self.eat_semi();
        StaticDecl {
            name,
            ty,
            value,
            span: start.merge(self.prev_span()),
        }
    }

    fn parse_extern_decl(&mut self) -> ExternDecl {
        let start = self.cur().span;
        self.expect(&TokenKind::KwExtern, "`extern`");
        let tier = if self.eat(&TokenKind::LParen) {
            let t = if self.eat_contextual("sandbox") {
                self.expect(&TokenKind::Colon, "`:`");
                let _ = self.parse_ident(); // `wasm`
                FfiTier::SandboxWasm
            } else if self.eat_contextual("trusted") {
                self.expect(&TokenKind::Colon, "`:`");
                let _ = self.parse_ident(); // `native`
                FfiTier::TrustedNative
            } else {
                self.diags.error(
                    "invalid_ffi_tier",
                    "expected `sandbox: wasm` or `trusted: native`",
                    self.cur().span,
                );
                FfiTier::SandboxWasm
            };
            self.expect(&TokenKind::RParen, "`)`");
            t
        } else {
            FfiTier::SandboxWasm
        };
        let name = self.parse_ident();
        self.expect(&TokenKind::LBrace, "`{`");
        let mut fns = Vec::new();
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            let attrs = self.parse_attrs();
            if self.at(&TokenKind::RBrace) {
                break;
            }
            let f_start = self.cur().span;
            self.expect(&TokenKind::KwFn, "`fn`");
            let fname = self.parse_ident();
            let params = self.parse_param_list();
            let ret = if self.eat(&TokenKind::Arrow) {
                Some(self.parse_type())
            } else {
                None
            };
            let throws = if self.eat(&TokenKind::KwThrows) {
                Some(self.parse_union_type())
            } else {
                None
            };
            let link_name = if self.eat(&TokenKind::Eq) {
                if let TokenKind::StrLit(s) = self.peek_kind().clone() {
                    self.bump();
                    Some(s)
                } else {
                    None
                }
            } else {
                None
            };
            self.eat_semi();
            fns.push(ExternFn {
                attrs,
                name: fname,
                params,
                ret,
                throws,
                link_name,
                span: f_start.merge(self.prev_span()),
            });
        }
        self.expect(&TokenKind::RBrace, "`}`");
        ExternDecl {
            tier,
            name,
            fns,
            span: start.merge(self.prev_span()),
        }
    }

    fn parse_test_decl(&mut self) -> TestDecl {
        let start = self.cur().span;
        self.expect(&TokenKind::KwTest, "`test`");
        let name = match self.peek_kind().clone() {
            TokenKind::StrLit(s) => {
                self.bump();
                s
            }
            _ => {
                self.diags.error(
                    "expected_test_name",
                    "expected string literal test name after `test`",
                    self.cur().span,
                );
                "<unnamed>".to_string()
            }
        };
        let params = if self.at(&TokenKind::LParen) {
            self.parse_param_list()
        } else {
            Vec::new()
        };
        let body = self.parse_block();
        TestDecl {
            name,
            params,
            span: start.merge(body.span),
            body,
        }
    }

    fn parse_bench_decl(&mut self) -> BenchDecl {
        let start = self.bump().span; // contextual `bench`
        let name = match self.peek_kind().clone() {
            TokenKind::StrLit(s) => {
                self.bump();
                s
            }
            _ => "<unnamed>".to_string(),
        };
        let params = if self.at(&TokenKind::LParen) {
            self.parse_param_list()
        } else {
            Vec::new()
        };
        let body = self.parse_block();
        BenchDecl {
            name,
            params,
            span: start.merge(body.span),
            body,
        }
    }

    // ---------- Types & Provenance ----------

    pub fn parse_type(&mut self) -> TypeExpr {
        let mut ty = self.parse_union_type();
        if self.at_contextual("of") && self.peek_n(1).kind == TokenKind::LParen {
            let prov = self.parse_provenance_clause();
            ty.span = ty.span.merge(prov.span);
            ty.provenance = Some(prov);
        }
        ty
    }

    fn parse_union_type(&mut self) -> TypeExpr {
        let first = self.parse_base_type();
        if !self.at(&TokenKind::Pipe) {
            return first;
        }
        let start = first.span;
        let mut members = vec![first];
        while self.eat(&TokenKind::Pipe) {
            members.push(self.parse_base_type());
        }
        let end = members.last().unwrap().span;
        TypeExpr {
            kind: TypeKind::Union(members),
            provenance: None,
            span: start.merge(end),
        }
    }

    fn parse_provenance_clause(&mut self) -> ProvenanceClause {
        let start = self.bump().span; // `of`
        self.expect(&TokenKind::LParen, "`(`");
        let mut items = Vec::new();
        while !self.at(&TokenKind::RParen) && !self.at_eof() {
            let id = if self.eat(&TokenKind::KwSelfLower) {
                Ident::new("self", self.prev_span())
            } else {
                self.parse_ident()
            };
            items.push(id);
            if !self.eat(&TokenKind::Comma) {
                break;
            }
        }
        let end = self.expect(&TokenKind::RParen, "`)`");
        ProvenanceClause {
            items,
            span: start.merge(end),
        }
    }

    fn parse_base_type(&mut self) -> TypeExpr {
        let start = self.cur().span;

        // Callable type: [own | ref] [mut | once] fn(...) -> R [with ...] [throws ...]
        if self.looks_like_callable_type() {
            return self.parse_callable_type();
        }

        // `ref [mut] BaseType`
        if self.eat_contextual("ref") {
            let mutable = self.eat(&TokenKind::KwMut);
            let inner = self.parse_base_type();
            let span = start.merge(inner.span);
            let mut ty = TypeExpr {
                kind: TypeKind::Ref {
                    mutable,
                    inner: Box::new(inner),
                },
                provenance: None,
                span,
            };
            if self.at_contextual("of") && self.peek_n(1).kind == TokenKind::LParen {
                let prov = self.parse_provenance_clause();
                ty.span = ty.span.merge(prov.span);
                ty.provenance = Some(prov);
            }
            return ty;
        }

        // `dyn Bounds`
        if self.eat(&TokenKind::KwDyn) {
            let bounds = self.parse_type_bounds();
            return TypeExpr {
                kind: TypeKind::Dyn(bounds),
                provenance: None,
                span: start.merge(self.prev_span()),
            };
        }

        // `never`
        if self.eat(&TokenKind::KwNever) {
            return TypeExpr {
                kind: TypeKind::Never,
                provenance: None,
                span: start,
            };
        }

        // `Self`
        if self.eat(&TokenKind::KwSelfUpper) {
            return TypeExpr {
                kind: TypeKind::SelfType,
                provenance: None,
                span: start,
            };
        }

        // Slice `[T]` or Array `[T; N]`
        if self.eat(&TokenKind::LBracket) {
            let elem = self.parse_type();
            let kind = if self.eat(&TokenKind::Semi) {
                let len = self.parse_expr();
                TypeKind::Array {
                    elem: Box::new(elem),
                    len: Box::new(len),
                }
            } else {
                TypeKind::Slice(Box::new(elem))
            };
            let end = self.expect(&TokenKind::RBracket, "`]`");
            let mut ty = TypeExpr {
                kind,
                provenance: None,
                span: start.merge(end),
            };
            if self.at_contextual("of") && self.peek_n(1).kind == TokenKind::LParen {
                let prov = self.parse_provenance_clause();
                ty.span = ty.span.merge(prov.span);
                ty.provenance = Some(prov);
            }
            return ty;
        }

        // Unit `()` or Tuple `(A, B)` or grouped `(T)`
        if self.eat(&TokenKind::LParen) {
            if self.eat(&TokenKind::RParen) {
                return TypeExpr {
                    kind: TypeKind::Unit,
                    provenance: None,
                    span: start.merge(self.prev_span()),
                };
            }
            let first = self.parse_type();
            if self.eat(&TokenKind::Comma) {
                let mut elems = vec![first];
                while !self.at(&TokenKind::RParen) && !self.at_eof() {
                    elems.push(self.parse_type());
                    if !self.eat(&TokenKind::Comma) {
                        break;
                    }
                }
                let end = self.expect(&TokenKind::RParen, "`)`");
                return TypeExpr {
                    kind: TypeKind::Tuple(elems),
                    provenance: None,
                    span: start.merge(end),
                };
            }
            let end = self.expect(&TokenKind::RParen, "`)`");
            let mut inner = first;
            inner.span = start.merge(end);
            return inner;
        }

        // Named path type `Path [ GenericArgs ]`
        let path = self.parse_path();
        let args = if self.at(&TokenKind::LBracket) {
            self.parse_generic_args()
        } else {
            Vec::new()
        };
        TypeExpr {
            kind: TypeKind::Path { path, args },
            provenance: None,
            span: start.merge(self.prev_span()),
        }
    }

    fn looks_like_callable_type(&self) -> bool {
        let mut i = 0usize;
        if matches!(self.peek_n(i).kind, TokenKind::Ident(ref s) if s == "own" || s == "ref") {
            i += 1;
        }
        if self.peek_n(i).kind == TokenKind::KwMut
            || matches!(self.peek_n(i).kind, TokenKind::Ident(ref s) if s == "once")
        {
            i += 1;
        }
        self.peek_n(i).kind == TokenKind::KwFn
    }

    fn parse_callable_type(&mut self) -> TypeExpr {
        let start = self.cur().span;
        let storage = if self.eat_contextual("own") {
            CallableStorage::Own
        } else if self.eat_contextual("ref") {
            CallableStorage::Ref
        } else {
            CallableStorage::Scoped
        };
        let kind = if self.eat(&TokenKind::KwMut) {
            CallableKind::Mut
        } else if self.eat_contextual("once") {
            CallableKind::Once
        } else {
            CallableKind::Shared
        };
        self.expect(&TokenKind::KwFn, "`fn`");
        self.expect(&TokenKind::LParen, "`(`");
        let mut params = Vec::new();
        while !self.at(&TokenKind::RParen) && !self.at_eof() {
            let mode = if self.eat(&TokenKind::KwMut) {
                ParamMode::Mut
            } else if self.eat(&TokenKind::KwTake) {
                ParamMode::Take
            } else {
                ParamMode::Borrow
            };
            let ty = self.parse_type();
            params.push(CallableParam { mode, ty });
            if !self.eat(&TokenKind::Comma) {
                break;
            }
        }
        self.expect(&TokenKind::RParen, "`)`");
        let ret = if self.eat(&TokenKind::Arrow) {
            Some(Box::new(self.parse_base_type()))
        } else {
            None
        };
        let effects = if self.eat(&TokenKind::KwWith) {
            Some(self.parse_effect_row())
        } else {
            None
        };
        let throws = if self.eat(&TokenKind::KwThrows) {
            Some(Box::new(self.parse_union_type()))
        } else {
            None
        };
        let provenance = if self.at_contextual("of") && self.peek_n(1).kind == TokenKind::LParen {
            Some(self.parse_provenance_clause())
        } else {
            None
        };
        TypeExpr {
            kind: TypeKind::Callable {
                storage,
                kind,
                params,
                ret,
                effects,
                throws,
            },
            provenance,
            span: start.merge(self.prev_span()),
        }
    }

    fn parse_type_bounds(&mut self) -> Vec<TypeBound> {
        let mut bounds = Vec::new();
        loop {
            let start = self.cur().span;
            if self.looks_like_callable_type() {
                bounds.push(TypeBound::Callable(self.parse_callable_type()));
            } else {
                let path = self.parse_path();
                let args = if self.at(&TokenKind::LBracket) {
                    self.parse_generic_args()
                } else {
                    Vec::new()
                };
                bounds.push(TypeBound::Trait {
                    path,
                    args,
                    span: start.merge(self.prev_span()),
                });
            }
            if !self.eat(&TokenKind::Plus) {
                break;
            }
        }
        bounds
    }

    // ---------- Patterns ----------

    pub fn parse_pattern(&mut self) -> Pattern {
        let first = self.parse_base_pattern();
        if !self.at(&TokenKind::Pipe) {
            return first;
        }
        let start = first.span;
        let mut pats = vec![first];
        while self.eat(&TokenKind::Pipe) {
            pats.push(self.parse_base_pattern());
        }
        let end = pats.last().unwrap().span;
        Pattern {
            kind: PatternKind::Or(pats),
            span: start.merge(end),
        }
    }

    fn parse_base_pattern(&mut self) -> Pattern {
        let start = self.cur().span;

        // Wildcard `_`
        if matches!(self.peek_kind(), TokenKind::Ident(s) if s == "_") {
            self.bump();
            return Pattern {
                kind: PatternKind::Wildcard,
                span: start,
            };
        }

        // Rest `..`
        if self.eat(&TokenKind::DotDot) {
            return Pattern {
                kind: PatternKind::Rest,
                span: start,
            };
        }

        // Leading-dot variant pattern `.Some(x)` / `.Note { score, .. }` / `.None`
        if self.eat(&TokenKind::Dot) {
            let variant = self.parse_ident();
            let args = self.parse_variant_pat_args();
            return Pattern {
                kind: PatternKind::Variant {
                    path: None,
                    variant,
                    args,
                },
                span: start.merge(self.prev_span()),
            };
        }

        // Tuple pattern `(a, b)`
        if self.eat(&TokenKind::LParen) {
            let mut elems = Vec::new();
            while !self.at(&TokenKind::RParen) && !self.at_eof() {
                elems.push(self.parse_pattern());
                if !self.eat(&TokenKind::Comma) {
                    break;
                }
            }
            let end = self.expect(&TokenKind::RParen, "`)`");
            return Pattern {
                kind: PatternKind::Tuple(elems),
                span: start.merge(end),
            };
        }

        // Slice pattern `[head, ..rest]`
        if self.eat(&TokenKind::LBracket) {
            let mut items = Vec::new();
            while !self.at(&TokenKind::RBracket) && !self.at_eof() {
                if self.eat(&TokenKind::DotDot) {
                    let name = if matches!(self.peek_kind(), TokenKind::Ident(_)) {
                        Some(self.parse_ident())
                    } else {
                        None
                    };
                    items.push(SlicePatItem::Rest(name));
                } else {
                    items.push(SlicePatItem::Pat(self.parse_pattern()));
                }
                if !self.eat(&TokenKind::Comma) {
                    break;
                }
            }
            let end = self.expect(&TokenKind::RBracket, "`]`");
            return Pattern {
                kind: PatternKind::Slice(items),
                span: start.merge(end),
            };
        }

        // Literal or Range pattern
        if let Some(lit) = self.try_parse_literal_pat() {
            if self.eat(&TokenKind::DotDotEq) {
                if let Some(hi) = self.try_parse_literal_pat() {
                    return Pattern {
                        kind: PatternKind::Range {
                            lo: lit,
                            hi,
                            inclusive: true,
                        },
                        span: start.merge(self.prev_span()),
                    };
                }
            } else if self.eat(&TokenKind::DotDot) {
                if let Some(hi) = self.try_parse_literal_pat() {
                    return Pattern {
                        kind: PatternKind::Range {
                            lo: lit,
                            hi,
                            inclusive: false,
                        },
                        span: start.merge(self.prev_span()),
                    };
                }
            }
            return Pattern {
                kind: PatternKind::Literal(lit),
                span: start.merge(self.prev_span()),
            };
        }

        // `[take] [mut] ident` or Path / Struct / Variant pattern
        let mode = if self.eat(&TokenKind::KwTake) {
            let _ = self.eat(&TokenKind::KwMut);
            ParamMode::Take
        } else if self.eat(&TokenKind::KwMut) {
            ParamMode::Mut
        } else {
            ParamMode::Borrow
        };

        if mode != ParamMode::Borrow {
            let name = self.parse_ident();
            let subpat = if self.eat(&TokenKind::At) {
                Some(Box::new(self.parse_base_pattern()))
            } else {
                None
            };
            return Pattern {
                kind: PatternKind::Ident { mode, name, subpat },
                span: start.merge(self.prev_span()),
            };
        }

        let path = self.parse_path();
        if self.at(&TokenKind::LBrace) {
            let (fields, has_rest) = self.parse_field_pats();
            return Pattern {
                kind: PatternKind::Struct {
                    path,
                    fields,
                    has_rest,
                },
                span: start.merge(self.prev_span()),
            };
        }
        if self.at(&TokenKind::LParen) {
            let args = self.parse_variant_pat_args();
            let mut segs = path.segments;
            let variant = segs.pop().unwrap();
            let prefix = if segs.is_empty() {
                None
            } else {
                let s = segs[0].span.merge(segs.last().unwrap().span);
                Some(Path {
                    segments: segs,
                    span: s,
                })
            };
            return Pattern {
                kind: PatternKind::Variant {
                    path: prefix,
                    variant,
                    args,
                },
                span: start.merge(self.prev_span()),
            };
        }

        if path.segments.len() > 1 {
            let mut segs = path.segments;
            let variant = segs.pop().unwrap();
            let s = segs[0].span.merge(segs.last().unwrap().span);
            return Pattern {
                kind: PatternKind::Variant {
                    path: Some(Path {
                        segments: segs,
                        span: s,
                    }),
                    variant,
                    args: VariantPatArgs::Unit,
                },
                span: start.merge(self.prev_span()),
            };
        }

        let name = path.segments.into_iter().next().unwrap();
        let subpat = if self.eat(&TokenKind::At) {
            Some(Box::new(self.parse_base_pattern()))
        } else {
            None
        };
        Pattern {
            kind: PatternKind::Ident {
                mode: ParamMode::Borrow,
                name,
                subpat,
            },
            span: start.merge(self.prev_span()),
        }
    }

    fn parse_variant_pat_args(&mut self) -> VariantPatArgs {
        if self.eat(&TokenKind::LParen) {
            let mut pats = Vec::new();
            while !self.at(&TokenKind::RParen) && !self.at_eof() {
                pats.push(self.parse_pattern());
                if !self.eat(&TokenKind::Comma) {
                    break;
                }
            }
            self.expect(&TokenKind::RParen, "`)`");
            VariantPatArgs::Tuple(pats)
        } else if self.at(&TokenKind::LBrace) {
            let (fields, has_rest) = self.parse_field_pats();
            VariantPatArgs::Struct { fields, has_rest }
        } else {
            VariantPatArgs::Unit
        }
    }

    fn parse_field_pats(&mut self) -> (Vec<FieldPat>, bool) {
        self.expect(&TokenKind::LBrace, "`{`");
        let mut fields = Vec::new();
        let mut has_rest = false;
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            if self.eat(&TokenKind::DotDot) {
                has_rest = true;
                self.eat(&TokenKind::Comma);
                break;
            }
            let f_start = self.cur().span;
            let mode = if self.eat(&TokenKind::KwTake) {
                ParamMode::Take
            } else if self.eat(&TokenKind::KwMut) {
                ParamMode::Mut
            } else {
                ParamMode::Borrow
            };
            let name = self.parse_ident();
            let pat = if self.eat(&TokenKind::Colon) {
                Some(self.parse_pattern())
            } else {
                None
            };
            fields.push(FieldPat {
                mode,
                name,
                pat,
                span: f_start.merge(self.prev_span()),
            });
            if !self.eat(&TokenKind::Comma) {
                break;
            }
        }
        self.expect(&TokenKind::RBrace, "`}`");
        (fields, has_rest)
    }

    fn try_parse_literal_pat(&mut self) -> Option<Literal> {
        let neg = if self.at(&TokenKind::Minus)
            && matches!(
                self.peek_n(1).kind,
                TokenKind::IntLit { .. } | TokenKind::FloatLit { .. }
            ) {
            self.bump();
            true
        } else {
            false
        };
        match self.peek_kind().clone() {
            TokenKind::IntLit { value, suffix, .. } => {
                self.bump();
                Some(Literal::Int(if neg { -value } else { value }, suffix))
            }
            TokenKind::FloatLit { value, suffix, .. } => {
                self.bump();
                Some(Literal::Float(if neg { -value } else { value }, suffix))
            }
            TokenKind::CharLit(c) if !neg => {
                self.bump();
                Some(Literal::Char(c))
            }
            TokenKind::ByteLit(b) if !neg => {
                self.bump();
                Some(Literal::Byte(b))
            }
            TokenKind::StrLit(s) if !neg => {
                self.bump();
                Some(Literal::Str(s))
            }
            TokenKind::ByteStrLit(b) if !neg => {
                self.bump();
                Some(Literal::ByteStr(b))
            }
            TokenKind::KwTrue if !neg => {
                self.bump();
                Some(Literal::Bool(true))
            }
            TokenKind::KwFalse if !neg => {
                self.bump();
                Some(Literal::Bool(false))
            }
            _ => None,
        }
    }

    // ---------- Blocks & Statements ----------

    pub fn parse_block(&mut self) -> Block {
        let start = self.expect(&TokenKind::LBrace, "`{`");
        let saved = self.no_struct_or_trailing_brace;
        self.no_struct_or_trailing_brace = false;

        let mut stmts = Vec::new();
        let mut tail = None;

        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            if self.eat(&TokenKind::Semi) {
                continue;
            }
            let before = self.pos;
            let stmt = self.parse_stmt();
            let had_semi = self.eat(&TokenKind::Semi);

            if self.at(&TokenKind::RBrace) && !had_semi {
                if let StmtKind::Expr(expr) = stmt.kind {
                    tail = Some(Box::new(expr));
                    break;
                }
            }
            stmts.push(stmt);
            if self.pos == before {
                self.bump();
            }
        }

        let end = self.expect(&TokenKind::RBrace, "`}`");
        self.no_struct_or_trailing_brace = saved;
        Block {
            stmts,
            tail,
            span: start.merge(end),
        }
    }

    fn parse_stmt(&mut self) -> Stmt {
        let start = self.cur().span;

        if self.eat(&TokenKind::KwLet) {
            let pat = self.parse_pattern();
            let ty = if self.eat(&TokenKind::Colon) {
                Some(self.parse_type())
            } else {
                None
            };
            self.expect(&TokenKind::Eq, "`=`");
            let init = self.parse_expr();
            let else_block = if self.eat(&TokenKind::KwElse) {
                Some(self.parse_block())
            } else {
                None
            };
            return Stmt {
                kind: StmtKind::Let {
                    pat,
                    ty,
                    init,
                    else_block,
                },
                span: start.merge(self.prev_span()),
            };
        }

        if self.eat(&TokenKind::KwVar) {
            let is_ref_alias = self.eat(&TokenKind::Amp);
            let pat = self.parse_pattern();
            let ty = if self.eat(&TokenKind::Colon) {
                Some(self.parse_type())
            } else {
                None
            };
            self.expect(&TokenKind::Eq, "`=`");
            let init = self.parse_expr();
            return Stmt {
                kind: StmtKind::Var {
                    pat,
                    ty,
                    init,
                    is_ref_alias,
                },
                span: start.merge(self.prev_span()),
            };
        }

        if self.at(&TokenKind::KwUse) && !self.is_item_start() {
            self.bump(); // `use`
            let mutable = self.eat(&TokenKind::KwMut);
            let pat = self.parse_pattern();
            let ty = if self.eat(&TokenKind::Colon) {
                Some(self.parse_type())
            } else {
                None
            };
            self.expect(&TokenKind::Eq, "`=`");
            let init = self.parse_expr();
            let on_close = if self.eat_contextual("on_close") {
                Some(self.parse_closure_expr())
            } else {
                None
            };
            return Stmt {
                kind: StmtKind::Use {
                    mutable,
                    pat,
                    ty,
                    init,
                    on_close,
                },
                span: start.merge(self.prev_span()),
            };
        }

        if self.eat(&TokenKind::KwDefer) {
            let expr = self.parse_expr();
            return Stmt {
                span: start.merge(expr.span),
                kind: StmtKind::Defer(expr),
            };
        }

        if self.eat(&TokenKind::KwErrdefer) {
            let expr = self.parse_expr();
            return Stmt {
                span: start.merge(expr.span),
                kind: StmtKind::ErrDefer(expr),
            };
        }

        if self.eat(&TokenKind::KwCheck) {
            let saved = self.no_struct_or_trailing_brace;
            self.no_struct_or_trailing_brace = true;
            let cond = self.parse_expr();
            self.no_struct_or_trailing_brace = saved;
            self.expect(&TokenKind::KwElse, "`else`");
            let else_expr = self.parse_expr();
            return Stmt {
                span: start.merge(else_expr.span),
                kind: StmtKind::Check { cond, else_expr },
            };
        }

        if self.eat_contextual("assert") {
            let cond = self.parse_expr();
            let message = if self.eat(&TokenKind::Comma) {
                Some(self.parse_expr())
            } else {
                None
            };
            return Stmt {
                span: start.merge(self.prev_span()),
                kind: StmtKind::Assert { cond, message },
            };
        }

        if self.is_item_start() {
            if let Some(item) = self.parse_item() {
                let span = item.span;
                return Stmt {
                    kind: StmtKind::Item(Box::new(item)),
                    span,
                };
            }
        }

        let expr = self.parse_expr();
        Stmt {
            span: expr.span,
            kind: StmtKind::Expr(expr),
        }
    }

    // ---------- Expressions (Pratt Precedence Climbing) ----------

    pub fn parse_expr(&mut self) -> Expr {
        self.parse_assign()
    }

    fn parse_assign(&mut self) -> Expr {
        let lhs = self.parse_coalesce();
        let op = match self.peek_kind() {
            TokenKind::Eq => Some(AssignOp::Assign),
            TokenKind::PlusEq => Some(AssignOp::AddAssign),
            TokenKind::MinusEq => Some(AssignOp::SubAssign),
            TokenKind::StarEq => Some(AssignOp::MulAssign),
            TokenKind::SlashEq => Some(AssignOp::DivAssign),
            TokenKind::PercentEq => Some(AssignOp::RemAssign),
            TokenKind::AmpEq => Some(AssignOp::BitAndAssign),
            TokenKind::PipeEq => Some(AssignOp::BitOrAssign),
            TokenKind::CaretEq => Some(AssignOp::BitXorAssign),
            TokenKind::ShlEq => Some(AssignOp::ShlAssign),
            TokenKind::ShrEq => Some(AssignOp::ShrAssign),
            _ => None,
        };
        if let Some(op) = op {
            if !self.newline_terminates() {
                self.bump();
                let rhs = self.parse_assign();
                let span = lhs.span.merge(rhs.span);
                return Expr {
                    kind: ExprKind::Assign {
                        op,
                        target: Box::new(lhs),
                        value: Box::new(rhs),
                    },
                    span,
                };
            }
        }
        lhs
    }

    fn parse_coalesce(&mut self) -> Expr {
        let lhs = self.parse_or();
        if self.at(&TokenKind::QuestQuest) && !self.newline_terminates() {
            self.bump();
            let rhs = self.parse_coalesce();
            let span = lhs.span.merge(rhs.span);
            return Expr {
                kind: ExprKind::Binary {
                    op: BinaryOp::Coalesce,
                    lhs: Box::new(lhs),
                    rhs: Box::new(rhs),
                },
                span,
            };
        }
        lhs
    }

    fn parse_or(&mut self) -> Expr {
        let mut lhs = self.parse_and();
        while self.at(&TokenKind::PipePipe) && !self.newline_terminates() {
            self.bump();
            let rhs = self.parse_and();
            let span = lhs.span.merge(rhs.span);
            lhs = Expr {
                kind: ExprKind::Binary {
                    op: BinaryOp::Or,
                    lhs: Box::new(lhs),
                    rhs: Box::new(rhs),
                },
                span,
            };
        }
        lhs
    }

    fn parse_and(&mut self) -> Expr {
        let mut lhs = self.parse_is();
        while self.at(&TokenKind::AmpAmp) && !self.newline_terminates() {
            self.bump();
            let rhs = self.parse_is();
            let span = lhs.span.merge(rhs.span);
            lhs = Expr {
                kind: ExprKind::Binary {
                    op: BinaryOp::And,
                    lhs: Box::new(lhs),
                    rhs: Box::new(rhs),
                },
                span,
            };
        }
        lhs
    }

    fn parse_is(&mut self) -> Expr {
        let lhs = self.parse_eq();
        if self.at(&TokenKind::KwIs) && !self.newline_terminates() {
            self.bump();
            let pat = self.parse_pattern();
            let span = lhs.span.merge(pat.span);
            return Expr {
                kind: ExprKind::Is {
                    expr: Box::new(lhs),
                    pat,
                },
                span,
            };
        }
        lhs
    }

    fn parse_eq(&mut self) -> Expr {
        let lhs = self.parse_rel();
        if !self.newline_terminates() {
            let op = match self.peek_kind() {
                TokenKind::EqEq => Some(BinaryOp::Eq),
                TokenKind::BangEq => Some(BinaryOp::Ne),
                _ => None,
            };
            if let Some(op) = op {
                self.bump();
                let rhs = self.parse_rel();
                let span = lhs.span.merge(rhs.span);
                return Expr {
                    kind: ExprKind::Binary {
                        op,
                        lhs: Box::new(lhs),
                        rhs: Box::new(rhs),
                    },
                    span,
                };
            }
        }
        lhs
    }

    fn parse_rel(&mut self) -> Expr {
        let lhs = self.parse_range();
        if !self.newline_terminates() {
            let op = match self.peek_kind() {
                TokenKind::Lt => Some(BinaryOp::Lt),
                TokenKind::LtEq => Some(BinaryOp::Le),
                TokenKind::Gt => Some(BinaryOp::Gt),
                TokenKind::GtEq => Some(BinaryOp::Ge),
                _ => None,
            };
            if let Some(op) = op {
                self.bump();
                let rhs = self.parse_range();
                let span = lhs.span.merge(rhs.span);
                return Expr {
                    kind: ExprKind::Binary {
                        op,
                        lhs: Box::new(lhs),
                        rhs: Box::new(rhs),
                    },
                    span,
                };
            }
        }
        lhs
    }

    fn parse_range(&mut self) -> Expr {
        // Prefix range `..end`, `..=end`, or `..`
        if self.at(&TokenKind::DotDot) || self.at(&TokenKind::DotDotEq) {
            let start = self.cur().span;
            let inclusive = self.bump().kind == TokenKind::DotDotEq;
            let end = if self.can_start_expr() && !self.newline_terminates() {
                Some(Box::new(self.parse_bitor()))
            } else {
                None
            };
            let span = end.as_ref().map(|e| start.merge(e.span)).unwrap_or(start);
            return Expr {
                kind: ExprKind::Range {
                    start: None,
                    end,
                    inclusive,
                },
                span,
            };
        }

        let lhs = self.parse_bitor();
        if !self.newline_terminates()
            && (self.at(&TokenKind::DotDot) || self.at(&TokenKind::DotDotEq))
        {
            let inclusive = self.bump().kind == TokenKind::DotDotEq;
            let end = if self.can_start_expr() && !self.newline_terminates() {
                Some(Box::new(self.parse_bitor()))
            } else {
                None
            };
            let span = end
                .as_ref()
                .map(|e| lhs.span.merge(e.span))
                .unwrap_or_else(|| lhs.span.merge(self.prev_span()));
            return Expr {
                kind: ExprKind::Range {
                    start: Some(Box::new(lhs)),
                    end,
                    inclusive,
                },
                span,
            };
        }
        lhs
    }

    fn parse_bitor(&mut self) -> Expr {
        let mut lhs = self.parse_bitxor();
        while self.at(&TokenKind::Pipe) && !self.newline_terminates() {
            self.bump();
            let rhs = self.parse_bitxor();
            let span = lhs.span.merge(rhs.span);
            lhs = Expr {
                kind: ExprKind::Binary {
                    op: BinaryOp::BitOr,
                    lhs: Box::new(lhs),
                    rhs: Box::new(rhs),
                },
                span,
            };
        }
        lhs
    }

    fn parse_bitxor(&mut self) -> Expr {
        let mut lhs = self.parse_bitand();
        while self.at(&TokenKind::Caret) && !self.newline_terminates() {
            self.bump();
            let rhs = self.parse_bitand();
            let span = lhs.span.merge(rhs.span);
            lhs = Expr {
                kind: ExprKind::Binary {
                    op: BinaryOp::BitXor,
                    lhs: Box::new(lhs),
                    rhs: Box::new(rhs),
                },
                span,
            };
        }
        lhs
    }

    fn parse_bitand(&mut self) -> Expr {
        let mut lhs = self.parse_shift();
        while self.at(&TokenKind::Amp) && !self.newline_terminates() {
            self.bump();
            let rhs = self.parse_shift();
            let span = lhs.span.merge(rhs.span);
            lhs = Expr {
                kind: ExprKind::Binary {
                    op: BinaryOp::BitAnd,
                    lhs: Box::new(lhs),
                    rhs: Box::new(rhs),
                },
                span,
            };
        }
        lhs
    }

    fn parse_shift(&mut self) -> Expr {
        let mut lhs = self.parse_add();
        while !self.newline_terminates() {
            let op = match self.peek_kind() {
                TokenKind::Shl => Some(BinaryOp::Shl),
                TokenKind::Shr => Some(BinaryOp::Shr),
                _ => None,
            };
            let Some(op) = op else { break };
            self.bump();
            let rhs = self.parse_add();
            let span = lhs.span.merge(rhs.span);
            lhs = Expr {
                kind: ExprKind::Binary {
                    op,
                    lhs: Box::new(lhs),
                    rhs: Box::new(rhs),
                },
                span,
            };
        }
        lhs
    }

    fn parse_add(&mut self) -> Expr {
        let mut lhs = self.parse_mul();
        while !self.newline_terminates() {
            let op = match self.peek_kind() {
                TokenKind::Plus => Some(BinaryOp::Add),
                TokenKind::Minus => Some(BinaryOp::Sub),
                _ => None,
            };
            let Some(op) = op else { break };
            self.bump();
            let rhs = self.parse_mul();
            let span = lhs.span.merge(rhs.span);
            lhs = Expr {
                kind: ExprKind::Binary {
                    op,
                    lhs: Box::new(lhs),
                    rhs: Box::new(rhs),
                },
                span,
            };
        }
        lhs
    }

    fn parse_mul(&mut self) -> Expr {
        let mut lhs = self.parse_unary();
        while !self.newline_terminates() {
            let op = match self.peek_kind() {
                TokenKind::Star => Some(BinaryOp::Mul),
                TokenKind::Slash => Some(BinaryOp::Div),
                TokenKind::Percent => Some(BinaryOp::Rem),
                _ => None,
            };
            let Some(op) = op else { break };
            self.bump();
            let rhs = self.parse_unary();
            let span = lhs.span.merge(rhs.span);
            lhs = Expr {
                kind: ExprKind::Binary {
                    op,
                    lhs: Box::new(lhs),
                    rhs: Box::new(rhs),
                },
                span,
            };
        }
        lhs
    }

    fn parse_unary(&mut self) -> Expr {
        let start = self.cur().span;
        let op = match self.peek_kind() {
            TokenKind::Minus => Some(UnaryOp::Neg),
            TokenKind::Bang => Some(UnaryOp::Not),
            TokenKind::Tilde => Some(UnaryOp::BitNot),
            TokenKind::KwTake => Some(UnaryOp::Take),
            TokenKind::KwMut => Some(UnaryOp::Mut),
            _ => None,
        };
        if let Some(op) = op {
            self.bump();
            let expr = self.parse_unary();
            let span = start.merge(expr.span);
            return Expr {
                kind: ExprKind::Unary {
                    op,
                    expr: Box::new(expr),
                },
                span,
            };
        }
        self.parse_postfix()
    }

    fn parse_postfix(&mut self) -> Expr {
        let mut expr = self.parse_primary();
        loop {
            // `?` propagation
            if self.at(&TokenKind::Question) && !self.cur().newline_before {
                let q_span = self.bump().span;
                expr = Expr {
                    span: expr.span.merge(q_span),
                    kind: ExprKind::TryOp(Box::new(expr)),
                };
                continue;
            }

            // `.field`, `.0`, `.(field_expr)`, `.method[T](args) { ... }`
            // Across a newline, `.` only continues if followed by a lowercase method/field name
            // (so `.Variant => ...` on a new line in `match` arms is never misparsed as a method call!).
            if self.at(&TokenKind::Dot) {
                if self.cur().newline_before {
                    let is_upper_variant = matches!(
                        &self.peek_n(1).kind,
                        TokenKind::Ident(s) if s.chars().next().is_some_and(|c| c.is_uppercase())
                    );
                    if is_upper_variant {
                        break;
                    }
                }
                self.bump();
                if let TokenKind::IntLit { value, .. } = self.peek_kind().clone() {
                    let idx_span = self.bump().span;
                    expr = Expr {
                        span: expr.span.merge(idx_span),
                        kind: ExprKind::TupleIndex {
                            base: Box::new(expr),
                            index: value as usize,
                        },
                    };
                    continue;
                }
                if self.eat(&TokenKind::LParen) {
                    let field_expr = self.parse_expr();
                    let end = self.expect(&TokenKind::RParen, "`)`");
                    expr = Expr {
                        span: expr.span.merge(end),
                        kind: ExprKind::ComptimeField {
                            base: Box::new(expr),
                            field_expr: Box::new(field_expr),
                        },
                    };
                    continue;
                }
                let member = self.parse_member_ident();
                let mut type_args = Vec::new();
                if self.at(&TokenKind::LBracket)
                    && !self.cur().newline_before
                    && self.looks_like_call_type_args()
                {
                    type_args = self.parse_generic_args();
                }

                if self.at(&TokenKind::LParen) && !self.cur().newline_before {
                    let mut args = self.parse_call_args();
                    if !self.no_struct_or_trailing_brace
                        && self.at(&TokenKind::LBrace)
                        && !self.cur().newline_before
                    {
                        let cl = self.parse_closure_expr();
                        args.push(CallArg {
                            label: None,
                            mode: ParamMode::Borrow,
                            span: cl.span,
                            value: cl,
                        });
                    }
                    expr = Expr {
                        span: expr.span.merge(self.prev_span()),
                        kind: ExprKind::MethodCall {
                            receiver: Box::new(expr),
                            method: member,
                            type_args,
                            args,
                        },
                    };
                    continue;
                }

                if !self.no_struct_or_trailing_brace
                    && self.at(&TokenKind::LBrace)
                    && !self.cur().newline_before
                    && self.looks_like_closure_brace()
                {
                    let cl = self.parse_closure_expr();
                    let arg = CallArg {
                        label: None,
                        mode: ParamMode::Borrow,
                        span: cl.span,
                        value: cl,
                    };
                    expr = Expr {
                        span: expr.span.merge(self.prev_span()),
                        kind: ExprKind::MethodCall {
                            receiver: Box::new(expr),
                            method: member,
                            type_args,
                            args: vec![arg],
                        },
                    };
                    continue;
                }

                expr = Expr {
                    span: expr.span.merge(member.span),
                    kind: ExprKind::Field {
                        base: Box::new(expr),
                        field: member,
                    },
                };
                continue;
            }

            // Function call `f(args)` or `f(args) { ... }`
            if self.at(&TokenKind::LParen) && !self.cur().newline_before {
                let mut args = self.parse_call_args();
                if !self.no_struct_or_trailing_brace
                    && self.at(&TokenKind::LBrace)
                    && !self.cur().newline_before
                {
                    let cl = self.parse_closure_expr();
                    args.push(CallArg {
                        label: None,
                        mode: ParamMode::Borrow,
                        span: cl.span,
                        value: cl,
                    });
                }
                expr = Expr {
                    span: expr.span.merge(self.prev_span()),
                    kind: ExprKind::Call {
                        callee: Box::new(expr),
                        type_args: Vec::new(),
                        args,
                    },
                };
                continue;
            }

            // Indexing `a[i]` / slicing `a[lo..hi]` OR generic call `f[T](args)`
            if self.at(&TokenKind::LBracket) && !self.cur().newline_before {
                if self.looks_like_call_type_args() {
                    let type_args = self.parse_generic_args();
                    if self.at(&TokenKind::LParen) && !self.cur().newline_before {
                        let mut args = self.parse_call_args();
                        if !self.no_struct_or_trailing_brace
                            && self.at(&TokenKind::LBrace)
                            && !self.cur().newline_before
                        {
                            let cl = self.parse_closure_expr();
                            args.push(CallArg {
                                label: None,
                                mode: ParamMode::Borrow,
                                span: cl.span,
                                value: cl,
                            });
                        }
                        expr = Expr {
                            span: expr.span.merge(self.prev_span()),
                            kind: ExprKind::Call {
                                callee: Box::new(expr),
                                type_args,
                                args,
                            },
                        };
                        continue;
                    }
                    // Otherwise attach type args to a Path expression (e.g. `Vec[u64].new()`)
                    if let ExprKind::Path { path, .. } = expr.kind {
                        expr = Expr {
                            span: expr.span.merge(self.prev_span()),
                            kind: ExprKind::Path {
                                path,
                                args: type_args,
                            },
                        };
                        continue;
                    }
                }

                self.bump(); // `[`
                let idx = self.parse_expr();
                let end = self.expect(&TokenKind::RBracket, "`]`");
                expr = Expr {
                    span: expr.span.merge(end),
                    kind: ExprKind::Index {
                        base: Box::new(expr),
                        index: Box::new(idx),
                    },
                };
                continue;
            }

            // Bare same-line trailing brace closure `f { x => ... }`
            if !self.no_struct_or_trailing_brace
                && self.at(&TokenKind::LBrace)
                && !self.cur().newline_before
                && self.looks_like_closure_brace()
            {
                let cl = self.parse_closure_expr();
                let arg = CallArg {
                    label: None,
                    mode: ParamMode::Borrow,
                    span: cl.span,
                    value: cl,
                };
                expr = Expr {
                    span: expr.span.merge(self.prev_span()),
                    kind: ExprKind::Call {
                        callee: Box::new(expr),
                        type_args: Vec::new(),
                        args: vec![arg],
                    },
                };
                continue;
            }

            break;
        }
        expr
    }

    /// Lookahead: true when `[...]` is immediately followed by `(` or `.` and looks like generic args.
    fn looks_like_call_type_args(&self) -> bool {
        if !self.at(&TokenKind::LBracket) {
            return false;
        }
        // Scan to matching `]`
        let mut i = 1usize;
        let mut depth = 1usize;
        let mut saw_range = false;
        let mut saw_upper_or_type = false;
        let mut saw_comma = false;
        while depth > 0 {
            match &self.peek_n(i).kind {
                TokenKind::Eof => return false,
                TokenKind::LBracket => depth += 1,
                TokenKind::RBracket => depth -= 1,
                TokenKind::DotDot | TokenKind::DotDotEq if depth == 1 => saw_range = true,
                TokenKind::Comma if depth == 1 => saw_comma = true,
                TokenKind::Ident(s) if depth == 1 && s.chars().next().is_some_and(|c| c.is_uppercase()) => {
                    saw_upper_or_type = true;
                }
                TokenKind::Ident(s)
                    if depth == 1
                        && matches!(
                            s.as_str(),
                            "u8" | "u16"
                                | "u32"
                                | "u64"
                                | "u128"
                                | "usize"
                                | "i8"
                                | "i16"
                                | "i32"
                                | "i64"
                                | "i128"
                                | "isize"
                                | "f16"
                                | "f32"
                                | "f64"
                                | "bool"
                                | "char"
                                | "str"
                                | "ref"
                                | "own"
                                | "of"
                        ) =>
                {
                    saw_upper_or_type = true;
                }
                TokenKind::KwFn | TokenKind::KwDyn | TokenKind::KwNever | TokenKind::KwSelfUpper
                    if depth == 1 =>
                {
                    saw_upper_or_type = true;
                }
                _ => {}
            }
            i += 1;
        }
        if saw_range {
            return false;
        }
        let after = &self.peek_n(i).kind;
        if saw_upper_or_type || saw_comma {
            matches!(after, TokenKind::LParen | TokenKind::Dot | TokenKind::LBrace)
        } else {
            false
        }
    }

    fn parse_call_args(&mut self) -> Vec<CallArg> {
        let mut args = Vec::new();
        self.expect(&TokenKind::LParen, "`(`");
        while !self.at(&TokenKind::RParen) && !self.at_eof() {
            let start = self.cur().span;
            let label = if matches!(self.peek_kind(), TokenKind::Ident(_))
                && self.peek_n(1).kind == TokenKind::Colon
            {
                let id = self.parse_ident();
                self.bump(); // `:`
                Some(id)
            } else {
                None
            };
            let mode = if self.eat(&TokenKind::KwMut) {
                ParamMode::Mut
            } else if self.eat(&TokenKind::KwTake) {
                ParamMode::Take
            } else {
                ParamMode::Borrow
            };
            let value = self.parse_expr();
            args.push(CallArg {
                label,
                mode,
                span: start.merge(value.span),
                value,
            });
            if !self.eat(&TokenKind::Comma) {
                break;
            }
        }
        self.expect(&TokenKind::RParen, "`)`");
        args
    }

    fn parse_primary(&mut self) -> Expr {
        let start = self.cur().span;
        match self.peek_kind().clone() {
            TokenKind::IntLit { value, suffix, .. } => {
                self.bump();
                Expr {
                    kind: ExprKind::Literal(Literal::Int(value, suffix)),
                    span: start,
                }
            }
            TokenKind::FloatLit { value, suffix, .. } => {
                self.bump();
                Expr {
                    kind: ExprKind::Literal(Literal::Float(value, suffix)),
                    span: start,
                }
            }
            TokenKind::CharLit(c) => {
                self.bump();
                Expr {
                    kind: ExprKind::Literal(Literal::Char(c)),
                    span: start,
                }
            }
            TokenKind::ByteLit(b) => {
                self.bump();
                Expr {
                    kind: ExprKind::Literal(Literal::Byte(b)),
                    span: start,
                }
            }
            TokenKind::StrLit(s) => {
                self.bump();
                Expr {
                    kind: ExprKind::Literal(Literal::Str(s)),
                    span: start,
                }
            }
            TokenKind::ByteStrLit(b) => {
                self.bump();
                Expr {
                    kind: ExprKind::Literal(Literal::ByteStr(b)),
                    span: start,
                }
            }
            TokenKind::CStrLit(s) => {
                self.bump();
                Expr {
                    kind: ExprKind::Literal(Literal::CStr(s)),
                    span: start,
                }
            }
            TokenKind::InterpStr(pieces) => {
                self.bump();
                let parts = self.parse_str_pieces(pieces);
                Expr {
                    kind: ExprKind::InterpStr(parts),
                    span: start,
                }
            }
            TokenKind::TaggedStr { tag, pieces } => {
                self.bump();
                let parts = self.parse_str_pieces(pieces);
                Expr {
                    kind: ExprKind::TaggedStr { tag, parts },
                    span: start,
                }
            }
            TokenKind::KwTrue => {
                self.bump();
                Expr {
                    kind: ExprKind::Literal(Literal::Bool(true)),
                    span: start,
                }
            }
            TokenKind::KwFalse => {
                self.bump();
                Expr {
                    kind: ExprKind::Literal(Literal::Bool(false)),
                    span: start,
                }
            }
            TokenKind::KwSelfLower => {
                self.bump();
                Expr {
                    kind: ExprKind::SelfVal,
                    span: start,
                }
            }
            TokenKind::Dot => {
                self.bump();
                let variant = self.parse_ident();
                let mut args = None;
                let mut fields = None;
                if self.at(&TokenKind::LParen) && !self.cur().newline_before {
                    args = Some(self.parse_call_args());
                } else if !self.no_struct_or_trailing_brace
                    && self.at(&TokenKind::LBrace)
                    && !self.cur().newline_before
                {
                    let (f, _) = self.parse_struct_lit_body();
                    fields = Some(f);
                }
                Expr {
                    kind: ExprKind::LeadingDot {
                        variant,
                        args,
                        fields,
                    },
                    span: start.merge(self.prev_span()),
                }
            }
            TokenKind::LParen => {
                self.bump();
                let saved = self.no_struct_or_trailing_brace;
                self.no_struct_or_trailing_brace = false;
                if self.eat(&TokenKind::RParen) {
                    self.no_struct_or_trailing_brace = saved;
                    return Expr {
                        kind: ExprKind::Unit,
                        span: start.merge(self.prev_span()),
                    };
                }
                let first = self.parse_expr();
                if self.eat(&TokenKind::Comma) {
                    let mut elems = vec![first];
                    while !self.at(&TokenKind::RParen) && !self.at_eof() {
                        elems.push(self.parse_expr());
                        if !self.eat(&TokenKind::Comma) {
                            break;
                        }
                    }
                    let end = self.expect(&TokenKind::RParen, "`)`");
                    self.no_struct_or_trailing_brace = saved;
                    return Expr {
                        kind: ExprKind::Tuple(elems),
                        span: start.merge(end),
                    };
                }
                let end = self.expect(&TokenKind::RParen, "`)`");
                self.no_struct_or_trailing_brace = saved;
                Expr {
                    span: start.merge(end),
                    ..first
                }
            }
            TokenKind::LBracket => self.parse_array_or_comp(),
            TokenKind::LBrace => {
                if self.looks_like_map_lit() {
                    self.parse_map_lit()
                } else if self.looks_like_closure_brace() {
                    self.parse_closure_expr()
                } else {
                    let blk = self.parse_block();
                    Expr {
                        span: blk.span,
                        kind: ExprKind::Block(blk),
                    }
                }
            }
            TokenKind::KwIf => self.parse_if_expr(),
            TokenKind::KwMatch => self.parse_match_expr(),
            TokenKind::KwFor => self.parse_for_expr(),
            TokenKind::KwWhile => self.parse_while_expr(),
            TokenKind::KwLoop => {
                self.bump();
                let body = self.parse_block();
                Expr {
                    span: start.merge(body.span),
                    kind: ExprKind::Loop { body },
                }
            }
            TokenKind::KwTry => self.parse_try_expr(),
            TokenKind::KwHandle => self.parse_handle_expr(),
            TokenKind::KwWith => self.parse_with_expr(),
            TokenKind::KwComptime => {
                self.bump();
                let inner = self.parse_expr();
                Expr {
                    span: start.merge(inner.span),
                    kind: ExprKind::Comptime(Box::new(inner)),
                }
            }
            TokenKind::KwReturn => {
                self.bump();
                let val = if self.can_start_expr() && !self.newline_terminates() {
                    Some(Box::new(self.parse_expr()))
                } else {
                    None
                };
                Expr {
                    span: start.merge(self.prev_span()),
                    kind: ExprKind::Return(val),
                }
            }
            TokenKind::KwBecome => {
                self.bump();
                let call = self.parse_postfix();
                Expr {
                    span: start.merge(call.span),
                    kind: ExprKind::Become(Box::new(call)),
                }
            }
            TokenKind::KwBreak => {
                self.bump();
                let val = if self.can_start_expr() && !self.newline_terminates() {
                    Some(Box::new(self.parse_expr()))
                } else {
                    None
                };
                Expr {
                    span: start.merge(self.prev_span()),
                    kind: ExprKind::Break(val),
                }
            }
            TokenKind::KwContinue => {
                self.bump();
                Expr {
                    kind: ExprKind::Continue,
                    span: start,
                }
            }
            TokenKind::KwThrow => {
                self.bump();
                let val = self.parse_expr();
                Expr {
                    span: start.merge(val.span),
                    kind: ExprKind::Throw(Box::new(val)),
                }
            }
            TokenKind::Ident(ref s)
                if (s == "html" || s == "ui")
                    && !self.no_struct_or_trailing_brace
                    && self.peek_n(1).kind == TokenKind::LBrace =>
            {
                let kind = if s == "html" {
                    ViewKind::Html
                } else {
                    ViewKind::Ui
                };
                self.parse_view_expr(kind)
            }
            TokenKind::Ident(ref s) if s == "resume" && self.peek_n(1).kind == TokenKind::LParen => {
                self.bump();
                self.bump(); // `(`
                let val = if !self.at(&TokenKind::RParen) {
                    Some(Box::new(self.parse_expr()))
                } else {
                    None
                };
                let end = self.expect(&TokenKind::RParen, "`)`");
                Expr {
                    kind: ExprKind::Resume(val),
                    span: start.merge(end),
                }
            }
            TokenKind::Ident(_) | TokenKind::KwSelfUpper => {
                let path = if self.eat(&TokenKind::KwSelfUpper) {
                    Path::single(Ident::new("Self", start))
                } else {
                    // Single identifier (methods/fields are chained in parse_postfix)
                    let id = self.parse_ident();
                    Path::single(id)
                };
                let is_upper = path
                    .last_name()
                    .chars()
                    .next()
                    .is_some_and(|c| c.is_uppercase());

                // Check for qualified UpperCamel struct literal `Foo { a: 1 }` or `Foo[T] { a: 1 }`
                let mut type_args = Vec::new();
                if is_upper && self.at(&TokenKind::LBracket) && !self.cur().newline_before {
                    if self.looks_like_call_type_args() {
                        type_args = self.parse_generic_args();
                    }
                }
                if is_upper
                    && !self.no_struct_or_trailing_brace
                    && self.at(&TokenKind::LBrace)
                    && !self.cur().newline_before
                    && !self.looks_like_closure_brace()
                {
                    let (fields, spread) = self.parse_struct_lit_body();
                    return Expr {
                        span: start.merge(self.prev_span()),
                        kind: ExprKind::StructLit {
                            path,
                            args: type_args,
                            fields,
                            spread,
                        },
                    };
                }
                Expr {
                    span: start.merge(self.prev_span()),
                    kind: ExprKind::Path {
                        path,
                        args: type_args,
                    },
                }
            }
            _ => {
                let bad = self.bump();
                self.diags.error(
                    "expected_expr",
                    format!("expected expression, found `{:?}`", bad.kind),
                    bad.span,
                );
                Expr {
                    kind: ExprKind::Unit,
                    span: bad.span,
                }
            }
        }
    }

    fn parse_str_pieces(&mut self, pieces: Vec<StrPiece>) -> Vec<InterpPart> {
        let mut out = Vec::with_capacity(pieces.len());
        for p in pieces {
            match p {
                StrPiece::Literal(s) => out.push(InterpPart::Literal(s)),
                StrPiece::Expr { src, span } => {
                    let expr =
                        Parser::parse_single_expr(self.file, &src, span.start as usize, self.diags);
                    out.push(InterpPart::Expr(expr));
                }
            }
        }
        out
    }

    fn parse_struct_lit_body(&mut self) -> (Vec<FieldInit>, Option<Box<Expr>>) {
        self.expect(&TokenKind::LBrace, "`{`");
        let saved = self.no_struct_or_trailing_brace;
        self.no_struct_or_trailing_brace = false;
        let mut fields = Vec::new();
        let mut spread = None;
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            if self.eat(&TokenKind::DotDot) {
                spread = Some(Box::new(self.parse_expr()));
                self.eat(&TokenKind::Comma);
                break;
            }
            let f_start = self.cur().span;
            let name = self.parse_ident();
            let value = if self.eat(&TokenKind::Colon) {
                self.parse_expr()
            } else {
                Expr {
                    kind: ExprKind::Path {
                        path: Path::single(name.clone()),
                        args: Vec::new(),
                    },
                    span: name.span,
                }
            };
            fields.push(FieldInit {
                name,
                span: f_start.merge(value.span),
                value,
            });
            self.eat(&TokenKind::Comma);
        }
        self.expect(&TokenKind::RBrace, "`}`");
        self.no_struct_or_trailing_brace = saved;
        (fields, spread)
    }

    fn parse_array_or_comp(&mut self) -> Expr {
        let start = self.expect(&TokenKind::LBracket, "`[`");
        let saved = self.no_struct_or_trailing_brace;
        self.no_struct_or_trailing_brace = false;
        if self.eat(&TokenKind::RBracket) {
            self.no_struct_or_trailing_brace = saved;
            return Expr {
                kind: ExprKind::Array(Vec::new()),
                span: start.merge(self.prev_span()),
            };
        }
        let first = self.parse_expr();
        if self.eat(&TokenKind::Semi) {
            let count = self.parse_expr();
            let end = self.expect(&TokenKind::RBracket, "`]`");
            self.no_struct_or_trailing_brace = saved;
            return Expr {
                kind: ExprKind::RepeatArray {
                    val: Box::new(first),
                    count: Box::new(count),
                },
                span: start.merge(end),
            };
        }
        if self.eat(&TokenKind::KwFor) {
            let pat = self.parse_pattern();
            self.expect(&TokenKind::KwIn, "`in`");
            let iter = self.parse_expr();
            let cond = if self.eat(&TokenKind::KwIf) {
                Some(Box::new(self.parse_expr()))
            } else {
                None
            };
            let end = self.expect(&TokenKind::RBracket, "`]`");
            self.no_struct_or_trailing_brace = saved;
            return Expr {
                kind: ExprKind::Comprehension {
                    elem: Box::new(first),
                    pat,
                    iter: Box::new(iter),
                    cond,
                },
                span: start.merge(end),
            };
        }
        let mut elems = vec![first];
        while self.eat(&TokenKind::Comma) {
            if self.at(&TokenKind::RBracket) {
                break;
            }
            elems.push(self.parse_expr());
        }
        let end = self.expect(&TokenKind::RBracket, "`]`");
        self.no_struct_or_trailing_brace = saved;
        Expr {
            kind: ExprKind::Array(elems),
            span: start.merge(end),
        }
    }

    fn looks_like_map_lit(&self) -> bool {
        if !self.at(&TokenKind::LBrace) {
            return false;
        }
        // `{:}` empty map
        if self.peek_n(1).kind == TokenKind::Colon && self.peek_n(2).kind == TokenKind::RBrace {
            return true;
        }
        // Look at depth 1 inside `{ ... }`: if we see `:` before `;`, `=>`, `=`, or newline-terminated stmt
        let mut i = 1usize;
        let mut depth = 0usize;
        while i < 32 {
            match &self.peek_n(i).kind {
                TokenKind::Eof | TokenKind::RBrace | TokenKind::Semi | TokenKind::FatArrow => {
                    return false
                }
                TokenKind::LParen | TokenKind::LBracket | TokenKind::LBrace => depth += 1,
                TokenKind::RParen | TokenKind::RBracket => {
                    if depth == 0 {
                        return false;
                    }
                    depth -= 1;
                }
                TokenKind::KwLet | TokenKind::KwVar | TokenKind::KwReturn | TokenKind::KwIf
                    if depth == 0 =>
                {
                    return false
                }
                TokenKind::Colon if depth == 0 => return true,
                _ => {}
            }
            i += 1;
        }
        false
    }

    fn parse_map_lit(&mut self) -> Expr {
        let start = self.expect(&TokenKind::LBrace, "`{`");
        if self.eat(&TokenKind::Colon) {
            let end = self.expect(&TokenKind::RBrace, "`}`");
            return Expr {
                kind: ExprKind::MapLit(Vec::new()),
                span: start.merge(end),
            };
        }
        let mut entries = Vec::new();
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            let k = self.parse_expr();
            self.expect(&TokenKind::Colon, "`:`");
            let v = self.parse_expr();
            entries.push((k, v));
            self.eat(&TokenKind::Comma);
        }
        let end = self.expect(&TokenKind::RBrace, "`}`");
        Expr {
            kind: ExprKind::MapLit(entries),
            span: start.merge(end),
        }
    }

    fn looks_like_closure_brace(&self) -> bool {
        if !self.at(&TokenKind::LBrace) {
            return false;
        }
        if self.peek_n(1).kind == TokenKind::FatArrow {
            return true;
        }
        let mut i = 1usize;
        let mut depth = 0usize;
        while i < 40 {
            match &self.peek_n(i).kind {
                TokenKind::Eof | TokenKind::RBrace | TokenKind::Semi => return false,
                TokenKind::LParen | TokenKind::LBracket | TokenKind::LBrace => depth += 1,
                TokenKind::RParen | TokenKind::RBracket => {
                    if depth == 0 {
                        return false;
                    }
                    depth -= 1;
                }
                TokenKind::FatArrow if depth == 0 => return true,
                TokenKind::KwLet
                | TokenKind::KwVar
                | TokenKind::KwReturn
                | TokenKind::KwIf
                | TokenKind::KwWhile
                | TokenKind::KwFor
                | TokenKind::KwMatch
                    if depth == 0 =>
                {
                    return false;
                }
                _ => {}
            }
            if i > 1 && self.peek_n(i).newline_before && depth == 0 {
                return false;
            }
            i += 1;
        }
        false
    }

    fn parse_closure_expr(&mut self) -> Expr {
        let start = self.expect(&TokenKind::LBrace, "`{`");
        let saved = self.no_struct_or_trailing_brace;
        self.no_struct_or_trailing_brace = false;

        let mut params = Vec::new();
        let mut ret = None;

        if self.eat(&TokenKind::FatArrow) {
            // `{ => body }`
        } else if self.looks_like_closure_header_after_lbrace() {
            // Check typed `(x: T) -> R =>` header
            if self.at(&TokenKind::LParen) && self.has_arrow_before_fat_arrow() {
                self.bump(); // `(`
                while !self.at(&TokenKind::RParen) && !self.at_eof() {
                    params.push(self.parse_closure_param());
                    if !self.eat(&TokenKind::Comma) {
                        break;
                    }
                }
                self.expect(&TokenKind::RParen, "`)`");
                if self.eat(&TokenKind::Arrow) {
                    ret = Some(self.parse_type());
                }
                self.expect(&TokenKind::FatArrow, "`=>`");
            } else {
                while !self.at(&TokenKind::FatArrow) && !self.at_eof() {
                    params.push(self.parse_closure_param());
                    if !self.eat(&TokenKind::Comma) {
                        break;
                    }
                }
                self.expect(&TokenKind::FatArrow, "`=>`");
            }
        }

        let mut stmts = Vec::new();
        let mut tail = None;
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            if self.eat(&TokenKind::Semi) {
                continue;
            }
            let before = self.pos;
            let stmt = self.parse_stmt();
            let had_semi = self.eat(&TokenKind::Semi);
            if self.at(&TokenKind::RBrace) && !had_semi {
                if let StmtKind::Expr(e) = stmt.kind {
                    tail = Some(Box::new(e));
                    break;
                }
            }
            stmts.push(stmt);
            if self.pos == before {
                self.bump();
            }
        }
        let end = self.expect(&TokenKind::RBrace, "`}`");
        self.no_struct_or_trailing_brace = saved;

        let body_span = start.merge(end);
        let body = if stmts.is_empty() {
            tail.map(|t| *t).unwrap_or(Expr {
                kind: ExprKind::Unit,
                span: body_span,
            })
        } else {
            Expr {
                kind: ExprKind::Block(Block {
                    stmts,
                    tail,
                    span: body_span,
                }),
                span: body_span,
            }
        };

        Expr {
            kind: ExprKind::Closure {
                params,
                ret,
                body: Box::new(body),
            },
            span: body_span,
        }
    }

    fn looks_like_closure_header_after_lbrace(&self) -> bool {
        let mut i = 0usize;
        let mut depth = 0usize;
        while i < 40 {
            match &self.peek_n(i).kind {
                TokenKind::Eof | TokenKind::RBrace | TokenKind::Semi => return false,
                TokenKind::LParen | TokenKind::LBracket | TokenKind::LBrace => depth += 1,
                TokenKind::RParen | TokenKind::RBracket => {
                    if depth == 0 {
                        return false;
                    }
                    depth -= 1;
                }
                TokenKind::FatArrow if depth == 0 => return true,
                TokenKind::KwLet
                | TokenKind::KwVar
                | TokenKind::KwReturn
                | TokenKind::KwIf
                | TokenKind::KwWhile
                | TokenKind::KwFor
                | TokenKind::KwMatch
                    if depth == 0 =>
                {
                    return false;
                }
                _ => {}
            }
            if i > 0 && self.peek_n(i).newline_before && depth == 0 {
                return false;
            }
            i += 1;
        }
        false
    }

    fn has_arrow_before_fat_arrow(&self) -> bool {
        let mut i = 0usize;
        let mut depth = 0usize;
        while i < 40 {
            match &self.peek_n(i).kind {
                TokenKind::Eof | TokenKind::FatArrow => return false,
                TokenKind::LParen => depth += 1,
                TokenKind::RParen => {
                    if depth > 0 {
                        depth -= 1;
                    }
                }
                TokenKind::Arrow if depth == 0 => return true,
                _ => {}
            }
            i += 1;
        }
        false
    }

    fn parse_closure_param(&mut self) -> ClosureParam {
        let mode = if self.eat(&TokenKind::KwTake) {
            ParamMode::Take
        } else if self.eat(&TokenKind::KwMut) {
            ParamMode::Mut
        } else {
            ParamMode::Borrow
        };
        let pat = self.parse_pattern();
        let ty = if self.eat(&TokenKind::Colon) {
            Some(self.parse_type())
        } else {
            None
        };
        ClosureParam { mode, pat, ty }
    }

    fn parse_if_expr(&mut self) -> Expr {
        let start = self.expect(&TokenKind::KwIf, "`if`");
        let saved = self.no_struct_or_trailing_brace;
        self.no_struct_or_trailing_brace = true;
        let cond = self.parse_expr();
        self.no_struct_or_trailing_brace = saved;
        let then_block = self.parse_block();
        let else_branch = if self.eat(&TokenKind::KwElse) {
            if self.at(&TokenKind::KwIf) {
                Some(Box::new(self.parse_if_expr()))
            } else {
                let b = self.parse_block();
                Some(Box::new(Expr {
                    span: b.span,
                    kind: ExprKind::Block(b),
                }))
            }
        } else {
            None
        };
        Expr {
            span: start.merge(self.prev_span()),
            kind: ExprKind::If {
                cond: Box::new(cond),
                then_block,
                else_branch,
            },
        }
    }

    fn parse_match_expr(&mut self) -> Expr {
        let start = self.expect(&TokenKind::KwMatch, "`match`");
        let take_scrutinee = self.eat(&TokenKind::KwTake);
        let saved = self.no_struct_or_trailing_brace;
        self.no_struct_or_trailing_brace = true;
        let scrutinee = self.parse_expr();
        self.no_struct_or_trailing_brace = saved;
        let arms = self.parse_match_arms();
        Expr {
            span: start.merge(self.prev_span()),
            kind: ExprKind::Match {
                take_scrutinee,
                scrutinee: Box::new(scrutinee),
                arms,
            },
        }
    }

    fn parse_match_arms(&mut self) -> Vec<MatchArm> {
        self.expect(&TokenKind::LBrace, "`{`");
        let mut arms = Vec::new();
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            let a_start = self.cur().span;
            let pat = self.parse_pattern();
            let guard = if self.eat(&TokenKind::KwIf) {
                Some(self.parse_expr())
            } else {
                None
            };
            self.expect(&TokenKind::FatArrow, "`=>`");
            let body = self.parse_expr();
            arms.push(MatchArm {
                pat,
                guard,
                span: a_start.merge(body.span),
                body,
            });
            self.eat(&TokenKind::Comma);
        }
        self.expect(&TokenKind::RBrace, "`}`");
        arms
    }

    fn parse_for_expr(&mut self) -> Expr {
        let start = self.expect(&TokenKind::KwFor, "`for`");
        let mode = if self.eat(&TokenKind::KwTake) {
            ParamMode::Take
        } else {
            ParamMode::Borrow
        };
        let mutable = self.eat(&TokenKind::KwMut);
        let mut pat = self.parse_pattern();
        if self.eat(&TokenKind::Comma) {
            let second = self.parse_pattern();
            let span = pat.span.merge(second.span);
            pat = Pattern {
                kind: PatternKind::Tuple(vec![pat, second]),
                span,
            };
        }
        self.expect(&TokenKind::KwIn, "`in`");
        let saved = self.no_struct_or_trailing_brace;
        self.no_struct_or_trailing_brace = true;
        let iter = self.parse_expr();
        self.no_struct_or_trailing_brace = saved;
        let body = self.parse_block();
        let else_block = if self.eat(&TokenKind::KwElse) {
            Some(self.parse_block())
        } else {
            None
        };
        Expr {
            span: start.merge(self.prev_span()),
            kind: ExprKind::For {
                mode: if mutable && mode == ParamMode::Borrow {
                    ParamMode::Mut
                } else {
                    mode
                },
                mutable,
                pat,
                iter: Box::new(iter),
                body,
                else_block,
            },
        }
    }

    fn parse_while_expr(&mut self) -> Expr {
        let start = self.expect(&TokenKind::KwWhile, "`while`");
        let saved = self.no_struct_or_trailing_brace;
        self.no_struct_or_trailing_brace = true;
        let cond = self.parse_expr();
        self.no_struct_or_trailing_brace = saved;
        let body = self.parse_block();
        Expr {
            span: start.merge(body.span),
            kind: ExprKind::While {
                cond: Box::new(cond),
                body,
            },
        }
    }

    fn parse_try_expr(&mut self) -> Expr {
        let start = self.expect(&TokenKind::KwTry, "`try`");
        let body = if self.at(&TokenKind::LBrace) {
            let b = self.parse_block();
            Expr {
                span: b.span,
                kind: ExprKind::Block(b),
            }
        } else {
            self.parse_expr()
        };
        let catch_arms = if self.eat(&TokenKind::KwCatch) {
            Some(self.parse_match_arms())
        } else {
            None
        };
        Expr {
            span: start.merge(self.prev_span()),
            kind: ExprKind::Try {
                body: Box::new(body),
                catch_arms,
            },
        }
    }

    fn parse_handle_expr(&mut self) -> Expr {
        let start = self.expect(&TokenKind::KwHandle, "`handle`");
        let saved = self.no_struct_or_trailing_brace;
        self.no_struct_or_trailing_brace = true;
        let expr = self.parse_expr();
        self.no_struct_or_trailing_brace = saved;
        self.expect(&TokenKind::KwWith, "`with`");
        let effects = self.parse_effect_row();
        self.expect(&TokenKind::LBrace, "`{`");
        let mut arms = Vec::new();
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            arms.push(self.parse_handler_arm());
        }
        self.expect(&TokenKind::RBrace, "`}`");
        Expr {
            span: start.merge(self.prev_span()),
            kind: ExprKind::Handle {
                expr: Box::new(expr),
                effects,
                arms,
            },
        }
    }

    fn parse_with_expr(&mut self) -> Expr {
        let start = self.expect(&TokenKind::KwWith, "`with`");
        let saved = self.no_struct_or_trailing_brace;
        self.no_struct_or_trailing_brace = true;
        let mut bindings = Vec::new();
        loop {
            let b_start = self.cur().span;
            let handler = self.parse_expr();
            let (effect_path, handler) = if self.eat(&TokenKind::Eq) {
                let eff_path = match handler.kind {
                    ExprKind::Path { path, .. } => Some(path),
                    _ => None,
                };
                let rhs = self.parse_expr();
                (eff_path, rhs)
            } else {
                (None, handler)
            };
            bindings.push(WithBinding {
                effect_path,
                span: b_start.merge(handler.span),
                handler,
            });
            if !self.eat(&TokenKind::Comma) {
                break;
            }
            if self.at(&TokenKind::LBrace) {
                break;
            }
        }
        self.no_struct_or_trailing_brace = saved;
        let body = self.parse_block();
        Expr {
            span: start.merge(body.span),
            kind: ExprKind::With { bindings, body },
        }
    }

    fn parse_view_expr(&mut self, kind: ViewKind) -> Expr {
        let start = self.cur().span;
        self.bump(); // `html` or `ui`
        self.expect(&TokenKind::LBrace, "`{`");
        let nodes = self.parse_view_nodes();
        let end = self.expect(&TokenKind::RBrace, "`}`");
        Expr {
            kind: ExprKind::View { kind, nodes },
            span: start.merge(end),
        }
    }

    fn parse_view_component_expr(&mut self) -> Expr {
        let start = self.cur().span;
        let id = self.parse_ident();
        let mut expr = Expr {
            span: id.span,
            kind: ExprKind::Path {
                path: Path::single(id),
                args: Vec::new(),
            },
        };
        loop {
            if self.at(&TokenKind::Dot) && !self.cur().newline_before {
                self.bump();
                let field = self.parse_ident();
                if self.at(&TokenKind::LParen) && !self.cur().newline_before {
                    let args = self.parse_call_args();
                    expr = Expr {
                        span: start.merge(self.prev_span()),
                        kind: ExprKind::MethodCall {
                            receiver: Box::new(expr),
                            method: field,
                            type_args: Vec::new(),
                            args,
                        },
                    };
                } else {
                    expr = Expr {
                        span: start.merge(field.span),
                        kind: ExprKind::Field {
                            base: Box::new(expr),
                            field,
                        },
                    };
                }
            } else if self.at(&TokenKind::LParen) && !self.cur().newline_before {
                let args = self.parse_call_args();
                expr = Expr {
                    span: start.merge(self.prev_span()),
                    kind: ExprKind::Call {
                        callee: Box::new(expr),
                        type_args: Vec::new(),
                        args,
                    },
                };
            } else {
                break;
            }
        }
        expr
    }

    fn parse_view_nodes(&mut self) -> Vec<ViewNode> {
        let mut nodes = Vec::new();
        while !self.at(&TokenKind::RBrace) && !self.at_eof() {
            let loop_pos = self.pos;
            if self.eat(&TokenKind::Semi) {
                continue;
            }
            match self.peek_kind().clone() {
                TokenKind::KwIf => nodes.push(self.parse_view_if()),
                TokenKind::KwFor => nodes.push(self.parse_view_for()),
                TokenKind::KwLet | TokenKind::KwVar => {
                    let stmt = self.parse_stmt();
                    nodes.push(ViewNode::Stmt(Box::new(stmt)));
                }
                TokenKind::At => {
                    self.bump(); // `@`
                    if let TokenKind::Ident(ref dir) = self.peek_kind().clone() {
                        if (dir == "raw" || dir == "code")
                            && self.peek_n(1).kind == TokenKind::LParen
                        {
                            let is_code = dir == "code";
                            self.bump();
                            self.bump();
                            let saved = self.no_struct_or_trailing_brace;
                            self.no_struct_or_trailing_brace = false;
                            let expr = self.parse_expr();
                            self.no_struct_or_trailing_brace = saved;
                            let _ = self.eat(&TokenKind::Comma);
                            self.expect(&TokenKind::RParen, "`)`");
                            if is_code {
                                nodes.push(ViewNode::CodeGrace(expr));
                            } else {
                                nodes.push(ViewNode::Raw(expr));
                            }
                            continue;
                        }
                    }
                    let expr = self.parse_view_component_expr();
                    nodes.push(ViewNode::Component(expr));
                }
                TokenKind::LBrace => {
                    self.bump(); // `{`
                    let saved = self.no_struct_or_trailing_brace;
                    self.no_struct_or_trailing_brace = false;
                    let expr = self.parse_expr();
                    self.no_struct_or_trailing_brace = saved;
                    self.expect(&TokenKind::RBrace, "`}`");
                    nodes.push(ViewNode::Expr(expr));
                }
                TokenKind::StrLit(_) | TokenKind::InterpStr(_) | TokenKind::CStrLit(_) => {
                    let expr = self.parse_primary();
                    nodes.push(ViewNode::Text(expr));
                }
                TokenKind::Hash | TokenKind::Dot | TokenKind::Ident(_) => {
                    nodes.push(ViewNode::Element(self.parse_view_element()));
                }
                _ => {
                    let sp = self.cur().span;
                    self.diags.error(
                        "unexpected_view_token",
                        format!("unexpected token `{:?}` inside view block", self.peek_kind()),
                        sp,
                    );
                    self.bump();
                }
            }
            if self.pos == loop_pos {
                self.bump();
            }
        }
        nodes
    }

    fn parse_view_if(&mut self) -> ViewNode {
        let start = self.expect(&TokenKind::KwIf, "`if`");
        let saved = self.no_struct_or_trailing_brace;
        self.no_struct_or_trailing_brace = true;
        let cond = self.parse_expr();
        self.no_struct_or_trailing_brace = saved;
        self.expect(&TokenKind::LBrace, "`{`");
        let then_nodes = self.parse_view_nodes();
        let mut end = self.expect(&TokenKind::RBrace, "`}`");
        let else_nodes = if self.eat(&TokenKind::KwElse) {
            if self.at(&TokenKind::KwIf) {
                let nested = self.parse_view_if();
                end = self.prev_span();
                vec![nested]
            } else {
                self.expect(&TokenKind::LBrace, "`{`");
                let ns = self.parse_view_nodes();
                end = self.expect(&TokenKind::RBrace, "`}`");
                ns
            }
        } else {
            Vec::new()
        };
        ViewNode::If {
            cond: Box::new(cond),
            then_nodes,
            else_nodes,
            span: start.merge(end),
        }
    }

    fn parse_view_for(&mut self) -> ViewNode {
        let start = self.expect(&TokenKind::KwFor, "`for`");
        let mut pat = self.parse_pattern();
        if self.eat(&TokenKind::Comma) {
            let second = self.parse_pattern();
            let span = pat.span.merge(second.span);
            pat = Pattern {
                kind: PatternKind::Tuple(vec![pat, second]),
                span,
            };
        }
        self.expect(&TokenKind::KwIn, "`in`");
        let saved = self.no_struct_or_trailing_brace;
        self.no_struct_or_trailing_brace = true;
        let iter = self.parse_expr();
        self.no_struct_or_trailing_brace = saved;
        self.expect(&TokenKind::LBrace, "`{`");
        let body = self.parse_view_nodes();
        let end = self.expect(&TokenKind::RBrace, "`}`");
        ViewNode::For {
            pat,
            iter: Box::new(iter),
            body,
            span: start.merge(end),
        }
    }

    fn parse_view_word(&mut self) -> (String, Span) {
        let start = self.cur().span;
        let mut out = String::new();
        let mut last_end;
        if let Some(w) = self.peek_kind().as_html_word() {
            out.push_str(w);
            last_end = self.cur().span.end;
            self.bump();
        } else if let TokenKind::IntLit { raw, .. } = self.peek_kind().clone() {
            out.push_str(&raw);
            last_end = self.cur().span.end;
            self.bump();
        } else {
            let sp = self.cur().span;
            self.diags.error(
                "expected_view_ident",
                "expected element, class, id, or attribute name",
                sp,
            );
            return (String::new(), sp);
        }
        while self.at(&TokenKind::Minus) && self.cur().span.start == last_end {
            out.push('-');
            last_end = self.cur().span.end;
            self.bump();
            if self.cur().span.start == last_end {
                if let Some(w) = self.peek_kind().as_html_word() {
                    out.push_str(w);
                    last_end = self.cur().span.end;
                    self.bump();
                } else if let TokenKind::IntLit { raw, .. } = self.peek_kind().clone() {
                    out.push_str(&raw);
                    last_end = self.cur().span.end;
                    self.bump();
                } else {
                    break;
                }
            } else {
                break;
            }
        }
        (out, Span::new(start.file, start.start, last_end))
    }

    fn parse_view_element(&mut self) -> ViewElement {
        let start = self.cur().span;
        let (tag, is_island, mut last_end) =
            if self.at(&TokenKind::Hash) || self.at(&TokenKind::Dot) {
                ("div".to_string(), false, start.start)
            } else {
                let (name, sp) = self.parse_view_word();
                let is_isl = name == "island";
                (name, is_isl, sp.end)
            };

        let mut id: Option<String> = None;
        let mut classes: Vec<String> = Vec::new();
        while self.cur().span.start == last_end
            && matches!(self.peek_kind(), TokenKind::Hash | TokenKind::Dot)
        {
            let is_hash = self.at(&TokenKind::Hash);
            self.bump();
            let (name, sp) = self.parse_view_word();
            last_end = sp.end;
            if is_hash {
                id = Some(name);
            } else if !name.is_empty() {
                classes.push(name);
            }
        }

        let mut attrs = Vec::new();
        if self.at(&TokenKind::LParen) && !self.cur().newline_before {
            self.bump(); // `(`
            let saved = self.no_struct_or_trailing_brace;
            self.no_struct_or_trailing_brace = false;
            while !self.at(&TokenKind::RParen) && !self.at_eof() {
                let (aname, aspan) = self.parse_view_word();
                if aname.is_empty() {
                    self.bump();
                    continue;
                }
                let value = if self.eat(&TokenKind::Colon) {
                    ViewAttrValue::Expr(self.parse_expr())
                } else {
                    ViewAttrValue::Flag
                };
                let full_span = aspan.merge(self.prev_span());
                attrs.push(ViewAttr {
                    name: aname,
                    value,
                    span: full_span,
                });
                if !self.eat(&TokenKind::Comma) {
                    break;
                }
            }
            self.no_struct_or_trailing_brace = saved;
            self.expect(&TokenKind::RParen, "`)`");
        }

        let children = if self.at(&TokenKind::LBrace) && !self.cur().newline_before {
            self.bump(); // `{`
            let ch = self.parse_view_nodes();
            self.expect(&TokenKind::RBrace, "`}`");
            ch
        } else {
            Vec::new()
        };

        ViewElement {
            tag,
            id,
            classes,
            attrs,
            children,
            is_island,
            span: start.merge(self.prev_span()),
        }
    }

    fn can_start_expr(&self) -> bool {
        matches!(
            self.peek_kind(),
            TokenKind::IntLit { .. }
                | TokenKind::FloatLit { .. }
                | TokenKind::CharLit(_)
                | TokenKind::ByteLit(_)
                | TokenKind::StrLit(_)
                | TokenKind::InterpStr(_)
                | TokenKind::ByteStrLit(_)
                | TokenKind::CStrLit(_)
                | TokenKind::TaggedStr { .. }
                | TokenKind::Ident(_)
                | TokenKind::KwTrue
                | TokenKind::KwFalse
                | TokenKind::KwSelfLower
                | TokenKind::KwSelfUpper
                | TokenKind::Dot
                | TokenKind::LParen
                | TokenKind::LBracket
                | TokenKind::LBrace
                | TokenKind::Minus
                | TokenKind::Bang
                | TokenKind::Tilde
                | TokenKind::KwTake
                | TokenKind::KwMut
                | TokenKind::KwIf
                | TokenKind::KwMatch
                | TokenKind::KwFor
                | TokenKind::KwWhile
                | TokenKind::KwLoop
                | TokenKind::KwTry
                | TokenKind::KwHandle
                | TokenKind::KwWith
                | TokenKind::KwComptime
                | TokenKind::KwReturn
                | TokenKind::KwBecome
                | TokenKind::KwBreak
                | TokenKind::KwContinue
                | TokenKind::KwThrow
        )
    }
}
