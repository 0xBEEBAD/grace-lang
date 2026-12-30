//! URL parsing, reference resolution and query parameters in Grace.
//!
//! Supports hierarchical URLs with ASCII hosts, IPv6 literals and percent-decoded
//! credentials, as well as opaque URIs such as `mailto:`. Paths, queries and
//! fragments retain their escaping. Use `decoded_path()` and `query_params()`
//! for the decoded values. Resolution follows RFC 3986 §5.2.
//!
//! `QueryParams` preserves repeated keys and insertion order and uses
//! `application/x-www-form-urlencoded` encoding for keys and values.

use std.str

/// Parsed URL components.
///
/// - `valid` is `true` iff parsing succeeded.
/// - `scheme` and `host` are ASCII-lowercased.
/// - IPv6 literal hosts retain RFC 3986 brackets (e.g. `"[::1]"`); use `hostname()` to strip them.
/// - `port` is `-1` when no explicit port was specified (use `port_or_default()` for scheme defaults).
/// - `query` and `fragment` omit their delimiters. Presence flags distinguish
///   empty components from missing ones, for example `/path?` from `/path`.
pub struct Url {
    pub valid: bool,
    pub scheme: str,
    pub has_authority: bool,
    pub has_userinfo: bool,
    pub has_password: bool,
    pub has_query: bool,
    pub has_fragment: bool,
    pub username: str,
    pub password: str,
    pub host: str,
    pub port: i64,
    pub path: str,
    pub query: str,
    pub fragment: str,
}

/// Order-preserving, multi-value URL query parameter list.
pub struct QueryParams {
    pub keys: StrVec,
    pub vals: StrVec,
}

// ===========================================================================
// Character Classification & Hex Helpers
// ===========================================================================

fn is_ascii_alpha(b: i64) -> bool {
    (b >= 65 && b <= 90) || (b >= 97 && b <= 122)
}

fn is_ascii_digit(b: i64) -> bool {
    b >= 48 && b <= 57
}

fn is_ascii_ws(b: i64) -> bool {
    b == 32 || b == 9 || b == 10 || b == 13
}

fn is_scheme_char(b: i64) -> bool {
    is_ascii_alpha(b) || is_ascii_digit(b) || b == 43 || b == 45 || b == 46
}

// RFC 3986 §2.3 unreserved = ALPHA / DIGIT / "-" / "." / "_" / "~"
fn is_unreserved(b: i64) -> bool {
    is_ascii_alpha(b) || is_ascii_digit(b) || b == 45 || b == 46 || b == 95 || b == 126
}

// RFC 3986 §2.2 reserved = gen-delims / sub-delims
// gen-delims = ":" / "/" / "?" / "#" / "[" / "]" / "@"
// sub-delims = "!" / "$" / "&" / "'" / "(" / ")" / "*" / "+" / "," / ";" / "="
fn is_uri_reserved(b: i64) -> bool {
    b == 58 || b == 47 || b == 63 || b == 35 || b == 91 || b == 93 || b == 64 ||
    b == 33 || b == 36 || b == 38 || b == 39 || b == 40 || b == 41 ||
    b == 42 || b == 43 || b == 44 || b == 59 || b == 61
}

fn is_forbidden_host_byte(b: i64) -> bool {
    if b <= 32 || b >= 127 { return true }
    b == 34 || b == 35 || b == 47 || b == 58 || b == 60 || b == 62 ||
    b == 63 || b == 64 || b == 91 || b == 92 || b == 93 || b == 94 ||
    b == 96 || b == 123 || b == 124 || b == 125
}

fn hex_val(b: i64) -> i64 {
    if b >= 48 && b <= 57 { return b - 48 }
    if b >= 65 && b <= 70 { return b - 55 }
    if b >= 97 && b <= 102 { return b - 87 }
    -1
}

fn hex_upper_char(n: i64) -> i64 {
    if n < 10 { 48 + n } else { 55 + n }
}

fn push_pct_byte(mut sb: StringBuilder, b: i64) {
    let ub = b & 255
    sb.push_byte(37)
    sb.push_byte(hex_upper_char((ub >> 4) & 15))
    sb.push_byte(hex_upper_char(ub & 15))
}

fn is_network_host_required_scheme(scheme: str) -> bool {
    str.eq(scheme, "http") || str.eq(scheme, "https") ||
    str.eq(scheme, "ws") || str.eq(scheme, "wss") ||
    str.eq(scheme, "ftp") || str.eq(scheme, "ftps") ||
    str.eq(scheme, "postgres") || str.eq(scheme, "postgresql") ||
    str.eq(scheme, "mysql") || str.eq(scheme, "redis") || str.eq(scheme, "rediss")
}

