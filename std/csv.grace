//! Grace Pure-Grace SIMD RFC 4180 CSV & TSV Parser and Writer (`std.csv`).
//!
//! 100% pure Grace, zero external dependencies, zero per-cell heap allocations:
//! - Flat-arena `CsvDoc` stores all unescaped cell bytes in a single contiguous
//!   `Bytes` slab with compact offset/length index vectors (RAII-freed at scope exit).
//! - Portable 256-bit `u8x32` hardware SIMD scanning for delimiters, quotes, and newlines.
//! - Full RFC 4180 compliance: quoted fields, doubled `""` escapes, embedded commas,
//!   embedded `\r\n`/`\n` newlines inside quotes, CRLF & LF line endings, UTF-8 BOM.
//! - O(1) flat open-addressed header lookup (`parse_with_headers`, `get_by_header`).
//! - Streaming `CsvWriter` with automatic RFC 4180 quoting and custom delimiters.

use std.str
use std.bits
use std.simd.{u8x32}

@inline
fn csv_scan_unquoted(s: str, start: i64, end: i64, delim: i64) -> i64 {
    let v_d = u8x32.splat(delim)
    let v_lf = u8x32.splat(10)
    let v_cr = u8x32.splat(13)
    var p = start
    while p + 32 <= end {
        let ch = u8x32.load_str(s, p)
        let hit = ch.eq(v_d) | ch.eq(v_lf) | ch.eq(v_cr)
        if hit.any() { return p + hit.first_set() }
        p += 32
    }
    while p < end {
        let b = s[p]
        if b == delim || b == 10 || b == 13 { return p }
        p += 1
    }
    end
}

@inline
fn csv_scan_quote(s: str, start: i64, end: i64) -> i64 {
    let v_q = u8x32.splat(34)
    var p = start
    while p + 32 <= end {
        let ch = u8x32.load_str(s, p)
        let hit = ch.eq(v_q)
        if hit.any() { return p + hit.first_set() }
        p += 32
    }
    while p < end {
        if s[p] == 34 { return p }
        p += 1
    }
    end
}

@inline
fn csv_push_str_slice(mut out: Bytes, s: str, start: i64, end: i64) {
    var p = start
    while p < end {
        out.push(s[p])
        p += 1
    }
}

@inline
fn csv_hash_bytes(buf: Bytes, off: i64, len: i64) -> i64 {
    var h: i64 = -3750763034362895579 // FNV-1a 64-bit offset basis 0xcbf29ce484222325
    var i: i64 = 0
    while i < len {
        h = h ^ buf[off + i]
        h = bits.mul_wrap(h, 1099511628211)
        i += 1
    }
    h
}

@inline
fn csv_hash_str(s: str) -> i64 {
    var h: i64 = -3750763034362895579
    let n = str.len(s)
    var i: i64 = 0
    while i < n {
        h = h ^ s[i]
        h = bits.mul_wrap(h, 1099511628211)
        i += 1
    }
    h
}

@inline
fn csv_arena_eq_str(arena: Bytes, off: i64, len: i64, s: str) -> bool {
    if len != str.len(s) { return false }
    var i: i64 = 0
    while i < len {
        if arena[off + i] != s[i] { return false }
        i += 1
    }
    true
}

@inline
fn csv_arena_eq_arena(arena: Bytes, a_off: i64, a_len: i64, b_off: i64, b_len: i64) -> bool {
    if a_len != b_len { return false }
    var i: i64 = 0
    while i < a_len {
        if arena[a_off + i] != arena[b_off + i] { return false }
        i += 1
    }
    true
}

/// Flat-arena parsed RFC 4180 CSV/TSV document (RAII-freed at scope exit).
pub struct CsvDoc {
    arena: Bytes,
    cell_off: Vec,
    cell_len: Vec,
    row_start: Vec,
    hdr_off: Vec,
    hdr_len: Vec,
    hdr_ht: Vec,
    delim: i64,
    valid: bool,
    error: str,
}

