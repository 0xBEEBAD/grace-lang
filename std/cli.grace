//! Grace CLI Argument Parser & ANSI Terminal Styling (`std.cli`).
//!
//! Provides the `Cli` declarative flag/option/subcommand parser (with auto `--help`
//! and `--version` generation) plus TTY-aware ANSI color helpers honoring `NO_COLOR`.

/// Returns `true` if stdout is attached to an interactive terminal (TTY).
pub fn is_tty() -> bool {
    __rt.cli_term_is_tty()
}

/// Returns current terminal column width (defaults to 80 when not a TTY).
pub fn term_width() -> i64 {
    __rt.cli_term_width()
}

/// Returns `true` if ANSI colors should be emitted (honors `NO_COLOR` and `FORCE_COLOR`).
pub fn color_enabled() -> bool {
    __rt.cli_term_color_enabled()
}

/// Wraps `s` in ANSI SGR escape `code` when terminal color is enabled.
pub fn style(code: str, s: str) -> str {
    __rt.cli_ansi_wrap(code, s)
}

pub fn bold(s: str) -> str { __rt.cli_ansi_wrap("1", s) }
pub fn dim(s: str) -> str { __rt.cli_ansi_wrap("2", s) }
pub fn red(s: str) -> str { __rt.cli_ansi_wrap("31", s) }
pub fn green(s: str) -> str { __rt.cli_ansi_wrap("32", s) }
pub fn yellow(s: str) -> str { __rt.cli_ansi_wrap("33", s) }
pub fn blue(s: str) -> str { __rt.cli_ansi_wrap("34", s) }
pub fn magenta(s: str) -> str { __rt.cli_ansi_wrap("35", s) }
pub fn cyan(s: str) -> str { __rt.cli_ansi_wrap("36", s) }
pub fn gray(s: str) -> str { __rt.cli_ansi_wrap("90", s) }

/// Strips all ANSI CSI escape sequences from `s`.
pub fn strip_ansi(s: str) -> str {
    __rt.cli_ansi_strip(s)
}

/// Displays `label` and reads a single line from stdin.
pub fn prompt(label: str) -> str {
    __rt.cli_prompt(label)
}

/// Displays a yes/no prompt and returns the user's boolean choice.
pub fn confirm(label: str, default_yes: bool) -> bool {
    __rt.cli_confirm(label, default_yes)
}