// ===========================================================================
// RFC 3986 Percent & Form Encoding / Decoding
// ===========================================================================

/// Percent-encodes `s` preserving RFC 3986 unreserved and URI structural reserved characters.
/// Spaces, `%`, unsafe ASCII delimiters, control bytes, and UTF-8 bytes >= 0x80 are `%XX`-encoded.
pub fn percent_encode(s: str) -> str {
    let n = str.len(s)
    var sb = StringBuilder.with_capacity(n + 16)
    var i: i64 = 0
    while i < n {
        let b = str.byte_at(s, i)
        if is_unreserved(b) || is_uri_reserved(b) {
            sb.push_byte(b)
        } else {
            push_pct_byte(mut sb, b)
        }
        i += 1
    }
    sb.finish()
}

/// Strictly percent-encodes a single URI component per RFC 3986 §2.3.
/// Preserves only unreserved bytes (`A-Z`, `a-z`, `0-9`, `-`, `.`, `_`, `~`); encodes everything else as `%XX`.
pub fn percent_encode_component(s: str) -> str {
    let n = str.len(s)
    var sb = StringBuilder.with_capacity(n + 16)
    var i: i64 = 0
    while i < n {
        let b = str.byte_at(s, i)
        if is_unreserved(b) {
            sb.push_byte(b)
        } else {
            push_pct_byte(mut sb, b)
        }
        i += 1
    }
    sb.finish()
}

// Grace strings are NUL-terminated. Leave %00 intact so it cannot truncate the
// rest of a parameter. Invalid escape sequences are also copied literally.
fn decode_range(s: str, start: i64, n: i64, form: bool) -> str {
    var sb = StringBuilder.with_capacity(n - start)
    var i = start
    while i < n {
        let b = str.byte_at(s, i)
        if b == 37 && i + 2 < n {
            let hi = hex_val(str.byte_at(s, i + 1))
            let lo = hex_val(str.byte_at(s, i + 2))
            if hi >= 0 && lo >= 0 && (hi != 0 || lo != 0) {
                sb.push_byte((hi << 4) | lo)
                i += 3
                continue
            }
        }
        if form && b == 43 { sb.push_byte(32) }
        else { sb.push_byte(b) }
        i += 1
    }
    sb.finish()
}

/// Decodes `%XX` escapes, preserving invalid escapes and `%00` literally.
pub fn percent_decode(s: str) -> str {
    decode_range(s, 0, str.len(s), false)
}

/// Encodes form data. Space becomes `+` and only alphanumerics and `*-._` pass through.
pub fn form_encode(s: str) -> str {
    let n = str.len(s)
    var sb = StringBuilder.with_capacity(n + 16)
    var i: i64 = 0
    while i < n {
        let b = str.byte_at(s, i)
        if b == 32 {
            sb.push_byte(43)
        } else if b == 42 || (is_unreserved(b) && b != 126) {
            sb.push_byte(b)
        } else {
            push_pct_byte(mut sb, b)
        }
        i += 1
    }
    sb.finish()
}

/// Decodes form data like `percent_decode`, also converting literal `+` to space.
pub fn form_decode(s: str) -> str {
    decode_range(s, 0, str.len(s), true)
}

// ===========================================================================
// Scheme Default Ports & RFC 3986 §5.2.4 Path Normalization
// ===========================================================================

/// Returns the IANA default port for well-known URL schemes (case-insensitive), or `-1` if none.
pub fn default_port(scheme: str) -> i64 {
    let s = str.to_lower(scheme)
    if str.eq(s, "http") || str.eq(s, "ws") { return 80 }
    if str.eq(s, "https") || str.eq(s, "wss") { return 443 }
    if str.eq(s, "ftp") { return 21 }
    if str.eq(s, "ftps") { return 990 }
    if str.eq(s, "ssh") || str.eq(s, "sftp") { return 22 }
    if str.eq(s, "postgres") || str.eq(s, "postgresql") { return 5432 }
    if str.eq(s, "mysql") { return 3306 }
    if str.eq(s, "redis") || str.eq(s, "rediss") { return 6379 }
    if str.eq(s, "mongodb") { return 27017 }
    if str.eq(s, "amqp") { return 5672 }
    if str.eq(s, "amqps") { return 5671 }
    if str.eq(s, "ldap") { return 389 }
    if str.eq(s, "ldaps") { return 636 }
    if str.eq(s, "smtp") { return 25 }
    if str.eq(s, "mqtt") { return 1883 }
    if str.eq(s, "mqtts") { return 8883 }
    if str.eq(s, "gopher") { return 70 }
    -1
}

