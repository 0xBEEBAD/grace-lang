# `std.csv`

```grace
use std.csv
```

Grace Pure-Grace SIMD RFC 4180 CSV & TSV Parser and Writer (`std.csv`).

100% pure Grace, zero external dependencies, zero per-cell heap allocations:
- Flat-arena `CsvDoc` stores all unescaped cell bytes in a single contiguous
  `Bytes` slab with compact offset/length index vectors (RAII-freed at scope exit).
- Portable 256-bit `u8x32` hardware SIMD scanning for delimiters, quotes, and newlines.
- Full RFC 4180 compliance: quoted fields, doubled `""` escapes, embedded commas,
  embedded `\r\n`/`\n` newlines inside quotes, CRLF & LF line endings, UTF-8 BOM.
- O(1) flat open-addressed header lookup (`parse_with_headers`, `get_by_header`).
- Streaming `CsvWriter` with automatic RFC 4180 quoting and custom delimiters.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/csv.grace)

## Types & Structs

### `CsvDoc` · [L110](https://github.com/egoist/grace/blob/master/std/csv.grace#L110)

```grace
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
```

Flat-arena parsed RFC 4180 CSV/TSV document (RAII-freed at scope exit).

### `CsvWriter` · [L440](https://github.com/egoist/grace/blob/master/std/csv.grace#L440)

```grace
pub struct CsvWriter {
    buf: Bytes,
    delim: i64,
    col_in_row: i64,
    crlf: bool,
}
```

Streaming RFC 4180 CSV/TSV writer with automatic quoting and `""` escaping (RAII-freed).

## Functions

### `parse` · [L566](https://github.com/egoist/grace/blob/master/std/csv.grace#L566)

```grace
pub fn parse(text: str) -> CsvDoc
```

Parses RFC 4180 comma-separated CSV text.

### `parse_delim` · [L569](https://github.com/egoist/grace/blob/master/std/csv.grace#L569)

```grace
pub fn parse_delim(text: str, delim_byte: i64) -> CsvDoc
```

Parses delimited CSV text using single-byte delimiter `delim_byte`.

### `parse_tsv` · [L572](https://github.com/egoist/grace/blob/master/std/csv.grace#L572)

```grace
pub fn parse_tsv(text: str) -> CsvDoc
```

Parses tab-separated TSV text.

### `parse_with_headers` · [L575](https://github.com/egoist/grace/blob/master/std/csv.grace#L575)

```grace
pub fn parse_with_headers(text: str) -> CsvDoc
```

Parses comma-separated CSV text with the first row as column headers.

### `writer` · [L578](https://github.com/egoist/grace/blob/master/std/csv.grace#L578)

```grace
pub fn writer() -> CsvWriter
```

Creates a new comma-delimited `CsvWriter`.

## Methods

### `CsvDoc.parse` · [L270](https://github.com/egoist/grace/blob/master/std/csv.grace#L270)

```grace
pub fn parse(text: str) -> CsvDoc
```

Parses RFC 4180 comma-separated CSV text.

### `CsvDoc.parse_delim` · [L275](https://github.com/egoist/grace/blob/master/std/csv.grace#L275)

```grace
pub fn parse_delim(text: str, delim_byte: i64) -> CsvDoc
```

Parses RFC 4180 delimited text using arbitrary single-byte delimiter `delim_byte`.

### `CsvDoc.parse_tsv` · [L280](https://github.com/egoist/grace/blob/master/std/csv.grace#L280)

```grace
pub fn parse_tsv(text: str) -> CsvDoc
```

Parses tab-separated values (`\t` delimiter).

### `CsvDoc.parse_with_headers` · [L285](https://github.com/egoist/grace/blob/master/std/csv.grace#L285)

```grace
pub fn parse_with_headers(text: str) -> CsvDoc
```

Parses comma-separated CSV treating the first row as column headers.

### `CsvDoc.parse_with_headers_delim` · [L290](https://github.com/egoist/grace/blob/master/std/csv.grace#L290)

```grace
pub fn parse_with_headers_delim(text: str, delim_byte: i64) -> CsvDoc
```

Parses delimited CSV treating the first row as column headers.

### `CsvDoc.is_valid` · [L305](https://github.com/egoist/grace/blob/master/std/csv.grace#L305)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if the CSV parsed without RFC 4180 syntax errors.

### `CsvDoc.error_msg` · [L310](https://github.com/egoist/grace/blob/master/std/csv.grace#L310)

```grace
pub fn error_msg(self) -> ref str of(self)
```

Returns the parse error message (empty string when valid).

### `CsvDoc.row_count` · [L315](https://github.com/egoist/grace/blob/master/std/csv.grace#L315)

```grace
pub fn row_count(self) -> i64
```

Returns the number of data rows in the document.

### `CsvDoc.col_count` · [L322](https://github.com/egoist/grace/blob/master/std/csv.grace#L322)

```grace
pub fn col_count(self, row: i64) -> i64
```

Returns the number of columns in 0-based `row` (or `0` if out of bounds).

### `CsvDoc.get` · [L328](https://github.com/egoist/grace/blob/master/std/csv.grace#L328)

```grace
pub fn get(self, row: i64, col: i64) -> str
```

Returns the unescaped cell string at `(row, col)`, or `""` if out of bounds.

### `CsvDoc.get_i64` · [L338](https://github.com/egoist/grace/blob/master/std/csv.grace#L338)

```grace
pub fn get_i64(self, row: i64, col: i64) -> i64
```

