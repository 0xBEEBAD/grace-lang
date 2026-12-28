//! Rich structured compiler diagnostics (ANSI human rendering + machine JSON).

use crate::span::{SourceMap, Span};
use std::fmt::Write as _;

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum Severity {
    Error,
    Warning,
    Note,
    Help,
}

impl Severity {
    pub fn as_str(self) -> &'static str {
        match self {
            Severity::Error => "error",
            Severity::Warning => "warning",
            Severity::Note => "note",
            Severity::Help => "help",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Label {
    pub span: Span,
    pub message: String,
    pub primary: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Diagnostic {
    pub severity: Severity,
    pub code: String,
    pub message: String,
    pub span: Span,
    pub labels: Vec<Label>,
    pub notes: Vec<String>,
    pub help: Option<String>,
}

impl Diagnostic {
    pub fn error(code: impl Into<String>, message: impl Into<String>, span: Span) -> Self {
        Self {
            severity: Severity::Error,
            code: code.into(),
            message: message.into(),
            span,
            labels: Vec::new(),
            notes: Vec::new(),
            help: None,
        }
    }

    pub fn warning(code: impl Into<String>, message: impl Into<String>, span: Span) -> Self {
        Self {
            severity: Severity::Warning,
            code: code.into(),
            message: message.into(),
            span,
            labels: Vec::new(),
            notes: Vec::new(),
            help: None,
        }
    }

    pub fn with_label(mut self, span: Span, msg: impl Into<String>) -> Self {
        self.labels.push(Label {
            span,
            message: msg.into(),
            primary: false,
        });
        self
    }

    pub fn with_primary_label(mut self, span: Span, msg: impl Into<String>) -> Self {
        self.labels.push(Label {
            span,
            message: msg.into(),
            primary: true,
        });
        self
    }

    pub fn with_note(mut self, note: impl Into<String>) -> Self {
        self.notes.push(note.into());
        self
    }

    pub fn with_help(mut self, help: impl Into<String>) -> Self {
        self.help = Some(help.into());
        self
    }

    pub fn render(&self, sources: &SourceMap, color: bool) -> String {
        let mut out = String::new();
        let (sev_col, reset, bold, cyan, dim) = if color {
            let c = match self.severity {
                Severity::Error => "\x1b[1;31m",
                Severity::Warning => "\x1b[1;33m",
                Severity::Note => "\x1b[1;36m",
                Severity::Help => "\x1b[1;32m",
            };
            (c, "\x1b[0m", "\x1b[1m", "\x1b[36m", "\x1b[2m")
        } else {
            ("", "", "", "", "")
        };

        let _ = writeln!(
            out,
            "{sev_col}{}[{}]{reset}: {bold}{}{reset}",
            self.severity.as_str(),
            self.code,
            self.message
        );

        let mut all_labels = Vec::new();
        if !self.span.is_dummy() || self.labels.is_empty() {
            if !self.labels.iter().any(|l| l.primary) {
                all_labels.push(Label {
                    span: self.span,
                    message: String::new(),
                    primary: true,
                });
            }
        }
        all_labels.extend(self.labels.iter().cloned());

        for label in &all_labels {
            if let Some(file) = sources.get(label.span.file) {
                let start_lc = file.line_col(label.span.start);
                let end_lc = file.line_col(label.span.end.max(label.span.start));
                let line_str = start_lc.line.to_string();
                let pad = " ".repeat(line_str.len());
                let _ = writeln!(
                    out,
                    "{pad} {cyan}-->{reset} {}:{}:{}",
                    file.name, start_lc.line, start_lc.col
                );
                let src_line = file.line_text(start_lc.line);
                let _ = writeln!(out, "{pad} {cyan}|{reset}");
                let _ = writeln!(out, "{cyan}{line_str} |{reset} {src_line}");
                let caret_offset = start_lc.col.saturating_sub(1);
                let caret_len = if end_lc.line == start_lc.line && end_lc.col > start_lc.col {
                    end_lc.col - start_lc.col
                } else {
                    1
                };
                let marker = if label.primary { '^' } else { '-' };
                let markers: String = std::iter::repeat(marker).take(caret_len).collect();
                let mcol = if label.primary { sev_col } else { cyan };
                let spaces = " ".repeat(caret_offset);
                if label.message.is_empty() {
                    let _ = writeln!(out, "{pad} {cyan}|{reset} {spaces}{mcol}{markers}{reset}");
                } else {
                    let _ = writeln!(
                        out,
                        "{pad} {cyan}|{reset} {spaces}{mcol}{markers} {}{reset}",
                        label.message
                    );
                }
            }
        }

        for note in &self.notes {
            let _ = writeln!(out, "  {dim}={reset} {bold}note{reset}: {note}");
        }
        if let Some(help) = &self.help {
            let _ = writeln!(out, "  {dim}={reset} {cyan}help{reset}: {help}");
        }

        out
    }

    pub fn to_json(&self, sources: &SourceMap) -> String {
        let (file_name, line, col) = if let Some(f) = sources.get(self.span.file) {
            let lc = f.line_col(self.span.start);
            (f.name.as_str(), lc.line, lc.col)
        } else {
            ("<unknown>", 0, 0)
        };
        let help_json = match &self.help {
            Some(h) => format!("\"{}\"", json_escape(h)),
            None => "null".to_string(),
        };
        format!(
            "{{\"severity\":\"{}\",\"code\":\"{}\",\"message\":\"{}\",\"file\":\"{}\",\"line\":{},\"col\":{},\"help\":{}}}",
            self.severity.as_str(),
            json_escape(&self.code),
            json_escape(&self.message),
            json_escape(file_name),
            line,
            col,
            help_json
        )
    }
}

/// Collector for compiler diagnostics.
#[derive(Clone, Debug, Default)]
pub struct DiagBag {
    pub diags: Vec<Diagnostic>,
}

impl DiagBag {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn push(&mut self, diag: Diagnostic) {
        self.diags.push(diag);
    }

    pub fn error(&mut self, code: impl Into<String>, msg: impl Into<String>, span: Span) {
        self.diags.push(Diagnostic::error(code, msg, span));
    }

    pub fn warning(&mut self, code: impl Into<String>, msg: impl Into<String>, span: Span) {
        self.diags.push(Diagnostic::warning(code, msg, span));
    }

    pub fn has_errors(&self) -> bool {
        self.diags.iter().any(|d| d.severity == Severity::Error)
    }

    pub fn error_count(&self) -> usize {
        self.diags
            .iter()
            .filter(|d| d.severity == Severity::Error)
            .count()
    }

    pub fn render_all(&self, sources: &SourceMap, color: bool) -> String {
        let mut out = String::new();
        for d in &self.diags {
            out.push_str(&d.render(sources, color));
        }
        out
    }

    pub fn to_json(&self, sources: &SourceMap) -> String {
        let items: Vec<String> = self.diags.iter().map(|d| d.to_json(sources)).collect();
        format!(
            "{{\"ok\":{},\"error_count\":{},\"diagnostics\":[{}]}}",
            !self.has_errors(),
            self.error_count(),
            items.join(",")
        )
    }
}

pub fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out
}
