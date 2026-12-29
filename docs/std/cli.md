# `cli`

```grace
use cli
```

Grace CLI Argument Parser & ANSI Terminal Styling (`std.cli`).

Provides the `Cli` declarative flag/option/subcommand parser (with auto `--help`
and `--version` generation) plus TTY-aware ANSI color helpers honoring `NO_COLOR`.

## Types & Structs

### `Cli`

```grace
pub struct Cli
```

Declarative CLI argument, flag, option, and subcommand parser (RAII-freed at scope exit).

## Functions

### `is_tty`

```grace
pub fn is_tty() -> bool
```

Returns `true` if stdout is attached to an interactive terminal (TTY).

### `term_width`

```grace
pub fn term_width() -> i64
```

Returns current terminal column width (defaults to 80 when not a TTY).

### `color_enabled`

```grace
pub fn color_enabled() -> bool
```

Returns `true` if ANSI colors should be emitted (honors `NO_COLOR` and `FORCE_COLOR`).

### `style`

```grace
pub fn style(code: str, s: str) -> str
```

Wraps `s` in ANSI SGR escape `code` when terminal color is enabled.

### `bold`

```grace
pub fn bold(s: str) -> str
```

Formats `s` in bold when terminal color is enabled.

### `dim`

```grace
pub fn dim(s: str) -> str
```

Formats `s` in dim/faint style when terminal color is enabled.

### `red`

```grace
pub fn red(s: str) -> str
```

Formats `s` in red foreground when terminal color is enabled.

### `green`

```grace
pub fn green(s: str) -> str
```

Formats `s` in green foreground when terminal color is enabled.

### `yellow`

```grace
pub fn yellow(s: str) -> str
```

Formats `s` in yellow foreground when terminal color is enabled.

### `blue`

```grace
pub fn blue(s: str) -> str
```

Formats `s` in blue foreground when terminal color is enabled.

### `magenta`

```grace
pub fn magenta(s: str) -> str
```

Formats `s` in magenta foreground when terminal color is enabled.

### `cyan`

```grace
pub fn cyan(s: str) -> str
```

Formats `s` in cyan foreground when terminal color is enabled.

### `gray`

```grace
pub fn gray(s: str) -> str
```

Formats `s` in gray foreground when terminal color is enabled.

### `strip_ansi`

```grace
pub fn strip_ansi(s: str) -> str
```

Strips all ANSI CSI escape sequences from `s`.

### `prompt`

```grace
pub fn prompt(label: str) -> str
```

Displays `label` and reads a single line from stdin.

### `confirm`

```grace
pub fn confirm(label: str, default_yes: bool) -> bool
```

Displays a yes/no prompt and returns the user's boolean choice.

## Methods

### `Cli.new`

```grace
pub fn new(name: str, version: str, desc: str) -> Cli
```

Creates a new CLI parser with application `name`, `version`, and `description`.

### `Cli.flag`

```grace
pub fn flag(mut self, long_name: str, short_name: str, help: str)
```

Registers a boolean flag (`--long_name`, optional `-short_name`).

### `Cli.opt`

```grace
pub fn opt(mut self, long_name: str, short_name: str, default_val: str, help: str)
```

Registers a value-taking option (`--long_name <val>`) with `default_val`.

### `Cli.parse`

```grace
pub fn parse(mut self) -> bool
```

Parses process `sys.arg(...)` arguments; returns `true` on success.

### `Cli.parse_args`

```grace
pub fn parse_args(mut self, args: StrVec) -> bool
```

Parses an explicit `StrVec` of arguments (useful for unit tests).

### `Cli.has`

```grace
pub fn has(self, name: str) -> bool
```

Returns `true` if flag or option `name` was supplied on the command line.

### `Cli.get`

```grace
pub fn get(self, name: str) -> str
```

Returns string value of option `name` (or its default).

### `Cli.get_i64`

```grace
pub fn get_i64(self, name: str, default_val: i64) -> i64
```

Parses option `name` as `i64`, falling back to `default_val`.

### `Cli.pos_count`

```grace
pub fn pos_count(self) -> i64
```

Returns the number of positional arguments parsed.

### `Cli.pos`

```grace
pub fn pos(self, idx: i64) -> str
```

Returns positional argument at 0-based `idx`, or `""`.

### `Cli.subcommand`

```grace
pub fn subcommand(self) -> str
```

Returns the first positional argument (subcommand), or `""`.

### `Cli.wants_help`

```grace
pub fn wants_help(self) -> bool
```

Returns `true` if `-h` or `--help` was passed.

### `Cli.wants_version`

```grace
pub fn wants_version(self) -> bool
```

Returns `true` if `-V` or `--version` was passed.

### `Cli.help_text`

```grace
pub fn help_text(self) -> str
```

Renders formatted usage & option help text.

