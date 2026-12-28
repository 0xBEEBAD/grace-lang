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

/// Formats `s` in bold when terminal color is enabled.
pub fn bold(s: str) -> str { __rt.cli_ansi_wrap("1", s) }
/// Formats `s` in dim/faint style when terminal color is enabled.
pub fn dim(s: str) -> str { __rt.cli_ansi_wrap("2", s) }
/// Formats `s` in red foreground when terminal color is enabled.
pub fn red(s: str) -> str { __rt.cli_ansi_wrap("31", s) }
/// Formats `s` in green foreground when terminal color is enabled.
pub fn green(s: str) -> str { __rt.cli_ansi_wrap("32", s) }
/// Formats `s` in yellow foreground when terminal color is enabled.
pub fn yellow(s: str) -> str { __rt.cli_ansi_wrap("33", s) }
/// Formats `s` in blue foreground when terminal color is enabled.
pub fn blue(s: str) -> str { __rt.cli_ansi_wrap("34", s) }
/// Formats `s` in magenta foreground when terminal color is enabled.
pub fn magenta(s: str) -> str { __rt.cli_ansi_wrap("35", s) }
/// Formats `s` in cyan foreground when terminal color is enabled.
pub fn cyan(s: str) -> str { __rt.cli_ansi_wrap("36", s) }
/// Formats `s` in gray foreground when terminal color is enabled.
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