fn csv_parse_internal(text: str, delim_byte: i64, has_headers: bool) -> CsvDoc {
    let n = str.len(text)
    let cap_arena = if n > 16 { n } else { 16 }
    var doc = CsvDoc {
        arena: Bytes.with_capacity(cap_arena),
        cell_off: Vec.with_capacity(64),
        cell_len: Vec.with_capacity(64),
        row_start: Vec.with_capacity(32),
        hdr_off: Vec.with_capacity(16),
        hdr_len: Vec.with_capacity(16),
        hdr_ht: Vec.new(),
        delim: delim_byte & 255,
        valid: true,
        error: "",
    }

    var arena = doc.arena
    var cell_off = doc.cell_off
    var cell_len = doc.cell_len
    var row_start = doc.row_start
    var hdr_off = doc.hdr_off
    var hdr_len = doc.hdr_len
    let delim = doc.delim

    var p: i64 = 0
    // Strip optional UTF-8 BOM (EF BB BF)
    if n >= 3 && text[0] == 239 && text[1] == 187 && text[2] == 191 {
        p = 3
    }

    var is_first_row = true
    row_start.push(0)

    while p < n {
        let reading_hdr = has_headers && is_first_row
        while true {
            let start_off = arena.len()
            if p < n && text[p] == 34 {
                // RFC 4180 quoted field
                p += 1
                while true {
                    let q = csv_scan_quote(text, p, n)
                    if q >= n {
                        doc.valid = false
                        doc.error = "unterminated quoted field"
                        return doc
                    }
                    if q > p {
                        csv_push_str_slice(mut arena, text, p, q)
                    }
                    p = q + 1
                    if p < n && text[p] == 34 {
                        // Doubled quote "" -> literal "
                        arena.push(34)
                        p += 1
                    } else {
                        break
                    }
                }
                if p < n && text[p] != delim && text[p] != 10 && text[p] != 13 {
                    doc.valid = false
                    doc.error = "unexpected character after closing quote"
                    return doc
                }
            } else {
                // Unquoted field
                let q = csv_scan_unquoted(text, p, n, delim)
                if q > p {
                    csv_push_str_slice(mut arena, text, p, q)
                }
                p = q
            }

            let flen = arena.len() - start_off
            if reading_hdr {
                hdr_off.push(start_off)
                hdr_len.push(flen)
            } else {
                cell_off.push(start_off)
                cell_len.push(flen)
            }

            if p < n && text[p] == delim {
                p += 1
                continue
            }

            if p < n {
                if text[p] == 13 {
                    p += 1
                    if p < n && text[p] == 10 { p += 1 }
                } else if text[p] == 10 {
                    p += 1
                }
            }
            break
        }

        if reading_hdr {
            is_first_row = false
        } else {
            row_start.push(cell_off.len())
            is_first_row = false
        }
    }

    // Build O(1) open-addressed hash table for header names
    let hcount = hdr_off.len()
    if hcount > 0 {
        var hcap: i64 = 16
        while hcap < hcount * 2 {
            hcap = hcap << 1
        }
        let mask = hcap - 1
        var ht = doc.hdr_ht
        var i: i64 = 0
        while i < hcap {
            ht.push(0)
            i += 1
        }
        var c: i64 = 0
        while c < hcount {
            let ho = hdr_off[c]
            let hl = hdr_len[c]
            var slot = csv_hash_bytes(arena, ho, hl) & mask
            while true {
                let cur = ht[slot]
                if cur == 0 {
                    ht[slot] = c + 1
                    break
                }
                let prev = cur - 1
                if csv_arena_eq_arena(arena, hdr_off[prev], hdr_len[prev], ho, hl) {
                    // Keep first occurrence of duplicate header name
                    break
                }
                slot = (slot + 1) & mask
            }
            c += 1
        }
    }

    doc
}

impl CsvDoc {
    /// Parses RFC 4180 comma-separated CSV text.
    pub fn parse(text: str) -> CsvDoc {
        csv_parse_internal(text, 44, false)
    }

    /// Parses RFC 4180 delimited text using arbitrary single-byte delimiter `delim_byte`.
    pub fn parse_delim(text: str, delim_byte: i64) -> CsvDoc {
        csv_parse_internal(text, delim_byte, false)
    }

    /// Parses tab-separated values (`\t` delimiter).
    pub fn parse_tsv(text: str) -> CsvDoc {
        csv_parse_internal(text, 9, false)
    }

    /// Parses comma-separated CSV treating the first row as column headers.
    pub fn parse_with_headers(text: str) -> CsvDoc {
        csv_parse_internal(text, 44, true)
    }

    /// Parses delimited CSV treating the first row as column headers.
    pub fn parse_with_headers_delim(text: str, delim_byte: i64) -> CsvDoc {
        csv_parse_internal(text, delim_byte, true)
    }

    pub fn __drop(mut self) {
        __rt.bytes_free(self.arena)
        __rt.vec_free(self.cell_off)
        __rt.vec_free(self.cell_len)
        __rt.vec_free(self.row_start)
        __rt.vec_free(self.hdr_off)
        __rt.vec_free(self.hdr_len)
        __rt.vec_free(self.hdr_ht)
    }

