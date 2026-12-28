//! Token definitions for the Grace programming language (GRACE.md §2–3).

use crate::span::Span;

#[derive(Clone, Debug, PartialEq)]
pub enum StrPiece {
    Literal(String),
    /// Interpolated `$ident` or `${expr}` with original source slice & span.
    Expr {
        src: String,
        span: Span,
    },
}

#[derive(Clone, Debug, PartialEq)]
pub enum TokenKind {
    // Identifiers & literals
    Ident(String),
    IntLit {
        raw: String,
        value: i128,
        suffix: Option<String>,
    },
    FloatLit {
        raw: String,
        value: f64,
        suffix: Option<String>,
    },
    CharLit(char),
    ByteLit(u8),
    StrLit(String),
    InterpStr(Vec<StrPiece>),
    ByteStrLit(Vec<u8>),
    CStrLit(String),
    TaggedStr {
        tag: String,
        pieces: Vec<StrPiece>,
    },
    DocComment(String),
    ModuleDoc(String),

    // Reserved keywords (50)
    KwAs,
    KwBecome,
    KwBreak,
    KwCatch,
    KwCheck,
    KwComptime,
    KwConst,
    KwContinue,
    KwCopy,
    KwDefer,
    KwDyn,
    KwEffect,
    KwElse,
    KwEnum,
    KwErrdefer,
    KwExtern,
    KwFalse,
    KwFn,
    KwFor,
    KwHandle,
    KwHandler,
    KwIf,
    KwImpl,
    KwIn,
    KwIs,
    KwLet,
    KwLoop,
    KwMatch,
    KwMut,
    KwMust,
    KwNever,
    KwPub,
    KwReturn,
    KwSelfLower,
    KwSelfUpper,
    KwStruct,
    KwTake,
    KwTest,
    KwThrow,
    KwThrows,
    KwTrait,
    KwTrue,
    KwTry,
    KwType,
    KwUnion,
    KwUse,
    KwVar,
    KwWhere,
    KwWhile,
    KwWith,

    // Delimiters
    LParen,
    RParen,
    LBracket,
    RBracket,
    LBrace,
    RBrace,

    // Punctuation & operators
    Comma,
    Colon,
    Semi,
    Dot,
    DotDot,
    DotDotEq,
    Arrow,    // ->
    FatArrow, // =>
    Question, // ?
    QuestQuest, // ??
    At,       // @
    AtBang,   // @!
    Hash,     // #
    Plus,
    Minus,
    Star,
    Slash,
    Percent,
    Amp,
    AmpAmp,
    Pipe,
    PipePipe,
    Caret,
    Tilde,
    Bang,
    Eq,
    EqEq,
    BangEq,
    Lt,
    LtEq,
    Gt,
    GtEq,
    Shl,
    Shr,
    PlusEq,
    MinusEq,
    StarEq,
    SlashEq,
    PercentEq,
    AmpEq,
    PipeEq,
    CaretEq,
    ShlEq,
    ShrEq,

    Eof,
}

impl TokenKind {
    pub fn keyword_from_str(s: &str) -> Option<TokenKind> {
        Some(match s {
            "as" => TokenKind::KwAs,
            "become" => TokenKind::KwBecome,
            "break" => TokenKind::KwBreak,
            "catch" => TokenKind::KwCatch,
            "check" => TokenKind::KwCheck,
            "comptime" => TokenKind::KwComptime,
            "const" => TokenKind::KwConst,
            "continue" => TokenKind::KwContinue,
            "copy" => TokenKind::KwCopy,
            "defer" => TokenKind::KwDefer,
            "dyn" => TokenKind::KwDyn,
            "effect" => TokenKind::KwEffect,
            "else" => TokenKind::KwElse,
            "enum" => TokenKind::KwEnum,
            "errdefer" => TokenKind::KwErrdefer,
            "extern" => TokenKind::KwExtern,
            "false" => TokenKind::KwFalse,
            "fn" => TokenKind::KwFn,
            "for" => TokenKind::KwFor,
            "handle" => TokenKind::KwHandle,
            "handler" => TokenKind::KwHandler,
            "if" => TokenKind::KwIf,
            "impl" => TokenKind::KwImpl,
            "in" => TokenKind::KwIn,
            "is" => TokenKind::KwIs,
            "let" => TokenKind::KwLet,
            "loop" => TokenKind::KwLoop,
            "match" => TokenKind::KwMatch,
            "mut" => TokenKind::KwMut,
            "must" => TokenKind::KwMust,
            "never" => TokenKind::KwNever,
            "pub" => TokenKind::KwPub,
            "return" => TokenKind::KwReturn,
            "self" => TokenKind::KwSelfLower,
            "Self" => TokenKind::KwSelfUpper,
            "struct" => TokenKind::KwStruct,
            "take" => TokenKind::KwTake,
            "test" => TokenKind::KwTest,
            "throw" => TokenKind::KwThrow,
            "throws" => TokenKind::KwThrows,
            "trait" => TokenKind::KwTrait,
            "true" => TokenKind::KwTrue,
            "try" => TokenKind::KwTry,
            "type" => TokenKind::KwType,
            "union" => TokenKind::KwUnion,
            "use" => TokenKind::KwUse,
            "var" => TokenKind::KwVar,
            "where" => TokenKind::KwWhere,
            "while" => TokenKind::KwWhile,
            "with" => TokenKind::KwWith,
            _ => return None,
        })
    }