/// Removes `.` and `..` dot segments according to RFC 3986 §5.2.4 (`remove_dot_segments`).
pub fn normalize_path(path: str) -> str {
    let n = str.len(path)
    if n == 0 { return "" }

    // Stack of (start, end) pairs in the original path. Each segment includes
    // its leading slash so repeated slashes survive, even around dot segments.
    var spans = Vec.with_capacity(16)
    var pos: i64 = 0
    while pos < n {
        let start = pos
        let slash = str.byte_at(path, pos) == 47
        if slash { pos += 1 }
        let name = pos
        while pos < n && str.byte_at(path, pos) != 47 { pos += 1 }
        let size = pos - name
        let dot = size == 1 && str.byte_at(path, name) == 46
        let parent = size == 2 && str.byte_at(path, name) == 46 && str.byte_at(path, name + 1) == 46
        if !dot && !parent {
            spans.push(start)
            spans.push(pos)
        } else if !slash {
            // A leading "./" or "../" consumes its following slash too.
            if pos < n { pos += 1 }
        } else {
            if parent && spans.len() > 0 {
                let _ = spans.pop()
                let _ = spans.pop()
            }
            if pos == n {
                // A terminal "/." or "/.." leaves a slash.
                spans.push(start)
                spans.push(start + 1)
            }
        }
    }
    var out = StringBuilder.with_capacity(n)
    var i: i64 = 0
    while i < spans.len() {
        out.push_slice(path, spans[i], spans[i + 1])
        i += 2
    }
    out.finish()
}

// ===========================================================================
// `QueryParams` Implementation (Order-Preserving & Multi-Value)
// ===========================================================================

impl QueryParams {
    /// Creates an empty `QueryParams` collection.
    pub fn new() -> QueryParams {
        QueryParams {
            keys: StrVec.new(),
            vals: StrVec.new(),
        }
    }

    /// Parses a query string (with or without leading `'?'`) into order-preserving `QueryParams`.
    /// Decodes keys and values using `form_decode` (`'+'` -> space, `%XX` -> byte).
    pub fn parse(q: str) -> QueryParams {
        let start = if str.starts_with(q, "?") { 1 } else { 0 }
        QueryParams.parse_from(q, start)
    }

    // A parsed URL already removed its delimiter. Any further '?' belongs to a key.
    fn parse_from(q: str, start: i64) -> QueryParams {
        var qp = QueryParams {
            keys: StrVec.with_capacity(8),
            vals: StrVec.with_capacity(8),
        }
        let n = str.len(q)
        if start >= n { return qp }

        var keys = qp.keys
        var vals = qp.vals
        var pos = start
        while pos < n {
            var amp = pos
            var eq_pos: i64 = -1
            while amp < n && str.byte_at(q, amp) != 38 {
                if eq_pos < 0 && str.byte_at(q, amp) == 61 { eq_pos = amp }
                amp += 1
            }
            if amp > pos {
                if eq_pos >= 0 {
                    keys.push(decode_range(q, pos, eq_pos, true))
                    vals.push(decode_range(q, eq_pos + 1, amp, true))
                } else {
                    keys.push(decode_range(q, pos, amp, true))
                    vals.push("")
                }
            }
            pos = amp + 1
        }
        qp
    }

    /// Returns the number of key-value pairs (including duplicate keys).
    pub fn len(self) -> i64 {
        self.keys.len()
    }

    /// Returns `true` if there are no parameters.
    pub fn is_empty(self) -> bool {
        self.keys.len() == 0
    }

    /// Returns the key at index `idx` (or `""` if out of bounds).
    pub fn key_at(self, idx: i64) -> str {
        if idx < 0 || idx >= self.keys.len() { return "" }
        self.keys.get(idx)
    }

    /// Returns the value at index `idx` (or `""` if out of bounds).
    pub fn val_at(self, idx: i64) -> str {
        if idx < 0 || idx >= self.vals.len() { return "" }
        self.vals.get(idx)
    }

    /// Returns the first value associated with `key`, or `""` if absent.
    pub fn get(self, key: str) -> str {
        let n = self.keys.len()
        var i: i64 = 0
        while i < n {
            if str.eq(self.keys.get(i), key) {
                return self.vals.get(i)
            }
            i += 1
        }
        ""
    }

