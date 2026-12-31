// compiler/tokens.grace — Grace Token Kinds & SoA Token Stream Pools.

use std.str
use std.collections.{StrMap}

// Core literal & identifier tokens
pub const TK_EOF: i64 = 0
pub const TK_IDENT: i64 = 1
pub const TK_INT: i64 = 2
pub const TK_FLOAT: i64 = 3
pub const TK_CHAR: i64 = 4
pub const TK_BYTE: i64 = 5
pub const TK_STR: i64 = 6
pub const TK_INTERP: i64 = 7
pub const TK_BSTR: i64 = 8
pub const TK_CSTR: i64 = 9
pub const TK_TAGSTR: i64 = 10

// Reserved keywords (20..69)
pub const TK_AS: i64 = 20
pub const TK_BECOME: i64 = 21
pub const TK_BREAK: i64 = 22
pub const TK_CATCH: i64 = 23
pub const TK_CHECK: i64 = 24
pub const TK_COMPTIME: i64 = 25
pub const TK_CONST: i64 = 26
pub const TK_CONTINUE: i64 = 27
pub const TK_COPY: i64 = 28
pub const TK_DEFER: i64 = 29
pub const TK_DYN: i64 = 30
pub const TK_EFFECT: i64 = 31
pub const TK_ELSE: i64 = 32
pub const TK_ENUM: i64 = 33
pub const TK_ERRDEFER: i64 = 34
pub const TK_EXTERN: i64 = 35
pub const TK_FALSE: i64 = 36
pub const TK_FN: i64 = 37
pub const TK_FOR: i64 = 38
pub const TK_HANDLE: i64 = 39
pub const TK_HANDLER: i64 = 40
pub const TK_IF: i64 = 41
pub const TK_IMPL: i64 = 42
pub const TK_IN: i64 = 43
pub const TK_IS: i64 = 44
pub const TK_LET: i64 = 45
pub const TK_LOOP: i64 = 46
pub const TK_MATCH: i64 = 47
pub const TK_MUT: i64 = 48
pub const TK_MUST: i64 = 49
pub const TK_NEVER: i64 = 50
pub const TK_PUB: i64 = 51
pub const TK_RETURN: i64 = 52
pub const TK_SELF_LOWER: i64 = 53
pub const TK_SELF_UPPER: i64 = 54
pub const TK_STRUCT: i64 = 55
pub const TK_TAKE: i64 = 56
pub const TK_TEST: i64 = 57
pub const TK_THROW: i64 = 58
pub const TK_THROWS: i64 = 59
pub const TK_TRAIT: i64 = 60
pub const TK_TRUE: i64 = 61
pub const TK_TRY: i64 = 62
pub const TK_TYPE: i64 = 63
pub const TK_UNION: i64 = 64
pub const TK_USE: i64 = 65
pub const TK_VAR: i64 = 66
pub const TK_WHERE: i64 = 67
pub const TK_WHILE: i64 = 68
pub const TK_WITH: i64 = 69

// Delimiters & punctuation (80..135)
pub const TK_LPAREN: i64 = 80
pub const TK_RPAREN: i64 = 81
pub const TK_LBRACKET: i64 = 82
pub const TK_RBRACKET: i64 = 83
pub const TK_LBRACE: i64 = 84
pub const TK_RBRACE: i64 = 85
pub const TK_COMMA: i64 = 86
pub const TK_COLON: i64 = 87
pub const TK_SEMI: i64 = 88
pub const TK_DOT: i64 = 89
pub const TK_DOTDOT: i64 = 90
pub const TK_DOTDOTEQ: i64 = 91
pub const TK_ARROW: i64 = 92
pub const TK_FATARROW: i64 = 93
pub const TK_QUESTION: i64 = 94
pub const TK_QUESTQUEST: i64 = 95
pub const TK_AT: i64 = 96
pub const TK_ATBANG: i64 = 97
pub const TK_HASH: i64 = 98
pub const TK_PLUS: i64 = 99
pub const TK_MINUS: i64 = 100
pub const TK_STAR: i64 = 101
pub const TK_SLASH: i64 = 102
pub const TK_PERCENT: i64 = 103
pub const TK_AMP: i64 = 104
pub const TK_AMPAMP: i64 = 105
pub const TK_PIPE: i64 = 106
pub const TK_PIPEPIPE: i64 = 107
pub const TK_CARET: i64 = 108
pub const TK_TILDE: i64 = 109
pub const TK_BANG: i64 = 110
pub const TK_EQ: i64 = 111
pub const TK_EQEQ: i64 = 112
pub const TK_BANGEQ: i64 = 113
pub const TK_LT: i64 = 114
pub const TK_LTEQ: i64 = 115
pub const TK_GT: i64 = 116
pub const TK_GTEQ: i64 = 117
pub const TK_SHL: i64 = 118
pub const TK_SHR: i64 = 119
pub const TK_PLUSEQ: i64 = 120
pub const TK_MINUSEQ: i64 = 121
pub const TK_STAREQ: i64 = 122
pub const TK_SLASHEQ: i64 = 123
pub const TK_PERCENTEQ: i64 = 124
pub const TK_AMPEQ: i64 = 125
pub const TK_PIPEEQ: i64 = 126
pub const TK_CARETEQ: i64 = 127
pub const TK_SHLEQ: i64 = 128
pub const TK_SHREQ: i64 = 129
pub const TK_DOTDOTDOT: i64 = 130