    /// Returns the source word for any identifier or keyword token (for HTML tag/attr names).
    pub fn as_html_word(&self) -> Option<&str> {
        Some(match self {
            TokenKind::Ident(s) => s.as_str(),
            TokenKind::KwAs => "as",
            TokenKind::KwBecome => "become",
            TokenKind::KwBreak => "break",
            TokenKind::KwCatch => "catch",
            TokenKind::KwCheck => "check",
            TokenKind::KwComptime => "comptime",
            TokenKind::KwConst => "const",
            TokenKind::KwContinue => "continue",
            TokenKind::KwCopy => "copy",
            TokenKind::KwDefer => "defer",
            TokenKind::KwDyn => "dyn",
            TokenKind::KwEffect => "effect",
            TokenKind::KwElse => "else",
            TokenKind::KwEnum => "enum",
            TokenKind::KwErrdefer => "errdefer",
            TokenKind::KwExtern => "extern",
            TokenKind::KwFalse => "false",
            TokenKind::KwFn => "fn",
            TokenKind::KwFor => "for",
            TokenKind::KwHandle => "handle",
            TokenKind::KwHandler => "handler",
            TokenKind::KwIf => "if",
            TokenKind::KwImpl => "impl",
            TokenKind::KwIn => "in",
            TokenKind::KwIs => "is",
            TokenKind::KwLet => "let",
            TokenKind::KwLoop => "loop",
            TokenKind::KwMatch => "match",
            TokenKind::KwMut => "mut",
            TokenKind::KwMust => "must",
            TokenKind::KwNever => "never",
            TokenKind::KwPub => "pub",
            TokenKind::KwReturn => "return",
            TokenKind::KwSelfLower => "self",
            TokenKind::KwSelfUpper => "Self",
            TokenKind::KwStruct => "struct",
            TokenKind::KwTake => "take",
            TokenKind::KwTest => "test",
            TokenKind::KwThrow => "throw",
            TokenKind::KwThrows => "throws",
            TokenKind::KwTrait => "trait",
            TokenKind::KwTrue => "true",
            TokenKind::KwTry => "try",
            TokenKind::KwType => "type",
            TokenKind::KwUnion => "union",
            TokenKind::KwUse => "use",
            TokenKind::KwVar => "var",
            TokenKind::KwWhere => "where",
            TokenKind::KwWhile => "while",
            TokenKind::KwWith => "with",
            _ => return None,
        })
    }

    /// Returns true if an open operator at the end of a line suppresses statement termination.
    pub fn suppresses_trailing_newline(&self) -> bool {
        matches!(
            self,
            TokenKind::Plus
                | TokenKind::Minus
                | TokenKind::Star
                | TokenKind::Slash
                | TokenKind::Percent
                | TokenKind::Amp
                | TokenKind::AmpAmp
                | TokenKind::Pipe
                | TokenKind::PipePipe
                | TokenKind::Caret
                | TokenKind::Eq
                | TokenKind::EqEq
                | TokenKind::BangEq
                | TokenKind::Lt
                | TokenKind::LtEq
                | TokenKind::Gt
                | TokenKind::GtEq
                | TokenKind::Shl
                | TokenKind::Shr
                | TokenKind::QuestQuest
                | TokenKind::Comma
                | TokenKind::Colon
                | TokenKind::Dot
                | TokenKind::DotDot
                | TokenKind::DotDotEq
                | TokenKind::Arrow
                | TokenKind::FatArrow
                | TokenKind::PlusEq
                | TokenKind::MinusEq
                | TokenKind::StarEq
                | TokenKind::SlashEq
                | TokenKind::PercentEq
                | TokenKind::AmpEq
                | TokenKind::PipeEq
                | TokenKind::CaretEq
                | TokenKind::ShlEq
                | TokenKind::ShrEq
        )
    }

    /// Returns true if this token starting a new line continues the prior statement.
    pub fn continues_from_newline(&self) -> bool {
        matches!(
            self,
            TokenKind::Dot
                | TokenKind::KwElse
                | TokenKind::KwCatch
                | TokenKind::KwWhere
                | TokenKind::KwWith
                | TokenKind::KwThrows
        ) || matches!(self, TokenKind::Ident(s) if matches!(s.as_str(), "requires" | "ensures" | "on_close"))
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Token {
    pub kind: TokenKind,
    pub span: Span,
    /// True if at least one unescaped newline appeared in trivia before this token.
    pub newline_before: bool,
}