    /// Returns the first value associated with `key`, or `def` if absent.
    pub fn get_or(self, key: str, def: str) -> str {
        let n = self.keys.len()
        var i: i64 = 0
        while i < n {
            if str.eq(self.keys.get(i), key) {
                return self.vals.get(i)
            }
            i += 1
        }
        str.concat(def, "")
    }

    /// Returns all values associated with `key` in insertion order.
    pub fn get_all(self, key: str) -> StrVec {
        var out = StrVec.new()
        let n = self.keys.len()
        var i: i64 = 0
        while i < n {
            if str.eq(self.keys.get(i), key) {
                out.push(self.vals.get(i))
            }
            i += 1
        }
        out
    }

    /// Returns `true` if `key` is present (even with an empty value).
    pub fn has(self, key: str) -> bool {
        let n = self.keys.len()
        var i: i64 = 0
        while i < n {
            if str.eq(self.keys.get(i), key) {
                return true
            }
            i += 1
        }
        false
    }

    /// Sets `key` to a single value `val` (replaces first occurrence in-place and removes duplicates;
    /// appends if `key` was not present).
    pub fn set(mut self, key: str, val: str) {
        let n = self.keys.len()
        var found = false
        var w: i64 = 0
        var i: i64 = 0
        while i < n {
            let k = self.keys.get(i)
            if str.eq(k, key) {
                if !found {
                    found = true
                    self.keys.set(w, key)
                    self.vals.set(w, val)
                    w += 1
                }
            } else {
                if w != i {
                    self.keys.set(w, k)
                    self.vals.set(w, self.vals.get(i))
                }
                w += 1
            }
            i += 1
        }
        while self.keys.len() > w {
            let _ = self.keys.pop()
            let _ = self.vals.pop()
        }
        if !found {
            self.keys.push(key)
            self.vals.push(val)
        }
    }

    /// Appends a new `(key, val)` pair without overwriting existing entries for `key`.
    pub fn append(mut self, key: str, val: str) {
        self.keys.push(key)
        self.vals.push(val)
    }

    /// Removes all entries with key `key`, preserving relative order of remaining entries.
    pub fn remove(mut self, key: str) {
        let n = self.keys.len()
        var w: i64 = 0
        var i: i64 = 0
        while i < n {
            let k = self.keys.get(i)
            if !str.eq(k, key) {
                if w != i {
                    self.keys.set(w, k)
                    self.vals.set(w, self.vals.get(i))
                }
                w += 1
            }
            i += 1
        }
        while self.keys.len() > w {
            let _ = self.keys.pop()
            let _ = self.vals.pop()
        }
    }

    /// Removes all query parameters.
    pub fn clear(mut self) {
        self.keys.clear()
        self.vals.clear()
    }

    /// Serializes all parameters into `application/x-www-form-urlencoded` format (without leading `'?'`).
    pub fn to_str(self) -> str {
        let n = self.keys.len()
        if n == 0 { return "" }
        var sb = StringBuilder.with_capacity(n * 16)
        var i: i64 = 0
        while i < n {
            if i > 0 { sb.push_byte(38) }
            sb.push_str(form_encode(self.keys.get(i)))
            sb.push_byte(61)
            sb.push_str(form_encode(self.vals.get(i)))
            i += 1
        }
        sb.finish()
    }
}

// ===========================================================================
// Internal URL Parsing Helpers
// ===========================================================================

fn url_invalid() -> Url {
    Url {
        valid: false,
        has_authority: false,
        has_userinfo: false,
        has_password: false,
        has_query: false,
        has_fragment: false,
        scheme: "",
        username: "",
        password: "",
        host: "",
        port: -1,
        path: "",
        query: "",
        fragment: "",
    }
}

// Parses unsigned decimal port in `0..65535`. Returns `-1` if empty, `-2` if invalid.
fn parse_port_str(s: str) -> i64 {
    let n = str.len(s)
    if n == 0 { return -1 }
    var val: i64 = 0
    var i: i64 = 0
    while i < n {
        let b = str.byte_at(s, i)
        if !is_ascii_digit(b) { return -2 }
        val = val * 10 + (b - 48)
        if val > 65535 { return -2 }
        i += 1
    }
    val
}

