//! Full UTF-8 lexer for Grace (GRACE.md §2 & §3.1).

use crate::diag::DiagBag;
use crate::span::{FileId, Span};
use crate::token::{StrPiece, Token, TokenKind};

pub struct Lexer<'a> {
    file: FileId,
    src: &'a str,
    bytes: &'a [u8],
    pos: usize,
    base_offset: usize,
    diags: &'a mut DiagBag,
}

impl<'a> Lexer<'a> {
    pub fn new(file: FileId, src: &'a str, diags: &'a mut DiagBag) -> Self {
        Self::with_offset(file, src, 0, diags)
    }

    pub fn with_offset(
        file: FileId,
        src: &'a str,
        base_offset: usize,
        diags: &'a mut DiagBag,
    ) -> Self {
        Self {
            file,
            src,
            bytes: src.as_bytes(),
            pos: 0,
            base_offset,
            diags,
        }
    }

    pub fn lex_all(mut self) -> Vec<Token> {
        let mut tokens = Vec::new();
        // Reject UTF-8 BOM
        if self.bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
            self.diags.error(
                "invalid_bom",
                "UTF-8 byte order mark (BOM) is not allowed at start of file",
                self.span(0, 3),
            );
            self.pos = 3;
        }
        loop {
            let nl = self.skip_trivia(&mut tokens);
            if self.pos >= self.bytes.len() {
                tokens.push(Token {
                    kind: TokenKind::Eof,
                    span: self.span(self.pos, self.pos),
                    newline_before: nl,
                });
                break;
            }
            if let Some(tok) = self.next_token(nl) {
                tokens.push(tok);
            }
        }
        tokens
    }

    #[inline]
    fn span(&self, start: usize, end: usize) -> Span {
        Span::new(
            self.file,
            (self.base_offset + start) as u32,
            (self.base_offset + end) as u32,
        )
    }

    #[inline]
    fn peek(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied()
    }

    #[inline]
    fn peek_at(&self, offset: usize) -> Option<u8> {
        self.bytes.get(self.pos + offset).copied()
    }

    #[inline]
    fn peek_char(&self) -> Option<char> {
        self.src[self.pos..].chars().next()
    }

    #[inline]
    fn bump_char(&mut self) -> Option<char> {
        let c = self.peek_char()?;
        self.pos += c.len_utf8();
        Some(c)
    }

    fn skip_trivia(&mut self, tokens: &mut Vec<Token>) -> bool {
        let mut saw_nl = false;
        loop {
            match self.peek() {
                Some(b' ' | b'\t' | b'\r') => {
                    self.pos += 1;
                }
                Some(b'\n') => {
                    saw_nl = true;
                    self.pos += 1;
                }
                Some(b'/') if self.peek_at(1) == Some(b'/') => {
                    let start = self.pos;
                    let is_doc = self.peek_at(2) == Some(b'/') && self.peek_at(3) != Some(b'/');
                    let is_mod_doc = self.peek_at(2) == Some(b'!');
                    self.pos += 2;
                    if is_doc || is_mod_doc {
                        self.pos += 1;
                    }
                    let text_start = self.pos;
                    while let Some(b) = self.peek() {
                        if b == b'\n' {
                            break;
                        }
                        self.pos += 1;
                    }
                    let text = self.src[text_start..self.pos]
                        .trim_end_matches('\r')
                        .strip_prefix(' ')
                        .unwrap_or(self.src[text_start..self.pos].trim_end_matches('\r'))
                        .to_string();
                    if is_doc {
                        tokens.push(Token {
                            kind: TokenKind::DocComment(text),
                            span: self.span(start, self.pos),
                            newline_before: saw_nl,
                        });
                        saw_nl = false;
                    } else if is_mod_doc {
                        tokens.push(Token {
                            kind: TokenKind::ModuleDoc(text),
                            span: self.span(start, self.pos),
                            newline_before: saw_nl,
                        });
                        saw_nl = false;
                    }
                }
                Some(b'/') if self.peek_at(1) == Some(b'*') => {
                    let start = self.pos;
                    self.pos += 2;
                    let mut depth = 1usize;
                    while depth > 0 && self.pos < self.bytes.len() {
                        if self.peek() == Some(b'/') && self.peek_at(1) == Some(b'*') {
                            depth += 1;
                            self.pos += 2;
                        } else if self.peek() == Some(b'*') && self.peek_at(1) == Some(b'/') {
                            depth -= 1;
                            self.pos += 2;
                        } else {
                            if self.peek() == Some(b'\n') {
                                saw_nl = true;
                            }
                            self.pos += 1;
                        }
                    }
                    if depth > 0 {
                        self.diags.error(
                            "unterminated_comment",
                            "unterminated block comment",
                            self.span(start, self.pos),
                        );
                    }
                }
                _ => break,
            }
        }
        saw_nl
    }

    fn next_token(&mut self, nl: bool) -> Option<Token> {
        let start = self.pos;
        let b = self.peek()?;

        // Numbers
        if b.is_ascii_digit() {
            return Some(self.lex_number(start, nl));
        }

        // String literal
        if b == b'"' {
            return Some(self.lex_string(start, nl, None));
        }

        // Char literal
        if b == b'\'' {
            return Some(self.lex_char(start, nl, false));
        }

        // Raw identifier `r#ident`, raw string `r"..."` / `r#"..."#`, byte/C literals, tagged strings, or identifiers
        if is_ident_start(self.peek_char()?) {
            return Some(self.lex_ident_or_prefixed(start, nl));
        }

        // Punctuation & operators
        self.pos += 1;
        let kind = match b {
            b'(' => TokenKind::LParen,
            b')' => TokenKind::RParen,
            b'[' => TokenKind::LBracket,
            b']' => TokenKind::RBracket,
            b'{' => TokenKind::LBrace,
            b'}' => TokenKind::RBrace,
            b',' => TokenKind::Comma,
            b':' => TokenKind::Colon,
            b';' => TokenKind::Semi,
            b'~' => TokenKind::Tilde,
            b'#' => TokenKind::Hash,
            b'@' => {
                if self.peek() == Some(b'!') {
                    self.pos += 1;
                    TokenKind::AtBang
                } else {
                    TokenKind::At
                }
            }
            b'.' => {
                if self.peek() == Some(b'.') {
                    self.pos += 1;
                    if self.peek() == Some(b'=') {
                        self.pos += 1;
                        TokenKind::DotDotEq
                    } else {
                        TokenKind::DotDot
                    }
                } else {
                    TokenKind::Dot
                }
            }
            b'?' => {
                if self.peek() == Some(b'?') {
                    self.pos += 1;
                    TokenKind::QuestQuest
                } else {
                    TokenKind::Question
                }
            }
            b'+' => {
                if self.peek() == Some(b'=') {
                    self.pos += 1;
                    TokenKind::PlusEq
                } else {
                    TokenKind::Plus
                }
            }
            b'-' => {
                if self.peek() == Some(b'>') {
                    self.pos += 1;
                    TokenKind::Arrow
                } else if self.peek() == Some(b'=') {
                    self.pos += 1;
                    TokenKind::MinusEq
                } else {
                    TokenKind::Minus
                }
            }
            b'*' => {
                if self.peek() == Some(b'=') {
                    self.pos += 1;
                    TokenKind::StarEq
                } else {
                    TokenKind::Star
                }
            }
            b'/' => {
                if self.peek() == Some(b'=') {
                    self.pos += 1;
                    TokenKind::SlashEq
                } else {
                    TokenKind::Slash
                }
            }
            b'%' => {
                if self.peek() == Some(b'=') {
                    self.pos += 1;
                    TokenKind::PercentEq
                } else {
                    TokenKind::Percent
                }
            }
            b'&' => {
                if self.peek() == Some(b'&') {
                    self.pos += 1;
                    TokenKind::AmpAmp
                } else if self.peek() == Some(b'=') {
                    self.pos += 1;
                    TokenKind::AmpEq
                } else {
                    TokenKind::Amp
                }
            }
            b'|' => {
                if self.peek() == Some(b'|') {
                    self.pos += 1;
                    TokenKind::PipePipe
                } else if self.peek() == Some(b'=') {
                    self.pos += 1;
                    TokenKind::PipeEq
                } else {
                    TokenKind::Pipe
                }
            }
            b'^' => {
                if self.peek() == Some(b'=') {
                    self.pos += 1;
                    TokenKind::CaretEq
                } else {
                    TokenKind::Caret
                }
            }
            b'!' => {
                if self.peek() == Some(b'=') {
                    self.pos += 1;
                    TokenKind::BangEq
                } else {
                    TokenKind::Bang
                }
            }
            b'=' => {
                if self.peek() == Some(b'=') {
                    self.pos += 1;
                    TokenKind::EqEq
                } else if self.peek() == Some(b'>') {
                    self.pos += 1;
                    TokenKind::FatArrow
                } else {
                    TokenKind::Eq
                }
            }
            b'<' => {
                if self.peek() == Some(b'<') {
                    self.pos += 1;
                    if self.peek() == Some(b'=') {
                        self.pos += 1;
                        TokenKind::ShlEq
                    } else {
                        TokenKind::Shl
                    }
                } else if self.peek() == Some(b'=') {
                    self.pos += 1;
                    TokenKind::LtEq
                } else {
                    TokenKind::Lt
                }
            }
            b'>' => {
                if self.peek() == Some(b'>') {
                    self.pos += 1;
                    if self.peek() == Some(b'=') {
                        self.pos += 1;
                        TokenKind::ShrEq
                    } else {
                        TokenKind::Shr
                    }
                } else if self.peek() == Some(b'=') {
                    self.pos += 1;
                    TokenKind::GtEq
                } else {
                    TokenKind::Gt
                }
            }
            _ => {
                self.pos = start;
                let bad = self.bump_char().unwrap_or('\0');
                self.diags.error(
                    "unexpected_char",
                    format!("unexpected character `{bad}`"),
                    self.span(start, self.pos),
                );
                return None;
            }
        };

        Some(Token {
            kind,
            span: self.span(start, self.pos),
            newline_before: nl,
        })
    }

    fn lex_ident_or_prefixed(&mut self, start: usize, nl: bool) -> Token {
        // Check `r#ident` or `r#"..."#` / `r"..."`
        if self.peek() == Some(b'r') {
            if self.peek_at(1) == Some(b'"') {
                self.pos += 1;
                return self.lex_raw_string(start, nl, 0, None);
            }
            if self.peek_at(1) == Some(b'#') {
                // Count hashes
                let mut hashes = 0usize;
                while self.peek_at(1 + hashes) == Some(b'#') {
                    hashes += 1;
                }
                if self.peek_at(1 + hashes) == Some(b'"') {
                    self.pos += 1 + hashes;
                    return self.lex_raw_string(start, nl, hashes, None);
                }
                if hashes == 1 {
                    // Raw identifier `r#keyword`
                    self.pos += 2;
                    let id_start = self.pos;
                    while let Some(c) = self.peek_char() {
                        if is_ident_continue(c) {
                            self.pos += c.len_utf8();
                        } else {
                            break;
                        }
                    }
                    let name = self.src[id_start..self.pos].to_string();
                    if name.is_empty() {
                        self.diags.error(
                            "invalid_raw_ident",
                            "expected identifier after `r#`",
                            self.span(start, self.pos),
                        );
                    }
                    return Token {
                        kind: TokenKind::Ident(name),
                        span: self.span(start, self.pos),
                        newline_before: nl,
                    };
                }
            }
        }

        // Check `b'...'` and `b"..."`
        if self.peek() == Some(b'b') {
            if self.peek_at(1) == Some(b'\'') {
                self.pos += 1;
                return self.lex_char(start, nl, true);
            }
            if self.peek_at(1) == Some(b'"') {
                self.pos += 1;
                return self.lex_byte_string(start, nl);
            }
        }

        // Check `c"..."`
        if self.peek() == Some(b'c') && self.peek_at(1) == Some(b'"') {
            self.pos += 1;
            return self.lex_c_string(start, nl);
        }

        // Read identifier
        while let Some(c) = self.peek_char() {
            if is_ident_continue(c) {
                self.pos += c.len_utf8();
            } else {
                break;
            }
        }
        let ident = &self.src[start..self.pos];

        // Tagged literal `tag"..."` or `tag"""..."""` (no space between ident and `"`)
        if self.peek() == Some(b'"') && TokenKind::keyword_from_str(ident).is_none() {
            let tag = ident.to_string();
            return self.lex_string(start, nl, Some(tag));
        }

        let kind =
            TokenKind::keyword_from_str(ident).unwrap_or_else(|| TokenKind::Ident(ident.to_string()));
        Token {
            kind,
            span: self.span(start, self.pos),
            newline_before: nl,
        }
    }

    fn lex_number(&mut self, start: usize, nl: bool) -> Token {
        let mut radix = 10u32;
        if self.peek() == Some(b'0') {
            match self.peek_at(1) {
                Some(b'x' | b'X') => {
                    radix = 16;
                    self.pos += 2;
                }
                Some(b'o' | b'O') => {
                    radix = 8;
                    self.pos += 2;
                }
                Some(b'b' | b'B') => {
                    radix = 2;
                    self.pos += 2;
                }
                _ => {}
            }
        }

        let digits_start = self.pos;
        while let Some(b) = self.peek() {
            let ok = match radix {
                2 => matches!(b, b'0' | b'1' | b'_'),
                8 => matches!(b, b'0'..=b'7' | b'_'),
                10 => b.is_ascii_digit() || b == b'_',
                16 => b.is_ascii_hexdigit() || b == b'_',
                _ => false,
            };
            if ok {
                self.pos += 1;
            } else {
                break;
            }
        }

        let mut is_float = false;
        // Decimal fractional part: ONLY when `.` is followed by an ASCII digit!
        // This guarantees `40.ms`, `0..10`, and `1.to_f64()` lex as int + `.` / `..`!
        if radix == 10
            && self.peek() == Some(b'.')
            && self.peek_at(1).is_some_and(|c| c.is_ascii_digit())
        {
            is_float = true;
            self.pos += 1;
            while let Some(b) = self.peek() {
                if b.is_ascii_digit() || b == b'_' {
                    self.pos += 1;
                } else {
                    break;
                }
            }
        }

        // Exponent
        if radix == 10 && matches!(self.peek(), Some(b'e' | b'E')) {
            is_float = true;
            self.pos += 1;
            if matches!(self.peek(), Some(b'+' | b'-')) {
                self.pos += 1;
            }
            while let Some(b) = self.peek() {
                if b.is_ascii_digit() || b == b'_' {
                    self.pos += 1;
                } else {
                    break;
                }
            }
        }

        let num_end = self.pos;
        let suffix_start = self.pos;
        if let Some(c) = self.peek_char() {
            if is_ident_start(c) {
                while let Some(c) = self.peek_char() {
                    if is_ident_continue(c) {
                        self.pos += c.len_utf8();
                    } else {
                        break;
                    }
                }
            }
        }

        let suffix = if self.pos > suffix_start {
            Some(self.src[suffix_start..self.pos].to_string())
        } else {
            None
        };

        if let Some(ref sfx) = suffix {
            if matches!(sfx.as_str(), "f16" | "f32" | "f64") && radix == 10 {
                is_float = true;
            }
        }

        let raw = self.src[start..self.pos].to_string();
        if is_float {
            let clean: String = self.src[start..num_end]
                .chars()
                .filter(|&c| c != '_')
                .collect();
            let value = clean.parse::<f64>().unwrap_or_else(|_| {
                self.diags.error(
                    "invalid_float_literal",
                    format!("invalid float literal `{raw}`"),
                    self.span(start, self.pos),
                );
                0.0
            });
            Token {
                kind: TokenKind::FloatLit { raw, value, suffix },
                span: self.span(start, self.pos),
                newline_before: nl,
            }
        } else {
            let clean: String = self.src[digits_start..num_end]
                .chars()
                .filter(|&c| c != '_')
                .collect();
            let value = if clean.is_empty() {
                self.diags.error(
                    "invalid_int_literal",
                    format!("missing digits in integer literal `{raw}`"),
                    self.span(start, self.pos),
                );
                0
            } else {
                i128::from_str_radix(&clean, radix).unwrap_or_else(|_| {
                    self.diags.error(
                        "literal_out_of_range",
                        format!("integer literal `{raw}` out of range"),
                        self.span(start, self.pos),
                    );
                    0
                })
            };
            if let Some(ref sfx) = suffix {
                if !matches!(
                    sfx.as_str(),
                    "i8" | "i16"
                        | "i32"
                        | "i64"
                        | "i128"
                        | "isize"
                        | "u8"
                        | "u16"
                        | "u32"
                        | "u64"
                        | "u128"
                        | "usize"
                ) {
                    self.diags.error(
                        "invalid_numeric_suffix",
                        format!("unknown integer suffix `{sfx}`"),
                        self.span(suffix_start, self.pos),
                    );
                }
            }
            Token {
                kind: TokenKind::IntLit { raw, value, suffix },
                span: self.span(start, self.pos),
                newline_before: nl,
            }
        }
    }

    fn lex_char(&mut self, start: usize, nl: bool, is_byte: bool) -> Token {
        self.pos += 1; // opening `'`
        let ch = match self.peek() {
            Some(b'\\') => self.lex_escape(is_byte),
            Some(b'\'') => {
                self.diags.error(
                    "empty_char_literal",
                    "empty character literal",
                    self.span(start, self.pos + 1),
                );
                '\0'
            }
            Some(_) => self.bump_char().unwrap_or('\0'),
            None => {
                self.diags.error(
                    "unterminated_char",
                    "unterminated character literal",
                    self.span(start, self.pos),
                );
                '\0'
            }
        };
        if self.peek() == Some(b'\'') {
            self.pos += 1;
        } else {
            self.diags.error(
                "unterminated_char",
                "expected closing `'` in character literal",
                self.span(start, self.pos),
            );
        }
        if is_byte {
            if (ch as u32) > 0xFF {
                self.diags.error(
                    "invalid_byte_literal",
                    "byte literal must be an ASCII/byte value (0..=255)",
                    self.span(start, self.pos),
                );
            }
            Token {
                kind: TokenKind::ByteLit(ch as u8),
                span: self.span(start, self.pos),
                newline_before: nl,
            }
        } else {
            Token {
                kind: TokenKind::CharLit(ch),
                span: self.span(start, self.pos),
                newline_before: nl,
            }
        }
    }

    fn lex_escape(&mut self, byte_mode: bool) -> char {
        let esc_start = self.pos;
        self.pos += 1; // skip `\`
        match self.bump_char() {
            Some('n') => '\n',
            Some('r') => '\r',
            Some('t') => '\t',
            Some('\\') => '\\',
            Some('"') => '"',
            Some('\'') => '\'',
            Some('0') => '\0',
            Some('x') => {
                let h1 = self.bump_char().and_then(|c| c.to_digit(16));
                let h2 = self.bump_char().and_then(|c| c.to_digit(16));
                match (h1, h2) {
                    (Some(a), Some(b)) => char::from(((a << 4) | b) as u8),
                    _ => {
                        self.diags.error(
                            "invalid_escape",
                            "expected two hex digits after `\\x`",
                            self.span(esc_start, self.pos),
                        );
                        '\0'
                    }
                }
            }
            Some('u') if !byte_mode => {
                if self.peek() != Some(b'{') {
                    self.diags.error(
                        "invalid_escape",
                        "expected `{` after `\\u`",
                        self.span(esc_start, self.pos),
                    );
                    return '\0';
                }
                self.pos += 1;
                let hex_start = self.pos;
                while let Some(b) = self.peek() {
                    if b.is_ascii_hexdigit() || b == b'_' {
                        self.pos += 1;
                    } else {
                        break;
                    }
                }
                let hex: String = self.src[hex_start..self.pos]
                    .chars()
                    .filter(|&c| c != '_')
                    .collect();
                if self.peek() == Some(b'}') {
                    self.pos += 1;
                } else {
                    self.diags.error(
                        "invalid_escape",
                        "expected `}` to close unicode escape",
                        self.span(esc_start, self.pos),
                    );
                }
                u32::from_str_radix(&hex, 16)
                    .ok()
                    .and_then(char::from_u32)
                    .unwrap_or_else(|| {
                        self.diags.error(
                            "invalid_unicode_escape",
                            format!("invalid Unicode scalar value `\\u{{{hex}}}`"),
                            self.span(esc_start, self.pos),
                        );
                        '\u{FFFD}'
                    })
            }
            other => {
                self.diags.error(
                    "invalid_escape",
                    format!("unknown escape sequence `\\{}`", other.unwrap_or('?')),
                    self.span(esc_start, self.pos),
                );
                '\0'
            }
        }
    }

    fn lex_raw_string(&mut self, start: usize, nl: bool, hashes: usize, tag: Option<String>) -> Token {
        self.pos += 1; // opening `"`
        let content_start = self.pos;
        while self.pos < self.bytes.len() {
            if self.peek() == Some(b'"') {
                let mut ok = true;
                for h in 0..hashes {
                    if self.peek_at(1 + h) != Some(b'#') {
                        ok = false;
                        break;
                    }
                }
                if ok {
                    let content_end = self.pos;
                    self.pos += 1 + hashes;
                    let text = self.src[content_start..content_end].to_string();
                    let kind = match tag {
                        Some(t) => TokenKind::TaggedStr {
                            tag: t,
                            pieces: vec![StrPiece::Literal(text)],
                        },
                        None => TokenKind::StrLit(text),
                    };
                    return Token {
                        kind,
                        span: self.span(start, self.pos),
                        newline_before: nl,
                    };
                }
            }
            self.pos += 1;
        }
        self.diags.error(
            "unterminated_string",
            "unterminated raw string literal",
            self.span(start, self.pos),
        );
        Token {
            kind: TokenKind::StrLit(String::new()),
            span: self.span(start, self.pos),
            newline_before: nl,
        }
    }

    fn lex_byte_string(&mut self, start: usize, nl: bool) -> Token {
        self.pos += 1; // opening `"`
        let mut out = Vec::new();
        while self.pos < self.bytes.len() {
            match self.peek() {
                Some(b'"') => {
                    self.pos += 1;
                    return Token {
                        kind: TokenKind::ByteStrLit(out),
                        span: self.span(start, self.pos),
                        newline_before: nl,
                    };
                }
                Some(b'\\') => {
                    let c = self.lex_escape(true);
                    out.push(c as u8);
                }
                Some(b) => {
                    self.pos += 1;
                    out.push(b);
                }
                None => break,
            }
        }
        self.diags.error(
            "unterminated_string",
            "unterminated byte string literal",
            self.span(start, self.pos),
        );
        Token {
            kind: TokenKind::ByteStrLit(out),
            span: self.span(start, self.pos),
            newline_before: nl,
        }
    }

    fn lex_c_string(&mut self, start: usize, nl: bool) -> Token {
        self.pos += 1; // opening `"`
        let mut out = String::new();
        while self.pos < self.bytes.len() {
            match self.peek() {
                Some(b'"') => {
                    self.pos += 1;
                    return Token {
                        kind: TokenKind::CStrLit(out),
                        span: self.span(start, self.pos),
                        newline_before: nl,
                    };
                }
                Some(b'\\') => {
                    let c = self.lex_escape(false);
                    if c == '\0' {
                        self.diags.error(
                            "interior_nul",
                            "C string literal cannot contain an interior NUL byte",
                            self.span(start, self.pos),
                        );
                    } else {
                        out.push(c);
                    }
                }
                Some(_) => {
                    if let Some(c) = self.bump_char() {
                        out.push(c);
                    }
                }
                None => break,
            }
        }
        self.diags.error(
            "unterminated_string",
            "unterminated C string literal",
            self.span(start, self.pos),
        );
        Token {
            kind: TokenKind::CStrLit(out),
            span: self.span(start, self.pos),
            newline_before: nl,
        }
    }

    fn lex_string(&mut self, start: usize, nl: bool, tag: Option<String>) -> Token {
        let is_block = self.peek() == Some(b'"')
            && self.peek_at(1) == Some(b'"')
            && self.peek_at(2) == Some(b'"');

        if is_block {
            self.pos += 3;
            // Require/strip initial newline
            if self.peek() == Some(b'\r') && self.peek_at(1) == Some(b'\n') {
                self.pos += 2;
            } else if self.peek() == Some(b'\n') {
                self.pos += 1;
            }
        } else {
            self.pos += 1;
        }

        let mut pieces: Vec<StrPiece> = Vec::new();
        let mut cur = String::new();
        let mut has_interp = false;
        let mut closed = false;

        while self.pos < self.bytes.len() {
            if is_block {
                if self.peek() == Some(b'"')
                    && self.peek_at(1) == Some(b'"')
                    && self.peek_at(2) == Some(b'"')
                {
                    self.pos += 3;
                    closed = true;
                    break;
                }
            } else if self.peek() == Some(b'"') {
                self.pos += 1;
                closed = true;
                break;
            } else if self.peek() == Some(b'\n') {
                self.diags.error(
                    "unterminated_string",
                    "unterminated string literal (use `\"\"\"` for multi-line strings)",
                    self.span(start, self.pos),
                );
                closed = true;
                break;
            }

            match self.peek() {
                Some(b'\\') => {
                    // For `re"..."` tagged literals, preserve regex backslashes verbatim!
                    if tag.as_deref() == Some("re") {
                        self.pos += 1;
                        cur.push('\\');
                        if let Some(c) = self.bump_char() {
                            cur.push(c);
                        }
                    } else {
                        let c = self.lex_escape(false);
                        cur.push(c);
                    }
                }
                Some(b'$') if tag.as_deref() != Some("re") => {
                    if self.peek_at(1) == Some(b'$') {
                        self.pos += 2;
                        cur.push('$');
                    } else if self.peek_at(1) == Some(b'{') {
                        if !cur.is_empty() {
                            pieces.push(StrPiece::Literal(std::mem::take(&mut cur)));
                        }
                        has_interp = true;
                        self.pos += 2; // skip `${`
                        let expr_start = self.pos;
                        let mut depth = 1usize;
                        let mut in_str = false;
                        while self.pos < self.bytes.len() && depth > 0 {
                            let ch = self.bytes[self.pos];
                            if in_str {
                                if ch == b'\\' {
                                    self.pos += 2;
                                    continue;
                                }
                                if ch == b'"' {
                                    in_str = false;
                                }
                                self.pos += 1;
                            } else {
                                match ch {
                                    b'"' => {
                                        in_str = true;
                                        self.pos += 1;
                                    }
                                    b'{' => {
                                        depth += 1;
                                        self.pos += 1;
                                    }
                                    b'}' => {
                                        depth -= 1;
                                        if depth == 0 {
                                            let expr_end = self.pos;
                                            self.pos += 1;
                                            pieces.push(StrPiece::Expr {
                                                src: self.src[expr_start..expr_end].to_string(),
                                                span: self.span(expr_start, expr_end),
                                            });
                                        } else {
                                            self.pos += 1;
                                        }
                                    }
                                    _ => self.pos += 1,
                                }
                            }
                        }
                        if depth > 0 {
                            self.diags.error(
                                "unterminated_interpolation",
                                "unterminated `${...}` string interpolation",
                                self.span(expr_start, self.pos),
                            );
                        }
                    } else if self
                        .src
                        .get(self.pos + 1..)
                        .and_then(|s| s.chars().next())
                        .is_some_and(is_ident_start)
                    {
                        if !cur.is_empty() {
                            pieces.push(StrPiece::Literal(std::mem::take(&mut cur)));
                        }
                        has_interp = true;
                        self.pos += 1; // skip `$`
                        let id_start = self.pos;
                        while let Some(c) = self.peek_char() {
                            if is_ident_continue(c) {
                                self.pos += c.len_utf8();
                            } else {
                                break;
                            }
                        }
                        let id = self.src[id_start..self.pos].to_string();
                        pieces.push(StrPiece::Expr {
                            src: id,
                            span: self.span(id_start, self.pos),
                        });
                    } else {
                        self.pos += 1;
                        cur.push('$');
                    }
                }
                Some(_) => {
                    if let Some(c) = self.bump_char() {
                        cur.push(c);
                    }
                }
                None => break,
            }
        }

        if !closed {
            self.diags.error(
                "unterminated_string",
                "unterminated string literal",
                self.span(start, self.pos),
            );
        }

        if is_block {
            // Strip closing indentation from block string literals
            if !has_interp {
                cur = dedent_block_string(&cur);
            }
        }

        if !cur.is_empty() || pieces.is_empty() {
            pieces.push(StrPiece::Literal(cur));
        }

        let kind = match tag {
            Some(t) => TokenKind::TaggedStr { tag: t, pieces },
            None if !has_interp => {
                let s = match pieces.into_iter().next() {
                    Some(StrPiece::Literal(s)) => s,
                    _ => String::new(),
                };
                TokenKind::StrLit(s)
            }
            None => TokenKind::InterpStr(pieces),
        };

        Token {
            kind,
            span: self.span(start, self.pos),
            newline_before: nl,
        }
    }
}

fn dedent_block_string(s: &str) -> String {
    // Strip common leading spaces determined by the closing line's indentation
    let mut lines: Vec<&str> = s.split('\n').collect();
    let indent = if let Some(last) = lines.last() {
        if last.chars().all(|c| c == ' ' || c == '\t') {
            let n = last.len();
            lines.pop();
            n
        } else {
            0
        }
    } else {
        0
    };
    lines
        .into_iter()
        .map(|l| {
            let trimmed = l.trim_end_matches('\r');
            let strip = indent.min(trimmed.bytes().take_while(|&b| b == b' ' || b == b'\t').count());
            &trimmed[strip..]
        })
        .collect::<Vec<_>>()
        .join("\n")
}

#[inline]
pub fn is_ident_start(c: char) -> bool {
    c == '_' || c.is_alphabetic()
}

#[inline]
pub fn is_ident_continue(c: char) -> bool {
    c == '_' || c.is_alphanumeric()
}
