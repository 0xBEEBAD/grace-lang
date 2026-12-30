# `std.url`

```grace
use std.url
```

URL parsing, reference resolution and query parameters in Grace.

Supports hierarchical URLs with ASCII hosts, IPv6 literals and percent-decoded
credentials, as well as opaque URIs such as `mailto:`. Paths, queries and
fragments retain their escaping. Use `decoded_path()` and `query_params()`
for the decoded values. Resolution follows RFC 3986 §5.2.

`QueryParams` preserves repeated keys and insertion order and uses
`application/x-www-form-urlencoded` encoding for keys and values.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/url.grace)

## Types & Structs

### `Url` · [L21](https://github.com/egoist/grace/blob/master/std/url.grace#L21)

```grace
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
```

Parsed URL components.

- `valid` is `true` iff parsing succeeded.
- `scheme` and `host` are ASCII-lowercased.
- IPv6 literal hosts retain RFC 3986 brackets (e.g. `"[::1]"`); use `hostname()` to strip them.
- `port` is `-1` when no explicit port was specified (use `port_or_default()` for scheme defaults).
- `query` and `fragment` omit their delimiters. Presence flags distinguish
  empty components from missing ones, for example `/path?` from `/path`.

### `QueryParams` · [L39](https://github.com/egoist/grace/blob/master/std/url.grace#L39)

```grace
pub struct QueryParams {
    pub keys: StrVec,
    pub vals: StrVec,
}
```

Order-preserving, multi-value URL query parameter list.

## Functions

### `percent_encode` · [L117](https://github.com/egoist/grace/blob/master/std/url.grace#L117)

```grace
pub fn percent_encode(s: str) -> str
```

Percent-encodes `s` preserving RFC 3986 unreserved and URI structural reserved characters.
Spaces, `%`, unsafe ASCII delimiters, control bytes, and UTF-8 bytes >= 0x80 are `%XX`-encoded.

### `percent_encode_component` · [L135](https://github.com/egoist/grace/blob/master/std/url.grace#L135)

```grace
pub fn percent_encode_component(s: str) -> str
```

Strictly percent-encodes a single URI component per RFC 3986 §2.3.
Preserves only unreserved bytes (`A-Z`, `a-z`, `0-9`, `-`, `.`, `_`, `~`); encodes everything else as `%XX`.

### `percent_decode` · [L175](https://github.com/egoist/grace/blob/master/std/url.grace#L175)

```grace
pub fn percent_decode(s: str) -> str
```

Decodes `%XX` escapes, preserving invalid escapes and `%00` literally.

### `form_encode` · [L180](https://github.com/egoist/grace/blob/master/std/url.grace#L180)

```grace
pub fn form_encode(s: str) -> str
```

Encodes form data. Space becomes `+` and only alphanumerics and `*-._` pass through.

### `form_decode` · [L199](https://github.com/egoist/grace/blob/master/std/url.grace#L199)

```grace
pub fn form_decode(s: str) -> str
```

Decodes form data like `percent_decode`, also converting literal `+` to space.

### `default_port` · [L208](https://github.com/egoist/grace/blob/master/std/url.grace#L208)

```grace
pub fn default_port(scheme: str) -> i64
```

Returns the IANA default port for well-known URL schemes (case-insensitive), or `-1` if none.

### `normalize_path` · [L231](https://github.com/egoist/grace/blob/master/std/url.grace#L231)

```grace
pub fn normalize_path(path: str) -> str
```

Removes `.` and `..` dot segments according to RFC 3986 §5.2.4 (`remove_dot_segments`).

### `parse` · [L1029](https://github.com/egoist/grace/blob/master/std/url.grace#L1029)

```grace
pub fn parse(raw: str) -> Url
```

Module-level shorthand for `Url.parse(raw)`.

## Methods

### `QueryParams.new` · [L281](https://github.com/egoist/grace/blob/master/std/url.grace#L281)

```grace
pub fn new() -> QueryParams
```

Creates an empty `QueryParams` collection.

### `QueryParams.parse` · [L290](https://github.com/egoist/grace/blob/master/std/url.grace#L290)