    /// Returns `true` if the CSV parsed without RFC 4180 syntax errors.
    pub fn is_valid(self) -> bool {
        self.valid
    }

    /// Returns the parse error message (empty string when valid).
    pub fn error_msg(self) -> ref str of(self) {
        self.error
    }

    /// Returns the number of data rows in the document.
    pub fn row_count(self) -> i64 {
        let n = self.row_start.len()
        if n <= 1 { return 0 }
        n - 1
    }

    /// Returns the number of columns in 0-based `row` (or `0` if out of bounds).
    pub fn col_count(self, row: i64) -> i64 {
        if row < 0 || row + 1 >= self.row_start.len() { return 0 }
        self.row_start[row + 1] - self.row_start[row]
    }

    /// Returns the unescaped cell string at `(row, col)`, or `""` if out of bounds.
    pub fn get(self, row: i64, col: i64) -> str {
        if row < 0 || col < 0 || row + 1 >= self.row_start.len() { return "" }
        let rs = self.row_start[row]
        let re = self.row_start[row + 1]
        let idx = rs + col
        if idx >= re { return "" }
        self.arena.slice_str(self.cell_off[idx], self.cell_len[idx])
    }

    /// Parses the cell at `(row, col)` as an `i64` (returns `0` if invalid or out of bounds).
    pub fn get_i64(self, row: i64, col: i64) -> i64 {
        self.get_i64_or(row, col, 0)
    }

    /// Parses the cell at `(row, col)` as an `i64`, returning `default_val` if invalid.
    pub fn get_i64_or(self, row: i64, col: i64, default_val: i64) -> i64 {
        if row < 0 || col < 0 || row + 1 >= self.row_start.len() { return default_val }
        let rs = self.row_start[row]
        let re = self.row_start[row + 1]
        let idx = rs + col
        if idx >= re { return default_val }
        let s = str.trim(self.arena.slice_str(self.cell_off[idx], self.cell_len[idx]))
        str.parse_i64_or(s, default_val)
    }

    /// Parses the cell at `(row, col)` as an `f64` (returns `0.0` if invalid or out of bounds).
    pub fn get_f64(self, row: i64, col: i64) -> f64 {
        self.get_f64_or(row, col, 0.0)
    }

    /// Parses the cell at `(row, col)` as an `f64`, returning `default_val` if invalid.
    pub fn get_f64_or(self, row: i64, col: i64, default_val: f64) -> f64 {
        if row < 0 || col < 0 || row + 1 >= self.row_start.len() { return default_val }
        let rs = self.row_start[row]
        let re = self.row_start[row + 1]
        let idx = rs + col
        if idx >= re { return default_val }
        let s = str.trim(self.arena.slice_str(self.cell_off[idx], self.cell_len[idx]))
        str.parse_f64_or(s, default_val)
    }

    /// Returns all cells in `row` as a `StrVec`.
    pub fn row(self, r: i64) -> StrVec {
        let cols = self.col_count(r)
        var out = StrVec.with_capacity(cols)
        if cols <= 0 { return out }
        let rs = self.row_start[r]
        var c: i64 = 0
        while c < cols {
            let idx = rs + c
            out.push(self.arena.slice_str(self.cell_off[idx], self.cell_len[idx]))
            c += 1
        }
        out
    }

    /// Returns the number of parsed column headers (`0` if not parsed with headers).
    pub fn header_count(self) -> i64 {
        self.hdr_off.len()
    }

    /// Returns the header name at 0-based column `col`, or `""` if out of bounds.
    pub fn header(self, col: i64) -> str {
        if col < 0 || col >= self.hdr_off.len() { return "" }
        self.arena.slice_str(self.hdr_off[col], self.hdr_len[col])
    }

    /// Returns the 0-based column index for header `name` in O(1), or `-1` if not found.
    pub fn header_index(self, name: str) -> i64 {
        let hcap = self.hdr_ht.len()
        if hcap == 0 { return -1 }
        let mask = hcap - 1
        var slot = csv_hash_str(name) & mask
        while true {
            let cur = self.hdr_ht[slot]
            if cur == 0 { return -1 }
            let col = cur - 1
            if csv_arena_eq_str(self.arena, self.hdr_off[col], self.hdr_len[col], name) {
                return col
            }
            slot = (slot + 1) & mask
        }
        -1
    }

    /// Looks up the cell at `row` under header column `name`, or `""` if missing.
    pub fn get_by_header(self, row: i64, name: str) -> str {
        let col = self.header_index(name)
        if col < 0 { return "" }
        self.get(row, col)
    }