// Returns index of ':' ending a valid RFC 3986 scheme at `s[start..end]`, or `-1` if none.
fn find_scheme_end(s: str, start: i64, end: i64) -> i64 {
    if start >= end { return -1 }
    if !is_ascii_alpha(str.byte_at(s, start)) { return -1 }
    var i = start + 1
    while i < end {
        let b = str.byte_at(s, i)
        if b == 58 { return i }
        if !is_scheme_char(b) { return -1 }
        i += 1
    }
    -1
}

fn format_host_for_authority(host: str) -> str {
    if str.len(host) == 0 { return "" }
    if str.contains(host, ":") && !str.starts_with(host, "[") {
        return str.concat("[", str.concat(host, "]"))
    }
    str.concat(host, "")
}

// An IPv4 tail in an IPv6 literal occupies two 16-bit groups.
fn valid_ipv4_tail(host: str, start: i64, end: i64) -> bool {
    var pos = start
    var parts: i64 = 0
    while pos < end {
        let first = pos
        var value: i64 = 0
        while pos < end && is_ascii_digit(str.byte_at(host, pos)) {
            value = value * 10 + str.byte_at(host, pos) - 48
            pos += 1
            if value > 255 || pos - first > 3 { return false }
        }
        if pos == first || (pos - first > 1 && str.byte_at(host, first) == 48) { return false }
        parts += 1
        if pos == end { return parts == 4 }
        if str.byte_at(host, pos) != 46 { return false }
        pos += 1
    }
    false
}

// Validate a bracketed IPv6 literal. A single "::" may stand for one or
// more groups, and an optional scope identifier starts with an escaped '%'.
fn valid_ipv6(host: str) -> bool {
    var end = str.len(host) - 1
    if end < 3 || str.byte_at(host, end) != 93 { return false }
    let zone = str.find(host, "%")
    if zone >= 0 {
        if zone + 3 >= end || str.byte_at(host, zone + 1) != 50 || str.byte_at(host, zone + 2) != 53 {
            return false
        }
        var zi = zone + 3
        while zi < end {
            if !is_unreserved(str.byte_at(host, zi)) { return false }
            zi += 1
        }
        end = zone
    }
    var pos: i64 = 1
    var groups: i64 = 0
    var compressed = false
    if str.byte_at(host, pos) == 58 {
        if pos + 1 >= end || str.byte_at(host, pos + 1) != 58 { return false }
        compressed = true
        pos += 2
    }
    while pos < end {
        let start = pos
        while pos < end && hex_val(str.byte_at(host, pos)) >= 0 { pos += 1 }
        if pos == start || pos - start > 4 { return false }
        if pos < end && str.byte_at(host, pos) == 46 {
            if !valid_ipv4_tail(host, start, end) { return false }
            groups += 2
            break
        }
        groups += 1
        if pos == end { break }
        if str.byte_at(host, pos) != 58 || pos + 1 >= end { return false }
        pos += 1
        if str.byte_at(host, pos) == 58 {
            if compressed { return false }
            compressed = true
            pos += 1
        }
    }
    if compressed { groups < 8 } else { groups == 8 }
}

fn valid_host(host: str, scheme: str) -> bool {
    let n = str.len(host)
    if n == 0 { return !is_network_host_required_scheme(scheme) }
    if str.byte_at(host, 0) == 91 { return valid_ipv6(host) }
    var i: i64 = 0
    while i < n {
        let b = str.byte_at(host, i)
        if is_forbidden_host_byte(b) { return false }
        if b == 37 {
            if i + 2 >= n { return false }
            let hi = hex_val(str.byte_at(host, i + 1))
            let lo = hex_val(str.byte_at(host, i + 2))
            if hi < 0 || lo < 0 { return false }
            let decoded = (hi << 4) | lo
            if decoded < 128 && is_forbidden_host_byte(decoded) { return false }
            i += 2
        }
        i += 1
    }
    true
}

fn parse_authority(mut u: Url, auth: str) -> bool {
    let end = str.len(auth)
    let at = str.rfind(auth, "@")
    if at >= 0 {
        u.has_userinfo = true
        let colon = str.find(auth, ":")
        if colon >= 0 && colon < at {
            u.has_password = true
            u.username = decode_range(auth, 0, colon, false)
            u.password = decode_range(auth, colon + 1, at, false)
        } else {
            u.username = decode_range(auth, 0, at, false)
        }
    }

    let start = at + 1
    var host_end = end
    if start < end && str.byte_at(auth, start) == 91 {
        let rb = str.find_from(auth, "]", start)
        if rb < 0 { return false }
        host_end = rb + 1
        if host_end < end && str.byte_at(auth, host_end) != 58 { return false }
    } else {
        let colon = str.find_from(auth, ":", start)
        if colon >= 0 { host_end = colon }
    }
    if host_end == start && (u.has_userinfo || host_end < end) { return false }
    if host_end < end {
        u.port = parse_port_str(str.slice(auth, host_end + 1, end))
        if u.port == -2 { return false }
    }
    u.host = str.to_lower(str.slice(auth, start, host_end))
    valid_host(u.host, u.scheme)
}