// Global SoA Token Pools (zero per-token heap allocation!)
pub static mut g_tok_kind: Vec = 0
pub static mut g_tok_start: Vec = 0
pub static mut g_tok_end: Vec = 0
pub static mut g_tok_nl: Vec = 0
pub static mut g_tok_int: Vec = 0
pub static mut g_tok_text: StrVec = 0
pub static mut g_tok_tag: StrVec = 0
pub static mut g_kw_map: StrMap = 0
pub static mut g_tok_inited: i64 = 0

pub fn tok_init() {
    if g_tok_inited == 1 {
        g_tok_kind.clear()
        g_tok_start.clear()
        g_tok_end.clear()
        g_tok_nl.clear()
        g_tok_int.clear()
        g_tok_text.clear()
        g_tok_tag.clear()
        return
    }
    g_tok_kind = Vec.with_capacity(8192)
    g_tok_start = Vec.with_capacity(8192)
    g_tok_end = Vec.with_capacity(8192)
    g_tok_nl = Vec.with_capacity(8192)
    g_tok_int = Vec.with_capacity(8192)
    g_tok_text = StrVec.with_capacity(8192)
    g_tok_tag = StrVec.with_capacity(8192)

    g_kw_map = StrMap.with_capacity(128)
    g_kw_map.insert("as", TK_AS)
    g_kw_map.insert("become", TK_BECOME)
    g_kw_map.insert("break", TK_BREAK)
    g_kw_map.insert("catch", TK_CATCH)
    g_kw_map.insert("check", TK_CHECK)
    g_kw_map.insert("comptime", TK_COMPTIME)
    g_kw_map.insert("const", TK_CONST)
    g_kw_map.insert("continue", TK_CONTINUE)
    g_kw_map.insert("copy", TK_COPY)
    g_kw_map.insert("defer", TK_DEFER)
    g_kw_map.insert("dyn", TK_DYN)
    g_kw_map.insert("effect", TK_EFFECT)
    g_kw_map.insert("else", TK_ELSE)
    g_kw_map.insert("enum", TK_ENUM)
    g_kw_map.insert("errdefer", TK_ERRDEFER)
    g_kw_map.insert("extern", TK_EXTERN)
    g_kw_map.insert("false", TK_FALSE)
    g_kw_map.insert("fn", TK_FN)
    g_kw_map.insert("for", TK_FOR)
    g_kw_map.insert("handle", TK_HANDLE)
    g_kw_map.insert("handler", TK_HANDLER)
    g_kw_map.insert("if", TK_IF)
    g_kw_map.insert("impl", TK_IMPL)
    g_kw_map.insert("in", TK_IN)
    g_kw_map.insert("is", TK_IS)
    g_kw_map.insert("let", TK_LET)
    g_kw_map.insert("loop", TK_LOOP)
    g_kw_map.insert("match", TK_MATCH)
    g_kw_map.insert("mut", TK_MUT)
    g_kw_map.insert("must", TK_MUST)
    g_kw_map.insert("never", TK_NEVER)
    g_kw_map.insert("pub", TK_PUB)
    g_kw_map.insert("return", TK_RETURN)
    g_kw_map.insert("self", TK_SELF_LOWER)
    g_kw_map.insert("Self", TK_SELF_UPPER)
    g_kw_map.insert("struct", TK_STRUCT)
    g_kw_map.insert("take", TK_TAKE)
    g_kw_map.insert("test", TK_TEST)
    g_kw_map.insert("throw", TK_THROW)
    g_kw_map.insert("throws", TK_THROWS)
    g_kw_map.insert("trait", TK_TRAIT)
    g_kw_map.insert("true", TK_TRUE)
    g_kw_map.insert("try", TK_TRY)
    g_kw_map.insert("type", TK_TYPE)
    g_kw_map.insert("union", TK_UNION)
    g_kw_map.insert("use", TK_USE)
    g_kw_map.insert("var", TK_VAR)
    g_kw_map.insert("where", TK_WHERE)
    g_kw_map.insert("while", TK_WHILE)
    g_kw_map.insert("with", TK_WITH)
    g_tok_inited = 1
}

pub fn tok_push(kind: i64, start: i64, end_pos: i64, nl: i64, iv: i64, text: str, tag: str) {
    g_tok_kind.push(kind)
    g_tok_start.push(start)
    g_tok_end.push(end_pos)
    g_tok_nl.push(nl)
    g_tok_int.push(iv)
    g_tok_text.push(text)
    g_tok_tag.push(tag)
}

pub fn tok_count() -> i64 {
    g_tok_kind.len()
}

pub fn tok_keyword_or_ident(word: str) -> i64 {
    g_kw_map.get_or(word, TK_IDENT)
}

pub fn tok_is_html_word(kind: i64) -> bool {
    kind == TK_IDENT || (kind >= TK_AS && kind <= TK_WITH)
}

pub fn tok_suppresses_newline(kind: i64) -> bool {
    if kind >= TK_PLUS && kind <= TK_SHREQ && kind != TK_TILDE && kind != TK_BANG {
        return true
    }
    kind == TK_COMMA || kind == TK_COLON || kind == TK_DOT || kind == TK_DOTDOT ||
        kind == TK_DOTDOTEQ || kind == TK_ARROW || kind == TK_FATARROW || kind == TK_QUESTQUEST
}

pub fn tok_continues_from_newline(kind: i64, text: str) -> bool {
    if kind == TK_DOT || kind == TK_ELSE || kind == TK_CATCH || kind == TK_WHERE ||
        kind == TK_WITH || kind == TK_THROWS
    {
        return true
    }
    if kind == TK_IDENT {
        return str.eq(text, "requires") || str.eq(text, "ensures") || str.eq(text, "on_close")
    }
    false
}