```grace
pub fn parse(q: str) -> QueryParams
```

Parses a query string (with or without leading `'?'`) into order-preserving `QueryParams`.
Decodes keys and values using `form_decode` (`'+'` -> space, `%XX` -> byte).

### `QueryParams.len` · [L329](https://github.com/egoist/grace/blob/master/std/url.grace#L329)

```grace
pub fn len(self) -> i64
```

Returns the number of key-value pairs (including duplicate keys).

### `QueryParams.is_empty` · [L334](https://github.com/egoist/grace/blob/master/std/url.grace#L334)

```grace
pub fn is_empty(self) -> bool
```

Returns `true` if there are no parameters.

### `QueryParams.key_at` · [L339](https://github.com/egoist/grace/blob/master/std/url.grace#L339)

```grace
pub fn key_at(self, idx: i64) -> str
```

Returns the key at index `idx` (or `""` if out of bounds).

### `QueryParams.val_at` · [L345](https://github.com/egoist/grace/blob/master/std/url.grace#L345)

```grace
pub fn val_at(self, idx: i64) -> str
```

Returns the value at index `idx` (or `""` if out of bounds).

### `QueryParams.get` · [L351](https://github.com/egoist/grace/blob/master/std/url.grace#L351)

```grace
pub fn get(self, key: str) -> str
```

Returns the first value associated with `key`, or `""` if absent.

### `QueryParams.get_or` · [L364](https://github.com/egoist/grace/blob/master/std/url.grace#L364)

```grace
pub fn get_or(self, key: str, def: str) -> str
```

Returns the first value associated with `key`, or `def` if absent.

### `QueryParams.get_all` · [L377](https://github.com/egoist/grace/blob/master/std/url.grace#L377)

```grace
pub fn get_all(self, key: str) -> StrVec
```

Returns all values associated with `key` in insertion order.

### `QueryParams.has` · [L391](https://github.com/egoist/grace/blob/master/std/url.grace#L391)

```grace
pub fn has(self, key: str) -> bool
```

Returns `true` if `key` is present (even with an empty value).

### `QueryParams.set` · [L405](https://github.com/egoist/grace/blob/master/std/url.grace#L405)

```grace
pub fn set(mut self, key: str, val: str)
```

Sets `key` to a single value `val` (replaces first occurrence in-place and removes duplicates;
appends if `key` was not present).

### `QueryParams.append` · [L439](https://github.com/egoist/grace/blob/master/std/url.grace#L439)

```grace
pub fn append(mut self, key: str, val: str)
```

Appends a new `(key, val)` pair without overwriting existing entries for `key`.

### `QueryParams.remove` · [L445](https://github.com/egoist/grace/blob/master/std/url.grace#L445)

```grace
pub fn remove(mut self, key: str)
```

Removes all entries with key `key`, preserving relative order of remaining entries.

### `QueryParams.clear` · [L467](https://github.com/egoist/grace/blob/master/std/url.grace#L467)

```grace
pub fn clear(mut self)
```

Removes all query parameters.

### `QueryParams.to_str` · [L473](https://github.com/egoist/grace/blob/master/std/url.grace#L473)

```grace
pub fn to_str(self) -> str
```

Serializes all parameters into `application/x-www-form-urlencoded` format (without leading `'?'`).

### `Url.parse` · [L759](https://github.com/egoist/grace/blob/master/std/url.grace#L759)

```grace
pub fn parse(raw: str) -> Url
```

Parses an absolute URL. Common network schemes require a host.
On malformed input, returns a URL with `valid == false`.

### `Url.new` · [L793](https://github.com/egoist/grace/blob/master/std/url.grace#L793)

```grace
pub fn new(scheme: str, host: str) -> Url
```

Creates a URL from a scheme and a host, accepting IPv6 with or without brackets.

### `Url.is_valid` · [L811](https://github.com/egoist/grace/blob/master/std/url.grace#L811)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if this `Url` was parsed/constructed validly.

### `Url.default_port` · [L816](https://github.com/egoist/grace/blob/master/std/url.grace#L816)