// Both absolute URLs and relative references use the same suffix syntax.
// The returned index marks the end of the path, or -1 for a control byte.
fn parse_suffix(mut u: Url, raw: str, start: i64, end: i64) -> i64 {
    var hash = end
    var q = end
    var pos = start
    while pos < end {
        let b = str.byte_at(raw, pos)
        if b < 32 || b == 127 { return -1 }
        if b == 35 && hash == end { hash = pos }
        if b == 63 && q == end && hash == end { q = pos }
        pos += 1
    }
    if hash < end {
        u.has_fragment = true
        u.fragment = str.slice(raw, hash + 1, end)
    }
    if q < hash {
        u.has_query = true
        u.query = str.slice(raw, q + 1, hash)
        return q
    }
    hash
}

// Escape data that would be interpreted as a component delimiter on reparse.
// The builder also accepts already-escaped paths and query parameters.
fn encode_part(raw: str, path: bool) -> str {
    let n = str.len(raw)
    var sb = StringBuilder.with_capacity(n)
    var i: i64 = 0
    while i < n {
        let b = str.byte_at(raw, i)
        if b == 37 && i + 2 < n && hex_val(str.byte_at(raw, i + 1)) >= 0 && hex_val(str.byte_at(raw, i + 2)) >= 0 {
            sb.push_slice(raw, i, i + 3)
            i += 3
            continue
        }
        if is_unreserved(b) || (is_uri_reserved(b) && b != 35 && (!path || b != 63)) {
            sb.push_byte(b)
        } else {
            push_pct_byte(mut sb, b)
        }
        i += 1
    }
    sb.finish()
}

fn copy_base(u: Url) -> Url {
    Url {
        valid: u.valid,
        scheme: str.concat(u.scheme, ""),
        has_authority: u.has_authority,
        has_userinfo: u.has_userinfo,
        has_password: u.has_password,
        username: str.concat(u.username, ""),
        password: str.concat(u.password, ""),
        host: str.concat(u.host, ""),
        port: u.port,
        path: "",
        has_query: false,
        query: "",
        has_fragment: false,
        fragment: "",
    }
}

fn copy_url(u: Url) -> Url {
    var out = copy_base(u)
    out.path = str.concat(u.path, "")
    out.has_query = u.has_query
    out.query = str.concat(u.query, "")
    out.has_fragment = u.has_fragment
    out.fragment = str.concat(u.fragment, "")
    out
}

// ===========================================================================
// `Url` Public API
// ===========================================================================

impl Url {
    /// Parses an absolute URL. Common network schemes require a host.
    /// On malformed input, returns a URL with `valid == false`.
    pub fn parse(raw: str) -> Url {
        Url.parse_absolute(raw, false)
    }

    // RFC 3986 resolution accepts a rootless URI with its own scheme (e.g.
    // "http:g"). Standalone network URL parsing requires an authority.
    fn parse_absolute(raw: str, allow_rootless: bool) -> Url {
        var start: i64 = 0
        var end = str.len(raw)
        while start < end && is_ascii_ws(str.byte_at(raw, start)) { start += 1 }
        while end > start && is_ascii_ws(str.byte_at(raw, end - 1)) { end -= 1 }

        let colon = find_scheme_end(raw, start, end)
        if colon < 0 { return url_invalid() }
        var u = url_invalid()
        u.scheme = str.to_lower(str.slice(raw, start, colon))
        var pos = colon + 1
        let path_end = parse_suffix(mut u, raw, pos, end)
        if path_end < 0 { return url_invalid() }
        if pos + 1 < path_end && str.byte_at(raw, pos) == 47 && str.byte_at(raw, pos + 1) == 47 {
            u.has_authority = true
            pos += 2
            let auth_start = pos
            while pos < path_end && str.byte_at(raw, pos) != 47 { pos += 1 }
            if !parse_authority(mut u, str.slice(raw, auth_start, pos)) { return url_invalid() }
        } else if is_network_host_required_scheme(u.scheme) {
            if !allow_rootless || pos == path_end || str.byte_at(raw, pos) == 47 { return url_invalid() }
        }
        u.path = str.slice(raw, pos, path_end)
        u.valid = true
        u
    }