    /// Looks up the cell at `row` under header column `name` parsed as `i64`.
    pub fn get_i64_by_header(self, row: i64, name: str) -> i64 {
        let col = self.header_index(name)
        if col < 0 { return 0 }
        self.get_i64(row, col)
    }

    /// Looks up the cell at `row` under header column `name` parsed as `f64`.
    pub fn get_f64_by_header(self, row: i64, name: str) -> f64 {
        let col = self.header_index(name)
        if col < 0 { return 0.0 }
        self.get_f64(row, col)
    }
}

// ===========================================================================
// Streaming RFC 4180 `CsvWriter`
// ===========================================================================

/// Streaming RFC 4180 CSV/TSV writer with automatic quoting and `""` escaping (RAII-freed).
pub struct CsvWriter {
    buf: Bytes,
    delim: i64,
    col_in_row: i64,
    crlf: bool,
}

impl CsvWriter {
    /// Creates a new comma-delimited `CsvWriter` using LF (`\n`) line endings.
    pub fn new() -> CsvWriter {
        CsvWriter.with_delim(44)
    }

    /// Creates a new `CsvWriter` with custom single-byte delimiter `delim`.
    pub fn with_delim(delim: i64) -> CsvWriter {
        CsvWriter {
            buf: Bytes.with_capacity(256),
            delim: delim & 255,
            col_in_row: 0,
            crlf: false,
        }
    }

    /// Creates a new tab-delimited (`\t`) writer.
    pub fn tsv() -> CsvWriter {
        CsvWriter.with_delim(9)
    }

    pub fn __drop(mut self) {
        __rt.bytes_free(self.buf)
    }

    /// Enables or disables strict RFC 4180 CRLF (`\r\n`) line endings.
    pub fn set_crlf(mut self, enabled: bool) {
        self.crlf = enabled
    }

    /// Writes a single field to the current row, automatically quoting per RFC 4180 if needed.
    pub fn write_field(mut self, s: str) {
        var b = self.buf
        let delim = self.delim
        if self.col_in_row > 0 {
            b.push(delim)
        }
        self.col_in_row += 1

        let n = str.len(s)
        var needs_quote = false
        var i: i64 = 0
        while i < n {
            let c = s[i]
            if c == delim || c == 34 || c == 10 || c == 13 {
                needs_quote = true
                break
            }
            i += 1
        }

        if !needs_quote {
            csv_push_str_slice(mut b, s, 0, n)
        } else {
            b.push(34)
            i = 0
            while i < n {
                let c = s[i]
                if c == 34 {
                    b.push(34)
                    b.push(34)
                } else {
                    b.push(c)
                }
                i += 1
            }
            b.push(34)
        }
    }

    /// Writes an `i64` field to the current row.
    pub fn write_i64(mut self, v: i64) {
        self.write_field(str.from_i64(v))
    }

    /// Writes an `f64` field to the current row.
    pub fn write_f64(mut self, v: f64) {
        self.write_field(str.from_f64(v, -1))
    }

    /// Terminates the current row with a line ending and resets column counter.
    pub fn end_row(mut self) {
        var b = self.buf
        if self.crlf {
            b.push(13)
        }
        b.push(10)
        self.col_in_row = 0
    }

    /// Writes all strings in `fields` as one complete row.
    pub fn write_row(mut self, fields: StrVec) {
        let n = fields.len()
        var i: i64 = 0
        while i < n {
            self.write_field(fields.get(i))
            i += 1
        }
        self.end_row()
    }

    /// Clears buffered output while retaining allocated capacity.
    pub fn clear(mut self) {
        var b = self.buf
        b.clear()
        self.col_in_row = 0
    }

    /// Returns the serialized CSV text as a `str`.
    pub fn finish(self) -> str {
        self.buf.to_str()
    }
}

// ===========================================================================
// Module-level Convenience Functions
// ===========================================================================

/// Parses RFC 4180 comma-separated CSV text.
pub fn parse(text: str) -> CsvDoc { CsvDoc.parse(text) }

/// Parses delimited CSV text using single-byte delimiter `delim_byte`.
pub fn parse_delim(text: str, delim_byte: i64) -> CsvDoc { CsvDoc.parse_delim(text, delim_byte) }

/// Parses tab-separated TSV text.
pub fn parse_tsv(text: str) -> CsvDoc { CsvDoc.parse_tsv(text) }

/// Parses comma-separated CSV text with the first row as column headers.
pub fn parse_with_headers(text: str) -> CsvDoc { CsvDoc.parse_with_headers(text) }

/// Creates a new comma-delimited `CsvWriter`.
pub fn writer() -> CsvWriter { CsvWriter.new() }