Parses the cell at `(row, col)` as an `i64` (returns `0` if invalid or out of bounds).

### `CsvDoc.get_i64_or` · [L343](https://github.com/egoist/grace/blob/master/std/csv.grace#L343)

```grace
pub fn get_i64_or(self, row: i64, col: i64, default_val: i64) -> i64
```

Parses the cell at `(row, col)` as an `i64`, returning `default_val` if invalid.

### `CsvDoc.get_f64` · [L354](https://github.com/egoist/grace/blob/master/std/csv.grace#L354)

```grace
pub fn get_f64(self, row: i64, col: i64) -> f64
```

Parses the cell at `(row, col)` as an `f64` (returns `0.0` if invalid or out of bounds).

### `CsvDoc.get_f64_or` · [L359](https://github.com/egoist/grace/blob/master/std/csv.grace#L359)

```grace
pub fn get_f64_or(self, row: i64, col: i64, default_val: f64) -> f64
```

Parses the cell at `(row, col)` as an `f64`, returning `default_val` if invalid.

### `CsvDoc.row` · [L370](https://github.com/egoist/grace/blob/master/std/csv.grace#L370)

```grace
pub fn row(self, r: i64) -> StrVec
```

Returns all cells in `row` as a `StrVec`.

### `CsvDoc.header_count` · [L385](https://github.com/egoist/grace/blob/master/std/csv.grace#L385)

```grace
pub fn header_count(self) -> i64
```

Returns the number of parsed column headers (`0` if not parsed with headers).

### `CsvDoc.header` · [L390](https://github.com/egoist/grace/blob/master/std/csv.grace#L390)

```grace
pub fn header(self, col: i64) -> str
```

Returns the header name at 0-based column `col`, or `""` if out of bounds.

### `CsvDoc.header_index` · [L396](https://github.com/egoist/grace/blob/master/std/csv.grace#L396)

```grace
pub fn header_index(self, name: str) -> i64
```

Returns the 0-based column index for header `name` in O(1), or `-1` if not found.

### `CsvDoc.get_by_header` · [L414](https://github.com/egoist/grace/blob/master/std/csv.grace#L414)

```grace
pub fn get_by_header(self, row: i64, name: str) -> str
```

Looks up the cell at `row` under header column `name`, or `""` if missing.

### `CsvDoc.get_i64_by_header` · [L421](https://github.com/egoist/grace/blob/master/std/csv.grace#L421)

```grace
pub fn get_i64_by_header(self, row: i64, name: str) -> i64
```

Looks up the cell at `row` under header column `name` parsed as `i64`.

### `CsvDoc.get_f64_by_header` · [L428](https://github.com/egoist/grace/blob/master/std/csv.grace#L428)

```grace
pub fn get_f64_by_header(self, row: i64, name: str) -> f64
```

Looks up the cell at `row` under header column `name` parsed as `f64`.

### `CsvWriter.new` · [L449](https://github.com/egoist/grace/blob/master/std/csv.grace#L449)

```grace
pub fn new() -> CsvWriter
```

Creates a new comma-delimited `CsvWriter` using LF (`\n`) line endings.

### `CsvWriter.with_delim` · [L454](https://github.com/egoist/grace/blob/master/std/csv.grace#L454)

```grace
pub fn with_delim(delim: i64) -> CsvWriter
```

Creates a new `CsvWriter` with custom single-byte delimiter `delim`.

### `CsvWriter.tsv` · [L464](https://github.com/egoist/grace/blob/master/std/csv.grace#L464)

```grace
pub fn tsv() -> CsvWriter
```

Creates a new tab-delimited (`\t`) writer.

### `CsvWriter.set_crlf` · [L473](https://github.com/egoist/grace/blob/master/std/csv.grace#L473)

```grace
pub fn set_crlf(mut self, enabled: bool)
```

Enables or disables strict RFC 4180 CRLF (`\r\n`) line endings.

### `CsvWriter.write_field` · [L478](https://github.com/egoist/grace/blob/master/std/csv.grace#L478)

```grace
pub fn write_field(mut self, s: str)
```

Writes a single field to the current row, automatically quoting per RFC 4180 if needed.

### `CsvWriter.write_i64` · [L518](https://github.com/egoist/grace/blob/master/std/csv.grace#L518)

```grace
pub fn write_i64(mut self, v: i64)
```

Writes an `i64` field to the current row.

### `CsvWriter.write_f64` · [L523](https://github.com/egoist/grace/blob/master/std/csv.grace#L523)

```grace
pub fn write_f64(mut self, v: f64)
```

Writes an `f64` field to the current row.

### `CsvWriter.end_row` · [L528](https://github.com/egoist/grace/blob/master/std/csv.grace#L528)

```grace
pub fn end_row(mut self)
```

Terminates the current row with a line ending and resets column counter.

### `CsvWriter.write_row` · [L538](https://github.com/egoist/grace/blob/master/std/csv.grace#L538)

```grace
pub fn write_row(mut self, fields: StrVec)
```

Writes all strings in `fields` as one complete row.

### `CsvWriter.clear` · [L549](https://github.com/egoist/grace/blob/master/std/csv.grace#L549)

```grace
pub fn clear(mut self)
```

Clears buffered output while retaining allocated capacity.

### `CsvWriter.finish` · [L556](https://github.com/egoist/grace/blob/master/std/csv.grace#L556)

```grace
pub fn finish(self) -> str
```

Returns the serialized CSV text as a `str`.