    /// Creates a URL from a scheme and a host, accepting IPv6 with or without brackets.
    pub fn new(scheme: str, host: str) -> Url {
        let n = str.len(scheme)
        if n == 0 || !is_ascii_alpha(str.byte_at(scheme, 0)) { return url_invalid() }
        var i: i64 = 1
        while i < n {
            if !is_scheme_char(str.byte_at(scheme, i)) { return url_invalid() }
            i += 1
        }
        var u = url_invalid()
        u.scheme = str.to_lower(scheme)
        u.host = str.to_lower(format_host_for_authority(host))
        if !valid_host(u.host, u.scheme) { return url_invalid() }
        u.has_authority = str.len(host) > 0 || str.eq(u.scheme, "file")
        u.valid = true
        u
    }

    /// Returns `true` if this `Url` was parsed/constructed validly.
    pub fn is_valid(self) -> bool {
        self.valid
    }

    /// Returns the IANA default port for `self.scheme`, or `-1` if unknown.
    pub fn default_port(self) -> i64 {
        default_port(self.scheme)
    }

    /// Returns `self.port` if explicitly specified (`>= 0`), otherwise `default_port(self.scheme)`.
    pub fn port_or_default(self) -> i64 {
        if self.port >= 0 { return self.port }
        default_port(self.scheme)
    }

    /// Returns `host` with surrounding IPv6 brackets `[` `]` stripped (ready for `TcpStream.connect`).
    pub fn hostname(self) -> str {
        let n = str.len(self.host)
        if n >= 2 && str.byte_at(self.host, 0) == 91 && str.byte_at(self.host, n - 1) == 93 {
            return str.slice(self.host, 1, n - 1)
        }
        str.concat(self.host, "")
    }

    /// Returns the percent-decoded path component (`percent_decode(self.path)`).
    pub fn decoded_path(self) -> str {
        percent_decode(self.path)
    }

    /// Returns the serialized RFC 3986 authority (`[user[:pass]@]host[:port]`).
    pub fn authority(self) -> str {
        if !self.valid { return "" }
        var sb = StringBuilder.with_capacity(64)
        if self.has_userinfo {
            sb.push_str(percent_encode_component(self.username))
            if self.has_password {
                sb.push_byte(58)
                sb.push_str(percent_encode_component(self.password))
            }
            sb.push_byte(64)
        }
        sb.push_str(self.host)
        if self.port >= 0 {
            sb.push_byte(58)
            sb.push_i64(self.port)
        }
        sb.finish()
    }

    /// Returns `scheme://host[:non-default-port]` or `""` if the URL is invalid or has no host.
    pub fn origin(self) -> str {
        if !self.valid || str.len(self.host) == 0 { return "" }
        var sb = StringBuilder.with_capacity(64)
        sb.push_str(self.scheme)
        sb.push_str("://")
        sb.push_str(self.host)
        let def_p = default_port(self.scheme)
        if self.port >= 0 && self.port != def_p {
            sb.push_byte(58)
            sb.push_i64(self.port)
        }
        sb.finish()
    }

    /// Returns the HTTP request-target (`path` defaulting to `"/"` when empty, plus optional `?query`).
    pub fn path_and_query(self) -> str {
        if !self.valid { return "" }
        let p = if str.len(self.path) == 0 { "/" } else { self.path }
        if self.has_query {
            return str.concat(p, str.concat("?", self.query))
        }
        str.concat(p, "")
    }

    /// Serializes this `Url` back into its canonical RFC 3986 string representation.
    pub fn to_str(self) -> str {
        if !self.valid { return "" }
        var sb = StringBuilder.with_capacity(128)
        sb.push_str(self.scheme)
        sb.push_byte(58)
        if self.has_authority {
            sb.push_str("//")
            sb.push_str(self.authority())
            if str.len(self.path) > 0 && str.byte_at(self.path, 0) != 47 {
                sb.push_byte(47)
            }
        }
        sb.push_str(self.path)
        if self.has_query {
            sb.push_byte(63)
            sb.push_str(self.query)
        }
        if self.has_fragment {
            sb.push_byte(35)
            sb.push_str(self.fragment)
        }
        sb.finish()
    }

    /// Parses `self.query` into an order-preserving, multi-value `QueryParams`.
    pub fn query_params(self) -> QueryParams {
        QueryParams.parse_from(self.query, 0)
    }

