// examples/cli_grep_tool.grace — Fast Native Regex Search & Code Stats CLI (`ggrep`).
//
// Demonstrates day-to-day CLI development in Grace:
// - `Cli` declarative flag/option parser with auto `--help` & `--version`
// - `Regex` extended POSIX regex matching
// - `fs_walk_dir` + `fs_glob_match` recursive filtered file scanning
// - `for path in files` & `for line in lines` collection loops
// - TTY-aware ANSI colors (honoring `NO_COLOR`)
// - Run: `grace run examples/cli_grep_tool.grace -- -g "*.grace" -n "pub fn" std`

use std.str
use std.fs
use std.sys
use std.cli
use std.regex

fn main() -> i64 {
    var cli = Cli.new("ggrep", "0.2.1", "Fast native regex file search written in Grace")
    cli.opt("glob", "g", "*", "Filter filenames by glob pattern (e.g. '*.grace')")
    cli.flag("line-number", "n", "Show 1-based line numbers")
    cli.flag("count", "c", "Print only total match count per file")
    cli.flag("files-only", "l", "Print only matching file paths")
    let _ = cli.parse()

    if cli.wants_help() {
        print(cli.help_text())
        return 0
    }
    if cli.wants_version() {
        println("ggrep 0.2.1")
        return 0
    }
    if cli.pos_count() < 1 {
        eprintln(ansi_red("error:") + " missing search pattern (try --help)")
        return 2
    }

    let pattern = cli.pos(0)
    let root = cli.pos(1) ?? "."
    let glob = cli.get("glob")
    let show_nums = cli.has("line-number")
    let count_only = cli.has("count")
    let files_only = cli.has("files-only")

    let re = Regex.compile(pattern)
    if !re.is_valid() {
        eprintln(ansi_red("error:") + " invalid regex pattern: " + pattern)
        return 2
    }

    // If invoked with only a pattern and piped stdin, search stdin directly (UNIX filter mode)
    if cli.pos_count() == 1 && !term_is_tty() {
        let stdin_text = sys_read_stdin_all()
        var hits: i64 = 0
        var lineno: i64 = 0
        for line in stdin_text.lines() {
            lineno += 1
            if re.is_match(line) {
                hits += 1
                if !count_only && !files_only {
                    if show_nums {
                        println(ansi_green(i64_to_str(lineno)) + ":" + line)
                    } else {
                        println(line)
                    }
                }
            }
        }
        if count_only { println(i64_to_str(hits)) }
        else if files_only && hits > 0 { println("(stdin)") }
        if hits > 0 { return 0 } else { return 1 }
    }

    let files = fs_walk_dir(root)
    var total_matches: i64 = 0
    var matched_files: i64 = 0

    for fpath in files {
        let fname = path_stem(fpath) + (if path_ext(fpath).is_empty() { "" } else { "." + path_ext(fpath) })
        if glob != "*" && !fs_glob_match(glob, fname) && !fs_glob_match(glob, fpath) {
            continue
        }
        let lines = fs_read_lines(fpath)
        var file_hits: i64 = 0
        var lineno: i64 = 0
        for line in lines {
            lineno += 1
            if re.is_match(line) {
                file_hits += 1
                total_matches += 1
                if !count_only && !files_only {
                    let hdr = ansi_cyan(fpath)
                    if show_nums {
                        println(hdr + ":" + ansi_green(i64_to_str(lineno)) + ":" + line)
                    } else {
                        println(hdr + ":" + line)
                    }
                }
            }
        }
        if file_hits > 0 {
            matched_files += 1
            if files_only {
                println(ansi_cyan(fpath))
            } else if count_only {
                println(ansi_cyan(fpath) + ":" + ansi_bold(i64_to_str(file_hits)))
            }
        }
    }

    if count_only {
        println(ansi_dim("total: $total_matches matches across $matched_files files"))
    }
    if total_matches > 0 { 0 } else { 1 }
}