```grace
pub fn default_port(self) -> i64
```

Returns the IANA default port for `self.scheme`, or `-1` if unknown.

### `Url.port_or_default` · [L821](https://github.com/egoist/grace/blob/master/std/url.grace#L821)

```grace
pub fn port_or_default(self) -> i64
```

Returns `self.port` if explicitly specified (`>= 0`), otherwise `default_port(self.scheme)`.

### `Url.hostname` · [L827](https://github.com/egoist/grace/blob/master/std/url.grace#L827)

```grace
pub fn hostname(self) -> str
```

Returns `host` with surrounding IPv6 brackets `[` `]` stripped (ready for `TcpStream.connect`).

### `Url.decoded_path` · [L836](https://github.com/egoist/grace/blob/master/std/url.grace#L836)

```grace
pub fn decoded_path(self) -> str
```

Returns the percent-decoded path component (`percent_decode(self.path)`).

### `Url.authority` · [L841](https://github.com/egoist/grace/blob/master/std/url.grace#L841)

```grace
pub fn authority(self) -> str
```

Returns the serialized RFC 3986 authority (`[user[:pass]@]host[:port]`).

### `Url.origin` · [L861](https://github.com/egoist/grace/blob/master/std/url.grace#L861)

```grace
pub fn origin(self) -> str
```

Returns `scheme://host[:non-default-port]` or `""` if the URL is invalid or has no host.

### `Url.path_and_query` · [L876](https://github.com/egoist/grace/blob/master/std/url.grace#L876)

```grace
pub fn path_and_query(self) -> str
```

Returns the HTTP request-target (`path` defaulting to `"/"` when empty, plus optional `?query`).

### `Url.to_str` · [L886](https://github.com/egoist/grace/blob/master/std/url.grace#L886)

```grace
pub fn to_str(self) -> str
```

Serializes this `Url` back into its canonical RFC 3986 string representation.

### `Url.query_params` · [L911](https://github.com/egoist/grace/blob/master/std/url.grace#L911)

```grace
pub fn query_params(self) -> QueryParams
```

Parses `self.query` into an order-preserving, multi-value `QueryParams`.

### `Url.normalize` · [L916](https://github.com/egoist/grace/blob/master/std/url.grace#L916)

```grace
pub fn normalize(self) -> Url
```

Removes path dot segments and omits a redundant default port.

### `Url.resolve` · [L925](https://github.com/egoist/grace/blob/master/std/url.grace#L925)

```grace
pub fn resolve(self, rel: str) -> Url
```

Resolves a relative or absolute URI reference against this base per RFC 3986 §5.2.

### `Url.with_port` · [L968](https://github.com/egoist/grace/blob/master/std/url.grace#L968)

```grace
pub fn with_port(self, port: i64) -> Url
```

Sets the explicit port, or clears it if `port == -1`.

### `Url.with_path` · [L977](https://github.com/egoist/grace/blob/master/std/url.grace#L977)

```grace
pub fn with_path(self, path: str) -> Url
```

Replaces the path, preserving existing escapes and escaping literal '?' and '#'.

### `Url.with_query` · [L990](https://github.com/egoist/grace/blob/master/std/url.grace#L990)

```grace
pub fn with_query(self, query: str) -> Url
```

Replaces the query. Use `""` to remove it or `"?"` for a present, empty query.

### `Url.with_query_params` · [L1000](https://github.com/egoist/grace/blob/master/std/url.grace#L1000)

```grace
pub fn with_query_params(self, qp: QueryParams) -> Url
```

Returns a copy with a query serialized from `qp`.

### `Url.with_fragment` · [L1005](https://github.com/egoist/grace/blob/master/std/url.grace#L1005)

```grace
pub fn with_fragment(self, fragment: str) -> Url
```

Replaces the fragment. Use `""` to remove it or `"#"` for a present, empty fragment.

### `Url.with_userinfo` · [L1015](https://github.com/egoist/grace/blob/master/std/url.grace#L1015)

```grace
pub fn with_userinfo(self, username: str, password: str) -> Url
```

Replaces user information. Two empty strings remove it.