    /// Removes path dot segments and omits a redundant default port.
    pub fn normalize(self) -> Url {
        if !self.valid { return url_invalid() }
        var out = copy_url(self)
        out.path = normalize_path(self.path)
        if self.port == default_port(self.scheme) { out.port = -1 }
        out
    }

    /// Resolves a relative or absolute URI reference against this base per RFC 3986 §5.2.
    pub fn resolve(self, rel: str) -> Url {
        if !self.valid { return url_invalid() }
        var start: i64 = 0
        var end = str.len(rel)
        while start < end && is_ascii_ws(str.byte_at(rel, start)) { start += 1 }
        while end > start && is_ascii_ws(str.byte_at(rel, end - 1)) { end -= 1 }

        let absolute = find_scheme_end(rel, start, end) >= 0
        let network = start + 1 < end && str.byte_at(rel, start) == 47 && str.byte_at(rel, start + 1) == 47
        if absolute || network {
            let full = if network { str.concat(self.scheme, str.concat(":", str.slice(rel, start, end))) }
                       else { str.slice(rel, start, end) }
            var parsed = Url.parse_absolute(full, true)
            if parsed.valid { parsed.path = normalize_path(parsed.path) }
            return parsed
        }

        var out = copy_base(self)
        let path_end = parse_suffix(mut out, rel, start, end)
        if path_end < 0 { return url_invalid() }
        if start == path_end {
            out.path = str.concat(self.path, "")
            // A present but empty '?' overrides the base query.
            if !out.has_query {
                out.has_query = self.has_query
                out.query = str.concat(self.query, "")
            }
            return out
        }

        let path = str.slice(rel, start, path_end)
        if str.byte_at(path, 0) == 47 {
            out.path = normalize_path(path)
        } else if self.has_authority && str.len(self.path) == 0 {
            out.path = normalize_path(str.concat("/", path))
        } else {
            let prefix = str.slice(self.path, 0, str.rfind(self.path, "/") + 1)
            out.path = normalize_path(str.concat(prefix, path))
        }
        out
    }

    /// Sets the explicit port, or clears it if `port == -1`.
    pub fn with_port(self, port: i64) -> Url {
        if !self.valid || port < -1 || port > 65535 { return url_invalid() }
        if port >= 0 && str.len(self.host) == 0 { return url_invalid() }
        var out = copy_url(self)
        out.port = port
        out
    }

    /// Replaces the path, preserving existing escapes and escaping literal '?' and '#'.
    pub fn with_path(self, path: str) -> Url {
        if !self.valid { return url_invalid() }
        var out = copy_url(self)
        let p = encode_part(path, true)
        if self.has_authority && str.len(p) > 0 && str.byte_at(p, 0) != 47 {
            out.path = str.concat("/", p)
        } else {
            out.path = p
        }
        out
    }

    /// Replaces the query. Use `""` to remove it or `"?"` for a present, empty query.
    pub fn with_query(self, query: str) -> Url {
        if !self.valid { return url_invalid() }
        var out = copy_url(self)
        let start = if str.starts_with(query, "?") { 1 } else { 0 }
        out.has_query = str.len(query) > 0
        out.query = encode_part(str.slice(query, start, str.len(query)), false)
        out
    }

    /// Returns a copy with a query serialized from `qp`.
    pub fn with_query_params(self, qp: QueryParams) -> Url {
        self.with_query(qp.to_str())
    }

    /// Replaces the fragment. Use `""` to remove it or `"#"` for a present, empty fragment.
    pub fn with_fragment(self, fragment: str) -> Url {
        if !self.valid { return url_invalid() }
        var out = copy_url(self)
        let start = if str.starts_with(fragment, "#") { 1 } else { 0 }
        out.has_fragment = str.len(fragment) > 0
        out.fragment = encode_part(str.slice(fragment, start, str.len(fragment)), false)
        out
    }

    /// Replaces user information. Two empty strings remove it.
    pub fn with_userinfo(self, username: str, password: str) -> Url {
        if !self.valid { return url_invalid() }
        let present = str.len(username) > 0 || str.len(password) > 0
        if present && str.len(self.host) == 0 { return url_invalid() }
        var out = copy_url(self)
        out.has_userinfo = present
        out.has_password = str.len(password) > 0
        out.username = str.concat(username, "")
        out.password = str.concat(password, "")
        out
    }
}

/// Module-level shorthand for `Url.parse(raw)`.
pub fn parse(raw: str) -> Url {
    Url.parse(raw)
}
