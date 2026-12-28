//! Grace CLI Argument Parser & ANSI Terminal Styling (`std.cli`).
//!
//! Provides the `Cli` declarative flag/option/subcommand parser (with auto `--help`
//! and `--version` generation) plus TTY-aware ANSI color helpers honoring `NO_COLOR`.

/// Returns `true` if stdout is attached to an interactive terminal (TTY).
pub fn term_is_tty() -> bool {
    cli.term_is_tty()
}

/// Returns current terminal column width (defaults to 80 when not a TTY).
pub fn term_width() -> i64 {
    cli.term_width()
}

/// Returns `true` if ANSI colors should be emitted (honors `NO_COLOR` and `FORCE_COLOR`).
pub fn term_color_enabled() -> bool {
    cli.term_color_enabled()
}

/// Wraps `s` in ANSI SGR escape `code` when terminal color is enabled.
pub fn ansi_style(code: str, s: str) -> str {
    cli.ansi_wrap(code, s)
}

pub fn ansi_bold(s: str) -> str { cli.ansi_wrap("1", s) }
pub fn ansi_dim(s: str) -> str { cli.ansi_wrap("2", s) }
pub fn ansi_red(s: str) -> str { cli.ansi_wrap("31", s) }
pub fn ansi_green(s: str) -> str { cli.ansi_wrap("32", s) }
pub fn ansi_yellow(s: str) -> str { cli.ansi_wrap("33", s) }
pub fn ansi_blue(s: str) -> str { cli.ansi_wrap("34", s) }
pub fn ansi_magenta(s: str) -> str { cli.ansi_wrap("35", s) }
pub fn ansi_cyan(s: str) -> str { cli.ansi_wrap("36", s) }
pub fn ansi_gray(s: str) -> str { cli.ansi_wrap("90", s) }

/// Strips all ANSI CSI escape sequences from `s`.
pub fn ansi_strip(s: str) -> str {
    cli.ansi_strip(s)
}

/// Displays `label` and reads a single line from stdin.
pub fn cli_prompt(label: str) -> str {
    cli.prompt(label)
}

/// Displays a yes/no prompt and returns the user's boolean choice.
pub fn cli_confirm(label: str, default_yes: bool) -> bool {
    cli.confirm(label, default_yes)
}
