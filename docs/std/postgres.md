# `std.postgres`

```grace
use std.postgres
```

PostgreSQL client using the version 3 wire protocol over std.net and std.tls.

The client supports prepared statements, binary parameters and result
decoding (scalars, NUMERIC, UUID, JSONB, temporal, network, geometric,
ranges, multiranges and multidimensional binary arrays), streaming cursors,
pipelining, typed binary COPY IN/OUT, LISTEN/NOTIFY, server notices, TLS 1.3
with optional mTLS client certificates and SCRAM-SHA-256-PLUS channel
binding, dual-stack IPv4/IPv6 DNS, TCP keepalives, `.pgpass` lookup and
connection pooling with idle/lifetime eviction and optional session reset.
Configure connections using a URL or keyword/value parameters. Check
is_valid() and last_error() before using a connection, then close it
after use. For authenticated TLS select sslmode=verify-full.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/postgres.grace)

## Types & Structs

### `PgConfig` · [L995](https://github.com/egoist/grace/blob/master/std/postgres.grace#L995)

```grace
pub struct PgConfig {
    pub host: str,
    pub hostaddr: str,
    pub port: i64,
    pub target_session_attrs: str,
    alternates: Vec[PgEndpoint],
    port_list: str,
    pub user: str,
    pub password: str,
    pub database: str,
    pub sslmode: i64,
    pub ssl_direct: bool,
    /// SCRAM channel binding policy: "disable", "prefer" (default), or "require".
    pub channel_binding: str,
    /// Path to PEM CA certificate bundle (`sslrootcert` / `PGSSLROOTCERT`). Ignored when `sslmode=disable`.
    pub sslrootcert: str,
    /// Path to client PEM certificate bundle (`sslcert` / `PGSSLCERT`). Ignored when `sslmode=disable`.
    pub sslcert: str,
    /// Path to client PEM private key (`sslkey` / `PGSSLKEY`). Ignored when `sslmode=disable`.
    pub sslkey: str,
    /// Path to `.pgpass` password file (`passfile` / `PGPASSFILE`).
    pub passfile: str,
    /// Server command-line options passed in StartupMessage (`options` / `PGOPTIONS`).
    pub options: str,
    /// GSSAPI encryption preference: "disable" or "prefer" (default).
    pub gssencmode: str,
    /// TCP keepalive enable (1 = on, 0 = off).
    pub keepalives: i64,
    /// TCP keepalive idle time in seconds (0 = OS default).
    pub keepalives_idle: i64,
    /// TCP keepalive probe interval in seconds (0 = OS default).
    pub keepalives_interval: i64,
    /// TCP keepalive probe count before dropping (0 = OS default).
    pub keepalives_count: i64,
    /// Multi-host load balancing: "disable" (default) or "random".
    pub load_balance_hosts: str,
    pub timeout_ms: i64,
    pub app_name: str,
    pub tls_cfg: TlsConfig,
    parse_error: str,
}
```

PostgreSQL connection configuration parsed from a `postgres://` URI, libpq conninfo,
or `PG*` environment variables.

### `PgNotice` · [L1556](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1556)

```grace
pub struct PgNotice {
    pub valid: bool,
    pub sev: str,
    pub code: str,
    pub msg: str,
    pub det: str,
    pub hnt: str,
}
```

Asynchronous PostgreSQL `NoticeResponse` (`RAISE NOTICE`, warnings, info).

### `PgNotify` · [L1579](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1579)

```grace
pub struct PgNotify {
    pub valid: bool,
    pub backend_pid: i64,
    pub chan: str,
    pub data: str,
}
```

Real-time PostgreSQL `LISTEN` / `NOTIFY` asynchronous notification payload.

### `PgRows` · [L1599](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1599)

```grace
pub struct PgRows {
    pub nrows: i64,
    pub ncols: i64,
    pub affected: i64,
    pub col_names: StrVec,
    pub col_oids: Vec[i64],
    pub col_name_map: StrMap,
    pub vals: Vec[i64],
    pub tags: Bytes,
    pub slab: Bytes,
}
```

Materialized flat-arena PostgreSQL result set (3 contiguous buffers for all rows & cells,
binary-decoded straight from wire frames with zero per-row or per-cell heap allocations).

### `PgArray` · [L1694](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1694)

```grace
pub struct PgArray {
    pub element_oid: i64,
    pub dimensions: Vec[i64],
    pub lower_bounds: Vec[i64],
    refs: Vec[i64],
    data: Bytes,
    raw_bytea: bool,
}
```

Owned array in row-major order. Accessors take zero-based flat indexes.
dimensions and lower_bounds retain the original PostgreSQL subscripts.

### `PgConn` · [L2638](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2638)

```grace
pub struct PgConn {
    pub valid: bool,
    pub closed: bool,
    pub is_tls: bool,
    channel_bound: bool,
    pub sock: TcpStream,
    pub tls: TlsStream,
    pub cfg: PgConfig,

    // Persistent wire buffers (zero per-query malloc!)
    pub rx_buf: Bytes,
    pub rx_pos: i64,
    pub tx_buf: Bytes,

    // Backend state & rich error diagnostics
    pub tx_state: i64,       // 'I'=73 (idle), 'T'=84 (in tx), 'E'=69 (failed tx)
    pub backend_pid: i64,
    pub secret_key: i64,
    pub server_params: Dict,
    pub last_ok: bool,
    pub last_err: str,
    pub last_sqlstate: str,
    pub last_detail: str,
    pub last_hint: str,
    pub last_constraint: str,
    pub last_severity: str,
    pub last_where: str,
    pub last_position: i64,
    pub last_schema: str,
    pub last_table: str,
    pub last_column: str,
    pub last_affected: i64,

    // Connection-level Prepared Statement Cache (SoA!)
    pub stmt_seq: i64,
    pub stmt_epoch: i64,
    pub invalidate_on_ready: bool,
    pub stmt_sql_map: StrMap,     // sql -> sid (0-based)
    pub stmt_names: StrVec,       // server statement name ("g1", "g2", ...)
    pub stmt_p_start: Vec[i64],   // param_oids slice start
    pub stmt_p_count: Vec[i64],   // param count
    pub stmt_param_oids: Vec[i64],
    pub stmt_c_start: Vec[i64],   // col_names/oids/fmts slice start
    pub stmt_c_count: Vec[i64],   // col count
    pub stmt_col_names: StrVec,
    pub stmt_col_oids: Vec[i64],
    pub stmt_col_fmts: Vec[i64],
    pub stmt_generation: Vec[i64],
    pub stmt_last_rows: Vec[i64],
    stmt_last_slab: Vec[i64],
    stmt_row_meta: Vec[PgRowMeta],
    pub tmp_meta: Vec[i64],

    // Queued asynchronous LISTEN/NOTIFY notifications
    pub notify_pids: Vec[i64],
    pub notify_chans: StrVec,
    pub notify_payloads: StrVec,
    pub notify_head: i64,

    // Queued asynchronous NoticeResponse messages (bounded to 256)
    notice_sevs: StrVec,
    notice_codes: StrVec,
    notice_msgs: StrVec,
    notice_dets: StrVec,
    notice_hints: StrVec,
    notice_head: i64,

    // COPY direction and frontend message type for protocol recovery.
    pub in_copy: bool,
    pub out_copy: bool,
    pub copy_request: i64,
    copy_epoch: i64,
    pub copy_completed: bool,
    // The pipeline owns the next backend messages until ReadyForQuery.
    pub active_pipeline: bool,
    open_portals: i64,
}
```

Live PostgreSQL v3.0 wire-protocol connection with optional pure-Grace TLS 1.3,
persistent zero-copy RX/TX buffers, prepared statement cache, pipelining, COPY IN/OUT, and LISTEN/NOTIFY.

### `PgStmt` · [L4230](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4230)

```grace
pub struct PgStmt {
    pub conn: PgConn,
    pub sid: i64,
    generation: i64,
    epoch: i64,
    pub sql: str,
    pub params: PgParams,
    pub next_bind: i64,
    pub bound_count: i64,
}
```

Cached server-side PostgreSQL prepared statement with automatic binary wire encoding,
fluent chainable binding, and zero-allocation scalar/exec fast paths.

### `PgCursor` · [L5710](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5710)

```grace
pub struct PgCursor {
    pub conn: PgConn,
    pub sid: i64,
    generation: i64,
    epoch: i64,
    pub portal: str,
    pub done: bool,
    pub cur_rows: PgRows,
}
```

Streaming PostgreSQL Extended Query portal cursor for bounded-memory batch fetching.

### `PgPipeline` · [L5817](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5817)

```grace
pub struct PgPipeline {
    pub conn: PgConn,
    pub sids: Vec[i64],
    generations: Vec[i64],
    pub flushed: bool,
    pub read_idx: i64,
    pub cur_rows: PgRows,
    pub cur_scalar_i64: i64,
    pub cur_affected: i64,
    // Keep queued wire bytes separate from the connection's scratch buffer.
    // Preparing another statement before sync must not discard earlier binds.
    pending: Bytes,
    epoch: i64,
    failed: bool,
}
```

Batch bound statements behind one Sync. After flushing, drain all results
before using the connection for another command.

### `PgBinaryReader` · [L6167](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6167)

```grace
pub struct PgBinaryReader {
    conn: PgConn,
    epoch: i64,
    fields: i64,
    buf: Bytes,
    data: Bytes,
    data_ptr: i64,
    pos: i64,
    refs: Vec[i64],
    refs_ptr: i64,
    count: i64,
    done: bool,
    result: i64,
}
```

Row-oriented binary COPY TO STDOUT. Advance with next(), then read the
current fields by zero-based index. finish() drains an early exit.

### `PgBinaryCopy` · [L6493](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6493)

```grace
pub struct PgBinaryCopy {
    conn: PgConn,
    epoch: i64,
    fields: i64,
    remaining: i64,
    buf: Bytes,
    flushed_first: bool,
    done: bool,
}
```

Buffered binary COPY FROM STDIN writer. Start each record with row(),
then supply fields in server order and finish() once for the whole stream.
Choose the exact PostgreSQL wire width for each field.

### `PgPool` · [L7779](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7779)

```grace
pub struct PgPool {
    pub cfg: PgConfig,
    pub max_conns: i64,
    pub active: i64,
    pub max_idle_ms: i64,
    pub max_lifetime_ms: i64,
    pub reset_on_release: bool,
    pub closed: bool,
    pub mu: Mutex,
    pub idle: Vec[PgConnSlot],
    leased: HashSet,
    leased_created: Vec[i64], // pairs of (conn_ptr, created_ns)
}
```

Thread-safe (`Mutex`-protected) unlimited-capacity PostgreSQL connection pool reusing
authenticated connections and warm server-side prepared statement caches across requests.

## Constants

### `PG_NULL` · [L39](https://github.com/egoist/grace/blob/master/std/postgres.grace#L39)

```grace
pub const PG_NULL: i64  = 0
```

PostgreSQL decoded value tags (matching `std.sqlite` conventions).

### `PG_INT` · [L40](https://github.com/egoist/grace/blob/master/std/postgres.grace#L40)

```grace
pub const PG_INT: i64   = 1
```

### `PG_FLOAT` · [L41](https://github.com/egoist/grace/blob/master/std/postgres.grace#L41)

```grace
pub const PG_FLOAT: i64 = 2
```

### `PG_BOOL` · [L42](https://github.com/egoist/grace/blob/master/std/postgres.grace#L42)

```grace
pub const PG_BOOL: i64  = 3
```

### `PG_TEXT` · [L43](https://github.com/egoist/grace/blob/master/std/postgres.grace#L43)

```grace
pub const PG_TEXT: i64  = 4
```

### `PG_BYTES` · [L44](https://github.com/egoist/grace/blob/master/std/postgres.grace#L44)

```grace
pub const PG_BYTES: i64 = 5
```

### `OID_BOOL` · [L47](https://github.com/egoist/grace/blob/master/std/postgres.grace#L47)

```grace
pub const OID_BOOL: i64             = 16
```

Standard PostgreSQL built-in scalar type OIDs.

### `OID_BYTEA` · [L48](https://github.com/egoist/grace/blob/master/std/postgres.grace#L48)

```grace
pub const OID_BYTEA: i64            = 17
```

### `OID_CHAR` · [L49](https://github.com/egoist/grace/blob/master/std/postgres.grace#L49)

```grace
pub const OID_CHAR: i64             = 18
```

### `OID_NAME` · [L50](https://github.com/egoist/grace/blob/master/std/postgres.grace#L50)

```grace
pub const OID_NAME: i64             = 19
```

### `OID_INT8` · [L51](https://github.com/egoist/grace/blob/master/std/postgres.grace#L51)

```grace
pub const OID_INT8: i64             = 20
```

### `OID_INT2` · [L52](https://github.com/egoist/grace/blob/master/std/postgres.grace#L52)

```grace
pub const OID_INT2: i64             = 21
```

### `OID_INT4` · [L53](https://github.com/egoist/grace/blob/master/std/postgres.grace#L53)

```grace
pub const OID_INT4: i64             = 23
```

### `OID_TEXT` · [L54](https://github.com/egoist/grace/blob/master/std/postgres.grace#L54)

```grace
pub const OID_TEXT: i64             = 25
```

### `OID_OID` · [L55](https://github.com/egoist/grace/blob/master/std/postgres.grace#L55)

```grace
pub const OID_OID: i64              = 26
```

### `OID_JSON` · [L56](https://github.com/egoist/grace/blob/master/std/postgres.grace#L56)

```grace
pub const OID_JSON: i64             = 114
```

### `OID_XML` · [L57](https://github.com/egoist/grace/blob/master/std/postgres.grace#L57)

```grace
pub const OID_XML: i64              = 142
```

### `OID_POINT` · [L58](https://github.com/egoist/grace/blob/master/std/postgres.grace#L58)

```grace
pub const OID_POINT: i64            = 600
```

### `OID_LSEG` · [L59](https://github.com/egoist/grace/blob/master/std/postgres.grace#L59)

```grace
pub const OID_LSEG: i64             = 601
```

### `OID_PATH` · [L60](https://github.com/egoist/grace/blob/master/std/postgres.grace#L60)

```grace
pub const OID_PATH: i64             = 602
```

### `OID_BOX` · [L61](https://github.com/egoist/grace/blob/master/std/postgres.grace#L61)

```grace
pub const OID_BOX: i64              = 603
```

### `OID_POLYGON` · [L62](https://github.com/egoist/grace/blob/master/std/postgres.grace#L62)

```grace
pub const OID_POLYGON: i64          = 604
```

### `OID_LINE` · [L63](https://github.com/egoist/grace/blob/master/std/postgres.grace#L63)

```grace
pub const OID_LINE: i64             = 628
```

### `OID_CIDR` · [L64](https://github.com/egoist/grace/blob/master/std/postgres.grace#L64)

```grace
pub const OID_CIDR: i64             = 650
```

### `OID_FLOAT4` · [L65](https://github.com/egoist/grace/blob/master/std/postgres.grace#L65)

```grace
pub const OID_FLOAT4: i64           = 700
```

### `OID_FLOAT8` · [L66](https://github.com/egoist/grace/blob/master/std/postgres.grace#L66)

```grace
pub const OID_FLOAT8: i64           = 701
```

### `OID_CIRCLE` · [L67](https://github.com/egoist/grace/blob/master/std/postgres.grace#L67)

```grace
pub const OID_CIRCLE: i64           = 718
```

### `OID_MACADDR8` · [L68](https://github.com/egoist/grace/blob/master/std/postgres.grace#L68)

```grace
pub const OID_MACADDR8: i64         = 774
```

### `OID_MONEY` · [L69](https://github.com/egoist/grace/blob/master/std/postgres.grace#L69)

```grace
pub const OID_MONEY: i64            = 790
```

### `OID_MACADDR` · [L70](https://github.com/egoist/grace/blob/master/std/postgres.grace#L70)

```grace
pub const OID_MACADDR: i64          = 829
```

### `OID_INET` · [L71](https://github.com/egoist/grace/blob/master/std/postgres.grace#L71)

```grace
pub const OID_INET: i64             = 869
```

### `OID_BPCHAR` · [L72](https://github.com/egoist/grace/blob/master/std/postgres.grace#L72)

```grace
pub const OID_BPCHAR: i64           = 1042
```

### `OID_VARCHAR` · [L73](https://github.com/egoist/grace/blob/master/std/postgres.grace#L73)

```grace
pub const OID_VARCHAR: i64          = 1043
```

### `OID_DATE` · [L74](https://github.com/egoist/grace/blob/master/std/postgres.grace#L74)

```grace
pub const OID_DATE: i64             = 1082
```

### `OID_TIME` · [L75](https://github.com/egoist/grace/blob/master/std/postgres.grace#L75)

```grace
pub const OID_TIME: i64             = 1083
```

### `OID_TIMESTAMP` · [L76](https://github.com/egoist/grace/blob/master/std/postgres.grace#L76)

```grace
pub const OID_TIMESTAMP: i64        = 1114
```

### `OID_TIMESTAMPTZ` · [L77](https://github.com/egoist/grace/blob/master/std/postgres.grace#L77)

```grace
pub const OID_TIMESTAMPTZ: i64      = 1184
```

### `OID_INTERVAL` · [L78](https://github.com/egoist/grace/blob/master/std/postgres.grace#L78)

```grace
pub const OID_INTERVAL: i64         = 1186
```

### `OID_TIMETZ` · [L79](https://github.com/egoist/grace/blob/master/std/postgres.grace#L79)

```grace
pub const OID_TIMETZ: i64           = 1266
```

### `OID_BIT` · [L80](https://github.com/egoist/grace/blob/master/std/postgres.grace#L80)

```grace
pub const OID_BIT: i64              = 1560
```

### `OID_VARBIT` · [L81](https://github.com/egoist/grace/blob/master/std/postgres.grace#L81)

```grace
pub const OID_VARBIT: i64           = 1562
```

### `OID_NUMERIC` · [L82](https://github.com/egoist/grace/blob/master/std/postgres.grace#L82)

```grace
pub const OID_NUMERIC: i64          = 1700
```

### `OID_UUID` · [L83](https://github.com/egoist/grace/blob/master/std/postgres.grace#L83)

```grace
pub const OID_UUID: i64             = 2950
```

### `OID_JSONB` · [L84](https://github.com/egoist/grace/blob/master/std/postgres.grace#L84)

```grace
pub const OID_JSONB: i64            = 3802
```

### `OID_INT4RANGE` · [L85](https://github.com/egoist/grace/blob/master/std/postgres.grace#L85)

```grace
pub const OID_INT4RANGE: i64        = 3904
```

### `OID_NUMRANGE` · [L86](https://github.com/egoist/grace/blob/master/std/postgres.grace#L86)

```grace
pub const OID_NUMRANGE: i64         = 3906
```

### `OID_TSRANGE` · [L87](https://github.com/egoist/grace/blob/master/std/postgres.grace#L87)

```grace
pub const OID_TSRANGE: i64          = 3908
```

### `OID_TSTZRANGE` · [L88](https://github.com/egoist/grace/blob/master/std/postgres.grace#L88)

```grace
pub const OID_TSTZRANGE: i64        = 3910
```

### `OID_DATERANGE` · [L89](https://github.com/egoist/grace/blob/master/std/postgres.grace#L89)

```grace
pub const OID_DATERANGE: i64        = 3912
```

### `OID_INT8RANGE` · [L90](https://github.com/egoist/grace/blob/master/std/postgres.grace#L90)

```grace
pub const OID_INT8RANGE: i64        = 3926
```

### `OID_INT4MULTIRANGE` · [L91](https://github.com/egoist/grace/blob/master/std/postgres.grace#L91)

```grace
pub const OID_INT4MULTIRANGE: i64   = 4451
```

### `OID_NUMMULTIRANGE` · [L92](https://github.com/egoist/grace/blob/master/std/postgres.grace#L92)

```grace
pub const OID_NUMMULTIRANGE: i64    = 4532
```

### `OID_TSMULTIRANGE` · [L93](https://github.com/egoist/grace/blob/master/std/postgres.grace#L93)

```grace
pub const OID_TSMULTIRANGE: i64     = 4533
```

### `OID_TSTZMULTIRANGE` · [L94](https://github.com/egoist/grace/blob/master/std/postgres.grace#L94)

```grace
pub const OID_TSTZMULTIRANGE: i64   = 4534
```

### `OID_DATEMULTIRANGE` · [L95](https://github.com/egoist/grace/blob/master/std/postgres.grace#L95)

```grace
pub const OID_DATEMULTIRANGE: i64   = 4535
```

### `OID_INT8MULTIRANGE` · [L96](https://github.com/egoist/grace/blob/master/std/postgres.grace#L96)

```grace
pub const OID_INT8MULTIRANGE: i64   = 4536
```

### `OID_XML_ARRAY` · [L99](https://github.com/egoist/grace/blob/master/std/postgres.grace#L99)

```grace
pub const OID_XML_ARRAY: i64         = 143
```

Standard PostgreSQL built-in array type OIDs.

### `OID_JSON_ARRAY` · [L100](https://github.com/egoist/grace/blob/master/std/postgres.grace#L100)

```grace
pub const OID_JSON_ARRAY: i64        = 199
```

### `OID_LINE_ARRAY` · [L101](https://github.com/egoist/grace/blob/master/std/postgres.grace#L101)

```grace
pub const OID_LINE_ARRAY: i64        = 629
```

### `OID_CIDR_ARRAY` · [L102](https://github.com/egoist/grace/blob/master/std/postgres.grace#L102)

```grace
pub const OID_CIDR_ARRAY: i64        = 651
```

### `OID_CIRCLE_ARRAY` · [L103](https://github.com/egoist/grace/blob/master/std/postgres.grace#L103)

```grace
pub const OID_CIRCLE_ARRAY: i64      = 719
```

### `OID_MACADDR8_ARRAY` · [L104](https://github.com/egoist/grace/blob/master/std/postgres.grace#L104)

```grace
pub const OID_MACADDR8_ARRAY: i64    = 775
```

### `OID_MONEY_ARRAY` · [L105](https://github.com/egoist/grace/blob/master/std/postgres.grace#L105)

```grace
pub const OID_MONEY_ARRAY: i64       = 791
```

### `OID_BOOL_ARRAY` · [L106](https://github.com/egoist/grace/blob/master/std/postgres.grace#L106)

```grace
pub const OID_BOOL_ARRAY: i64        = 1000
```

### `OID_BYTEA_ARRAY` · [L107](https://github.com/egoist/grace/blob/master/std/postgres.grace#L107)

```grace
pub const OID_BYTEA_ARRAY: i64       = 1001
```

### `OID_CHAR_ARRAY` · [L108](https://github.com/egoist/grace/blob/master/std/postgres.grace#L108)

```grace
pub const OID_CHAR_ARRAY: i64        = 1002
```

### `OID_NAME_ARRAY` · [L109](https://github.com/egoist/grace/blob/master/std/postgres.grace#L109)

```grace
pub const OID_NAME_ARRAY: i64        = 1003
```

### `OID_INT2_ARRAY` · [L110](https://github.com/egoist/grace/blob/master/std/postgres.grace#L110)

```grace
pub const OID_INT2_ARRAY: i64        = 1005
```

### `OID_INT4_ARRAY` · [L111](https://github.com/egoist/grace/blob/master/std/postgres.grace#L111)

```grace
pub const OID_INT4_ARRAY: i64        = 1007
```

### `OID_TEXT_ARRAY` · [L112](https://github.com/egoist/grace/blob/master/std/postgres.grace#L112)

```grace
pub const OID_TEXT_ARRAY: i64        = 1009
```

### `OID_BPCHAR_ARRAY` · [L113](https://github.com/egoist/grace/blob/master/std/postgres.grace#L113)

```grace
pub const OID_BPCHAR_ARRAY: i64      = 1014
```

### `OID_VARCHAR_ARRAY` · [L114](https://github.com/egoist/grace/blob/master/std/postgres.grace#L114)

```grace
pub const OID_VARCHAR_ARRAY: i64     = 1015
```

### `OID_INT8_ARRAY` · [L115](https://github.com/egoist/grace/blob/master/std/postgres.grace#L115)

```grace
pub const OID_INT8_ARRAY: i64        = 1016
```

### `OID_POINT_ARRAY` · [L116](https://github.com/egoist/grace/blob/master/std/postgres.grace#L116)

```grace
pub const OID_POINT_ARRAY: i64       = 1017
```

### `OID_LSEG_ARRAY` · [L117](https://github.com/egoist/grace/blob/master/std/postgres.grace#L117)

```grace
pub const OID_LSEG_ARRAY: i64        = 1018
```

### `OID_PATH_ARRAY` · [L118](https://github.com/egoist/grace/blob/master/std/postgres.grace#L118)

```grace
pub const OID_PATH_ARRAY: i64        = 1019
```

### `OID_BOX_ARRAY` · [L119](https://github.com/egoist/grace/blob/master/std/postgres.grace#L119)

```grace
pub const OID_BOX_ARRAY: i64         = 1020
```

### `OID_FLOAT4_ARRAY` · [L120](https://github.com/egoist/grace/blob/master/std/postgres.grace#L120)

```grace
pub const OID_FLOAT4_ARRAY: i64      = 1021
```

### `OID_FLOAT8_ARRAY` · [L121](https://github.com/egoist/grace/blob/master/std/postgres.grace#L121)

```grace
pub const OID_FLOAT8_ARRAY: i64      = 1022
```

### `OID_POLYGON_ARRAY` · [L122](https://github.com/egoist/grace/blob/master/std/postgres.grace#L122)

```grace
pub const OID_POLYGON_ARRAY: i64     = 1027
```

### `OID_OID_ARRAY` · [L123](https://github.com/egoist/grace/blob/master/std/postgres.grace#L123)

```grace
pub const OID_OID_ARRAY: i64         = 1028
```

### `OID_MACADDR_ARRAY` · [L124](https://github.com/egoist/grace/blob/master/std/postgres.grace#L124)

```grace
pub const OID_MACADDR_ARRAY: i64     = 1040
```

### `OID_INET_ARRAY` · [L125](https://github.com/egoist/grace/blob/master/std/postgres.grace#L125)

```grace
pub const OID_INET_ARRAY: i64        = 1041
```

### `OID_TIMESTAMP_ARRAY` · [L126](https://github.com/egoist/grace/blob/master/std/postgres.grace#L126)

```grace
pub const OID_TIMESTAMP_ARRAY: i64   = 1115
```

### `OID_DATE_ARRAY` · [L127](https://github.com/egoist/grace/blob/master/std/postgres.grace#L127)

```grace
pub const OID_DATE_ARRAY: i64        = 1182
```

### `OID_TIME_ARRAY` · [L128](https://github.com/egoist/grace/blob/master/std/postgres.grace#L128)

```grace
pub const OID_TIME_ARRAY: i64        = 1183
```

### `OID_TIMESTAMPTZ_ARRAY` · [L129](https://github.com/egoist/grace/blob/master/std/postgres.grace#L129)

```grace
pub const OID_TIMESTAMPTZ_ARRAY: i64 = 1185
```

### `OID_INTERVAL_ARRAY` · [L130](https://github.com/egoist/grace/blob/master/std/postgres.grace#L130)

```grace
pub const OID_INTERVAL_ARRAY: i64    = 1187
```

### `OID_NUMERIC_ARRAY` · [L131](https://github.com/egoist/grace/blob/master/std/postgres.grace#L131)

```grace
pub const OID_NUMERIC_ARRAY: i64     = 1231
```

### `OID_TIMETZ_ARRAY` · [L132](https://github.com/egoist/grace/blob/master/std/postgres.grace#L132)

```grace
pub const OID_TIMETZ_ARRAY: i64      = 1270
```

### `OID_BIT_ARRAY` · [L133](https://github.com/egoist/grace/blob/master/std/postgres.grace#L133)

```grace
pub const OID_BIT_ARRAY: i64         = 1561
```

### `OID_VARBIT_ARRAY` · [L134](https://github.com/egoist/grace/blob/master/std/postgres.grace#L134)

```grace
pub const OID_VARBIT_ARRAY: i64      = 1563
```

### `OID_UUID_ARRAY` · [L135](https://github.com/egoist/grace/blob/master/std/postgres.grace#L135)

```grace
pub const OID_UUID_ARRAY: i64        = 2951
```

### `OID_JSONB_ARRAY` · [L136](https://github.com/egoist/grace/blob/master/std/postgres.grace#L136)

```grace
pub const OID_JSONB_ARRAY: i64       = 3807
```

### `OID_INT4RANGE_ARRAY` · [L137](https://github.com/egoist/grace/blob/master/std/postgres.grace#L137)

```grace
pub const OID_INT4RANGE_ARRAY: i64   = 3905
```

### `OID_NUMRANGE_ARRAY` · [L138](https://github.com/egoist/grace/blob/master/std/postgres.grace#L138)

```grace
pub const OID_NUMRANGE_ARRAY: i64    = 3907
```

### `OID_TSRANGE_ARRAY` · [L139](https://github.com/egoist/grace/blob/master/std/postgres.grace#L139)

```grace
pub const OID_TSRANGE_ARRAY: i64     = 3909
```

### `OID_TSTZRANGE_ARRAY` · [L140](https://github.com/egoist/grace/blob/master/std/postgres.grace#L140)

```grace
pub const OID_TSTZRANGE_ARRAY: i64   = 3911
```

### `OID_DATERANGE_ARRAY` · [L141](https://github.com/egoist/grace/blob/master/std/postgres.grace#L141)

```grace
pub const OID_DATERANGE_ARRAY: i64   = 3913
```

### `OID_INT8RANGE_ARRAY` · [L142](https://github.com/egoist/grace/blob/master/std/postgres.grace#L142)

```grace
pub const OID_INT8RANGE_ARRAY: i64   = 3927
```

### `SSL_DISABLE` · [L145](https://github.com/egoist/grace/blob/master/std/postgres.grace#L145)

```grace
pub const SSL_DISABLE: i64     = 0
```

SSL connection modes (`sslmode=...`).

### `SSL_PREFER` · [L146](https://github.com/egoist/grace/blob/master/std/postgres.grace#L146)

```grace
pub const SSL_PREFER: i64      = 1
```

### `SSL_REQUIRE` · [L147](https://github.com/egoist/grace/blob/master/std/postgres.grace#L147)

```grace
pub const SSL_REQUIRE: i64     = 2
```

### `SSL_VERIFY_CA` · [L148](https://github.com/egoist/grace/blob/master/std/postgres.grace#L148)

```grace
pub const SSL_VERIFY_CA: i64   = 3
```

### `SSL_VERIFY_FULL` · [L149](https://github.com/egoist/grace/blob/master/std/postgres.grace#L149)

```grace
pub const SSL_VERIFY_FULL: i64 = 4
```

## Functions

### `connect` · [L8035](https://github.com/egoist/grace/blob/master/std/postgres.grace#L8035)

```grace
pub fn connect(conn_str: str) -> PgConn
```

Connects to PostgreSQL using a `postgres://...` URI, libpq conninfo, or `PG*` env vars.

### `connect_timeout` · [L8038](https://github.com/egoist/grace/blob/master/std/postgres.grace#L8038)

```grace
pub fn connect_timeout(conn_str: str, timeout_ms: i64) -> PgConn
```

Connects to PostgreSQL with an explicit timeout in milliseconds.

### `connect_tls` · [L8041](https://github.com/egoist/grace/blob/master/std/postgres.grace#L8041)

```grace
pub fn connect_tls(conn_str: str, tls_cfg: TlsConfig) -> PgConn
```

Connects to PostgreSQL using custom `TlsConfig`.

### `parse_config` · [L8044](https://github.com/egoist/grace/blob/master/std/postgres.grace#L8044)

```grace
pub fn parse_config(conn_str: str) -> PgConfig
```

Parses a PostgreSQL URI or conninfo string into a `PgConfig`.

### `pool` · [L8047](https://github.com/egoist/grace/blob/master/std/postgres.grace#L8047)

```grace
pub fn pool(conn_str: str, max_conns: i64) -> PgPool
```

Creates a warm PostgreSQL connection pool with up to `max_conns` idle connections.

## Methods

### `PgConfig.from_env` · [L1147](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1147)

```grace
pub fn from_env() -> PgConfig
```

Creates a configuration from PostgreSQL environment variables.

### `PgConfig.host_count` · [L1154](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1154)

```grace
pub fn host_count(self) -> i64
```

Number of endpoints in connection order. Index zero is the primary host field.

### `PgConfig.host_at` · [L1156](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1156)

```grace
pub fn host_at(self, i: i64) -> str
```

### `PgConfig.hostaddr_at` · [L1162](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1162)

```grace
pub fn hostaddr_at(self, i: i64) -> str
```

### `PgConfig.port_at` · [L1168](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1168)

```grace
pub fn port_at(self, i: i64) -> i64
```

### `PgConfig.validation_error` · [L1215](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1215)

```grace
pub fn validation_error(self) -> str
```

A stable diagnostic with no connection values, or "" for a usable configuration.

### `PgConfig.is_valid` · [L1264](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1264)

```grace
pub fn is_valid(self) -> bool
```

### `PgConfig.parse` · [L1453](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1453)

```grace
pub fn parse(conn_str: str) -> PgConfig
```

Parses a PostgreSQL URI or libpq keyword string. Check is_valid() before use.

### `PgConfig.with_tls` · [L1470](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1470)

```grace
pub fn with_tls(mut self, tls_cfg: TlsConfig) -> PgConfig
```

Sets custom TLS configuration (e.g. custom CA PEM or client certificates).
Non-empty CA or client credentials on `tls_cfg` override `PGSSLROOTCERT` / `PGSSLCERT` / `PGSSLKEY`.

### `PgConfig.with_sslrootcert` · [L1482](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1482)

```grace
pub fn with_sslrootcert(mut self, path: str) -> PgConfig
```

Sets the PEM root CA file path (`sslrootcert`) used to verify the server certificate.

### `PgConfig.with_client_cert` · [L1489](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1489)

```grace
pub fn with_client_cert(mut self, cert_path: str, key_path: str) -> PgConfig
```

Configures mutual TLS client certificate and private key file paths (`sslcert` and `sslkey`).
Ignored when `sslmode=disable`. On Unix, the key file must have private permissions (`0600`, or `0640` if owned by root).

### `PgConfig.with_client_cert_pem` · [L1498](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1498)

```grace
pub fn with_client_cert_pem(mut self, cert_pem: str, key_pem: str) -> PgConfig
```

Configures mutual TLS client certificate chain and private key directly from PEM strings.
Overrides any `sslcert`/`sslkey` file paths or `PGSSLCERT`/`PGSSLKEY` environment variables.

### `PgConfig.with_timeout_ms` · [L1506](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1506)

```grace
pub fn with_timeout_ms(mut self, ms: i64) -> PgConfig
```

Sets connection timeout in milliseconds.

### `PgConfig.with_sslmode` · [L1512](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1512)

```grace
pub fn with_sslmode(mut self, mode: i64) -> PgConfig
```

Sets `sslmode` (`SSL_DISABLE`, `SSL_PREFER`, `SSL_REQUIRE`, `SSL_VERIFY_CA`, `SSL_VERIFY_FULL`).

### `PgConfig.with_channel_binding` · [L1518](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1518)

```grace
pub fn with_channel_binding(mut self, policy: str) -> PgConfig
```

Sets the SCRAM channel binding policy ("disable", "prefer", or "require").

### `PgConfig.with_passfile` · [L1524](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1524)

```grace
pub fn with_passfile(mut self, path: str) -> PgConfig
```

Sets the `.pgpass` file path (`passfile`).

### `PgConfig.with_options` · [L1530](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1530)

```grace
pub fn with_options(mut self, opts: str) -> PgConfig
```

Sets PostgreSQL server startup options (`options` / `PGOPTIONS`).

### `PgConfig.with_keepalives` · [L1536](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1536)

```grace
pub fn with_keepalives(mut self, enable: bool, idle_sec: i64, interval_sec: i64, count: i64) -> PgConfig
```

Configures TCP keepalives (`enable`, `idle_sec`, `interval_sec`, `count`).

### `PgConfig.with_load_balance_hosts` · [L1545](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1545)

```grace
pub fn with_load_balance_hosts(mut self, mode: str) -> PgConfig
```

Sets multi-host load balancing mode ("disable" or "random").

### `PgNotice.is_valid` · [L1566](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1566)

```grace
pub fn is_valid(self) -> bool
```

### `PgNotice.severity` · [L1567](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1567)

```grace
pub fn severity(self) -> str
```

### `PgNotice.sqlstate` · [L1568](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1568)

```grace
pub fn sqlstate(self) -> str
```

### `PgNotice.message` · [L1569](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1569)

```grace
pub fn message(self) -> str
```

### `PgNotice.detail` · [L1570](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1570)

```grace
pub fn detail(self) -> str
```

### `PgNotice.hint` · [L1571](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1571)

```grace
pub fn hint(self) -> str
```

### `PgNotify.is_valid` · [L1587](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1587)

```grace
pub fn is_valid(self) -> bool
```

### `PgNotify.pid` · [L1588](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1588)

```grace
pub fn pid(self) -> i64
```

### `PgNotify.channel` · [L1589](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1589)

```grace
pub fn channel(self) -> str
```

### `PgNotify.payload` · [L1590](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1590)

```grace
pub fn payload(self) -> str
```

### `PgArray.new` · [L1705](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1705)

```grace
pub fn new(element_oid: i64) -> PgArray
```

Construct an empty array using an element OID such as OID_TEXT.

### `PgArray.push_str` · [L1725](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1725)

```grace
pub fn push_str(mut self, value: str) -> bool
```

Append a non-null element in its PostgreSQL text representation.
Build values in row-major order before calling reshape().

### `PgArray.push_i64` · [L1741](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1741)

```grace
pub fn push_i64(mut self, value: i64) -> bool
```

Append a non-null integer element.

### `PgArray.push_f64` · [L1746](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1746)

```grace
pub fn push_f64(mut self, value: f64) -> bool
```

Append a non-null floating-point element.

### `PgArray.push_bool` · [L1753](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1753)

```grace
pub fn push_bool(mut self, value: bool) -> bool
```

Append a non-null boolean element.

### `PgArray.push_bytes` · [L1758](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1758)

```grace
pub fn push_bytes(mut self, value: Bytes) -> bool
```

Append a non-null binary BYTEA element directly without hex escaping.

### `PgArray.push_datetime` · [L1772](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1772)

```grace
pub fn push_datetime(mut self, dt: DateTime) -> bool
```

Append a non-null DateTime element formatted for DATE, TIMESTAMP or TIMESTAMPTZ.

### `PgArray.push_null` · [L1783](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1783)

```grace
pub fn push_null(mut self) -> bool
```

### `PgArray.reshape` · [L1791](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1791)

```grace
pub fn reshape(mut self, sizes: Vec[i64], lower: Vec[i64]) -> bool
```

Change dimensions and lower bounds without changing the flat values.
Invalid sizes leave the shape unchanged.

### `PgArray.is_valid` · [L1802](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1802)

```grace
pub fn is_valid(self) -> bool
```

False for NULL, unsupported types and malformed arrays. '{}' is valid.

### `PgArray.len` · [L1803](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1803)

```grace
pub fn len(self) -> i64
```

### `PgArray.is_null` · [L1804](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1804)

```grace
pub fn is_null(self, i: i64) -> bool
```

### `PgArray.str` · [L1808](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1808)

```grace
pub fn str(self, i: i64) -> str
```

Exact text after array unescaping. Use is_null to distinguish empty strings.

### `PgArray.bytes` · [L1817](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1817)

```grace
pub fn bytes(self, i: i64) -> Bytes
```

Raw bytes for BYTEA elements, otherwise the UTF-8 text bytes.

### `PgArray.i64` · [L1825](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1825)

```grace
pub fn i64(self, i: i64) -> i64
```

### `PgArray.f64` · [L1830](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1830)

```grace
pub fn f64(self, i: i64) -> f64
```

### `PgArray.bool` · [L1831](https://github.com/egoist/grace/blob/master/std/postgres.grace#L1831)

```grace
pub fn bool(self, i: i64) -> bool
```

### `PgRows.len` · [L2235](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2235)

```grace
pub fn len(self) -> i64
```

Returns the number of rows returned by the query.

### `PgRows.is_empty` · [L2239](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2239)

```grace
pub fn is_empty(self) -> bool
```

Returns `true` if zero rows were returned.

### `PgRows.col_count` · [L2243](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2243)

```grace
pub fn col_count(self) -> i64
```

Returns the number of columns per row.

### `PgRows.rows_affected` · [L2247](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2247)

```grace
pub fn rows_affected(self) -> i64
```

Returns affected row count reported by `CommandComplete` (e.g. `INSERT 0 5` -> `5`).

### `PgRows.col_name` · [L2250](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2250)

```grace
pub fn col_name(self, col: i64) -> str
```

Returns column name at 0-based index `col`.

### `PgRows.col_oid` · [L2257](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2257)

```grace
pub fn col_oid(self, col: i64) -> i64
```

Returns PostgreSQL type OID of column `col`.

### `PgRows.col_index` · [L2263](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2263)

```grace
pub fn col_index(self, name: str) -> i64
```

Returns the 0-based index of the first column matching `name` (ASCII case-insensitive), or `-1`.

### `PgRows.col_type` · [L2281](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2281)

```grace
pub fn col_type(self, row: i64, col: i64) -> i64
```

Returns decoded value type tag (`PG_NULL..PG_BYTES`) at `(row, col)`.

### `PgRows.is_null` · [L2288](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2288)

```grace
pub fn is_null(self, row: i64, col: i64) -> bool
```

Returns `true` if cell `(row, col)` is `NULL`.

### `PgRows.i64` · [L2294](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2294)

```grace
pub fn i64(self, row: i64, col: i64) -> i64
```

Reads cell `(row, col)` as `i64` (1-load fast path for binary `INT2/4/8`/`OID`/`TIMESTAMP`!).

### `PgRows.at_i64` · [L2309](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2309)

```grace
pub fn at_i64(self, row: i64, col: i64) -> i64
```

Alias for `rows.i64(row, col)`.

### `PgRows.f64` · [L2313](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2313)

```grace
pub fn f64(self, row: i64, col: i64) -> f64
```

Reads cell `(row, col)` as `f64` (1-load fast path for binary `FLOAT4/8`!).

### `PgRows.at_f64` · [L2328](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2328)

```grace
pub fn at_f64(self, row: i64, col: i64) -> f64
```

Alias for `rows.f64(row, col)`.

### `PgRows.bool` · [L2332](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2332)

```grace
pub fn bool(self, row: i64, col: i64) -> bool
```

Reads cell `(row, col)` as `bool`.

### `PgRows.at_bool` · [L2350](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2350)

```grace
pub fn at_bool(self, row: i64, col: i64) -> bool
```

Alias for `rows.bool(row, col)`.

### `PgRows.str` · [L2353](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2353)

```grace
pub fn str(self, row: i64, col: i64) -> str
```

Reads cell `(row, col)` as UTF-8 `str`.

### `PgRows.at_str` · [L2383](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2383)

```grace
pub fn at_str(self, row: i64, col: i64) -> str
```

Alias for `rows.str(row, col)`.

### `PgRows.numeric` · [L2387](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2387)

```grace
pub fn numeric(self, row: i64, col: i64) -> str
```

Exact NUMERIC text, including trailing zeros and nonfinite values.
Returns "" for NULL or non-NUMERIC cells.

### `PgRows.get_numeric` · [L2392](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2392)

```grace
pub fn get_numeric(self, row: i64, name: str) -> str
```

### `PgRows.array` · [L2397](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2397)

```grace
pub fn array(self, row: i64, col: i64) -> PgArray
```

Decode a built-in array on demand, preserving SQL NULL elements.

### `PgRows.get_array` · [L2412](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2412)

```grace
pub fn get_array(self, row: i64, name: str) -> PgArray
```

### `PgRows.datetime` · [L2418](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2418)

```grace
pub fn datetime(self, row: i64, col: i64) -> DateTime
```

DATE at midnight, TIMESTAMP as wall time or TIMESTAMPTZ in UTC.
Text queries require ISO DateStyle. NULL and infinities return invalid.

### `PgRows.get_datetime` · [L2440](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2440)

```grace
pub fn get_datetime(self, row: i64, name: str) -> DateTime
```

### `PgRows.str_eq` · [L2446](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2446)

```grace
pub fn str_eq(self, row: i64, col: i64, expected: str) -> bool
```

Zero-allocation string equality comparison against cell `(row, col)`.

### `PgRows.bytes` · [L2456](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2456)

```grace
pub fn bytes(self, row: i64, col: i64) -> Bytes
```

Reads cell `(row, col)` as owned `Bytes` (`BYTEA` raw bytes or UTF-8 bytes).

### `PgRows.get_i64` · [L2468](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2468)

```grace
pub fn get_i64(self, row: i64, name: str) -> i64
```

Reads `i64` by column name (case-insensitive).

### `PgRows.get_f64` · [L2475](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2475)

```grace
pub fn get_f64(self, row: i64, name: str) -> f64
```

Reads `f64` by column name (case-insensitive).

### `PgRows.get_bool` · [L2482](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2482)

```grace
pub fn get_bool(self, row: i64, name: str) -> bool
```

Reads `bool` by column name (case-insensitive).

### `PgRows.get_str` · [L2489](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2489)

```grace
pub fn get_str(self, row: i64, name: str) -> str
```

Reads `str` by column name (case-insensitive).

### `PgRows.get_bytes` · [L2496](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2496)

```grace
pub fn get_bytes(self, row: i64, name: str) -> Bytes
```

Reads `Bytes` by column name (case-insensitive).

### `PgRows.get_is_null` · [L2503](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2503)

```grace
pub fn get_is_null(self, row: i64, name: str) -> bool
```

Returns `true` if named column in `row` is `NULL`.

### `PgRows.col_i64_vec` · [L2510](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2510)

```grace
pub fn col_i64_vec(self, col: i64) -> Vec[i64]
```

Extracts an entire `i64` column into a contiguous `Vec[i64]`.

### `PgRows.col_str_vec` · [L2525](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2525)

```grace
pub fn col_str_vec(self, col: i64) -> StrVec
```

Extracts an entire string column into a `StrVec`.

### `PgRows.to_json` · [L2536](https://github.com/egoist/grace/blob/master/std/postgres.grace#L2536)

```grace
pub fn to_json(self) -> str
```

Directly streams all rows into a compact RFC 8259 JSON array of objects (`[{...},...]`)
with pre-formatted key prefixes and chunked zero-copy string escaping.

### `PgStmt.is_valid` · [L4408](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4408)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if the statement prepared successfully on the server.

### `PgStmt.ok` · [L4420](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4420)

```grace
pub fn ok(self) -> bool
```

Returns `true` if the statement and last execution succeeded.

### `PgStmt.last_error` · [L4423](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4423)

```grace
pub fn last_error(self) -> str
```

Returns the last error message.

### `PgStmt.param_count` · [L4430](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4430)

```grace
pub fn param_count(self) -> i64
```

Returns the expected parameter count inferred by PostgreSQL `ParameterDescription`.

### `PgStmt.col_count` · [L4437](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4437)

```grace
pub fn col_count(self) -> i64
```

Returns the output column count inferred by PostgreSQL `RowDescription`.

### `PgStmt.reset` · [L4444](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4444)

```grace
pub fn reset(mut self) -> PgStmt
```

Clears all slots to NULL, rewinds the argument cursor and clears binding errors.

### `PgStmt.clear_bindings` · [L4457](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4457)

```grace
pub fn clear_bindings(mut self) -> PgStmt
```

### `PgStmt.bind_i64` · [L4499](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4499)

```grace
pub fn bind_i64(mut self, idx: i64, v: i64) -> PgStmt
```

Bind an integer to one-based $idx. Values outside a binary type's
range go through PostgreSQL's parser so overflow cannot silently wrap.

### `PgStmt.bind_datetime` · [L4524](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4524)

```grace
pub fn bind_datetime(mut self, idx: i64, dt: DateTime) -> PgStmt
```

Bind DATE and TIMESTAMP in local calendar time, TIMESTAMPTZ as a UTC
instant. Sub-microsecond precision is truncated on the wire.

### `PgStmt.arg_datetime` · [L4552](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4552)

```grace
pub fn arg_datetime(mut self, dt: DateTime) -> PgStmt
```

### `PgStmt.bind_f64` · [L4561](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4561)

```grace
pub fn bind_f64(mut self, idx: i64, v: f64) -> PgStmt
```

Bind a floating-point number in the server's declared precision.

### `PgStmt.bind_bool` · [L4579](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4579)

```grace
pub fn bind_bool(mut self, idx: i64, v: bool) -> PgStmt
```

Bind a boolean to one-based $idx.

### `PgStmt.bind_str` · [L4592](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4592)

```grace
pub fn bind_str(mut self, idx: i64, s: str) -> PgStmt
```

Copy a UTF-8 string into the statement at one-based $idx, using binary wire encoding
automatically for TEXT, VARCHAR, BPCHAR, NAME, JSON, JSONB, XML and UUID parameters.

### `PgStmt.bind_uuid` · [L4627](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4627)

```grace
pub fn bind_uuid(mut self, idx: i64, s: str) -> PgStmt
```

Bind a UUID string in binary 16-byte wire format.

### `PgStmt.arg_uuid` · [L4645](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4645)

```grace
pub fn arg_uuid(mut self, s: str) -> PgStmt
```

### `PgStmt.bind_jsonb` · [L4651](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4651)

```grace
pub fn bind_jsonb(mut self, idx: i64, s: str) -> PgStmt
```

Bind a JSON/JSONB UTF-8 document in binary wire format (`0x01` + UTF-8 for JSONB).

### `PgStmt.arg_jsonb` · [L4673](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4673)

```grace
pub fn arg_jsonb(mut self, s: str) -> PgStmt
```

### `PgStmt.bind_numeric` · [L4679](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4679)

```grace
pub fn bind_numeric(mut self, idx: i64, s: str) -> PgStmt
```

Bind an exact decimal string (`"123.4500"`, `"NaN"`, `"Infinity"`, `"-Infinity"`) in PostgreSQL binary NUMERIC format.

### `PgStmt.arg_numeric` · [L4697](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4697)

```grace
pub fn arg_numeric(mut self, s: str) -> PgStmt
```

### `PgStmt.bind_bytes` · [L4704](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4704)

```grace
pub fn bind_bytes(mut self, idx: i64, b: Bytes) -> PgStmt
```

Copy raw binary data (e.g. BYTEA) into the statement at one-based $idx.

### `PgStmt.bind_i64_array` · [L4759](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4759)

```grace
pub fn bind_i64_array(mut self, idx: i64, values: Vec[i64]) -> PgStmt
```

Bind an owned snapshot of a smallint[], integer[], bigint[] or oid[].
Reject elements outside the declared PostgreSQL type's range.

### `PgStmt.bind_f64_array` · [L4805](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4805)

```grace
pub fn bind_f64_array(mut self, idx: i64, values: Vec[f64]) -> PgStmt
```

Bind real[] or double precision[]. Reject finite values that would
overflow real or round a nonzero value to zero.

### `PgStmt.bind_bool_array` · [L4840](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4840)

```grace
pub fn bind_bool_array(mut self, idx: i64, values: Vec[bool]) -> PgStmt
```

Bind boolean[] in binary wire format (pass `Bytes` with 0/1 flags or `Vec[i64]` via `bind_bool_array`).

### `PgStmt.bind_bytes_array` · [L4859](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4859)

```grace
pub fn bind_bytes_array(mut self, idx: i64, values: Vec[Bytes]) -> PgStmt
```

Bind bytea[] in binary wire format.

### `PgStmt.bind_uuid_array` · [L4883](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4883)

```grace
pub fn bind_uuid_array(mut self, idx: i64, values: StrVec) -> PgStmt
```

Bind uuid[] in binary 16-byte-per-element wire format.

### `PgStmt.bind_str_array` · [L4906](https://github.com/egoist/grace/blob/master/std/postgres.grace#L4906)

```grace
pub fn bind_str_array(mut self, idx: i64, values: StrVec) -> PgStmt
```

Bind UTF-8 text[], varchar[] or character[] without SQL or array-literal escaping.

### `PgStmt.bind_array` · [L5002](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5002)

```grace
pub fn bind_array(mut self, idx: i64, a: PgArray) -> PgStmt
```

Bind a rectangular PostgreSQL array, preserving NULLs and lower bounds.

### `PgStmt.arg_array` · [L5041](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5041)

```grace
pub fn arg_array(mut self, values: PgArray) -> PgStmt
```

Bind the next parameter from an owned array.

### `PgStmt.arg_i64_array` · [L5049](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5049)

```grace
pub fn arg_i64_array(mut self, values: Vec[i64]) -> PgStmt
```

Bind the next parameter as a PostgreSQL integer array.

### `PgStmt.arg_f64_array` · [L5057](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5057)

```grace
pub fn arg_f64_array(mut self, values: Vec[f64]) -> PgStmt
```

Bind the next parameter as a PostgreSQL floating-point array.

### `PgStmt.arg_bool_array` · [L5065](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5065)

```grace
pub fn arg_bool_array(mut self, values: Vec[bool]) -> PgStmt
```

Bind the next parameter as a PostgreSQL boolean array.

### `PgStmt.arg_bytes_array` · [L5073](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5073)

```grace
pub fn arg_bytes_array(mut self, values: Vec[Bytes]) -> PgStmt
```

Bind the next parameter as a PostgreSQL bytea array.

### `PgStmt.arg_uuid_array` · [L5081](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5081)

```grace
pub fn arg_uuid_array(mut self, values: StrVec) -> PgStmt
```

Bind the next parameter as a PostgreSQL uuid array.

### `PgStmt.arg_str_array` · [L5089](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5089)

```grace
pub fn arg_str_array(mut self, values: StrVec) -> PgStmt
```

Bind the next parameter as a PostgreSQL string array.

### `PgStmt.bind_null` · [L5097](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5097)

```grace
pub fn bind_null(mut self, idx: i64) -> PgStmt
```

Bind NULL to one-based $idx.

### `PgStmt.arg_i64` · [L5107](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5107)

```grace
pub fn arg_i64(mut self, v: i64) -> PgStmt
```

Auto-positional fluent binding (`$1`, `$2`, ...): `stmt.reset().arg_i64(1).arg_str("alice")`.

### `PgStmt.arg_f64` · [L5114](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5114)

```grace
pub fn arg_f64(mut self, v: f64) -> PgStmt
```

### `PgStmt.arg_bool` · [L5121](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5121)

```grace
pub fn arg_bool(mut self, v: bool) -> PgStmt
```

### `PgStmt.arg_str` · [L5128](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5128)

```grace
pub fn arg_str(mut self, s: str) -> PgStmt
```

### `PgStmt.arg_bytes` · [L5134](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5134)

```grace
pub fn arg_bytes(mut self, b: Bytes) -> PgStmt
```

### `PgStmt.arg_null` · [L5140](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5140)

```grace
pub fn arg_null(mut self) -> PgStmt
```

### `PgStmt.exec` · [L5153](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5153)

```grace
pub fn exec(mut self) -> i64
```

Executes the prepared statement (`Bind + Execute + Sync` in 1 zero-copy syscall!) and returns
affected rows (or `-1` on error) with ZERO `PgRows` heap allocation.

### `PgStmt.run` · [L5184](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5184)

```grace
pub fn run(mut self) -> bool
```

Executes the prepared statement and returns `true` iff it succeeded.

### `PgStmt.query` · [L5189](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5189)

```grace
pub fn query(mut self) -> PgRows
```

Executes the prepared statement (`Bind + Execute + Sync` in 1 zero-copy syscall!) and decodes
all binary/text wire rows directly into a flat-arena `PgRows`.

### `PgStmt.query_into` · [L5226](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5226)

```grace
pub fn query_into(mut self, mut rows: PgRows) -> bool
```

Zero-allocation repeated query path: clears and reuses the caller's `PgRows` buffers!
Returns `true` on success.

### `PgStmt.all` · [L5265](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5265)

```grace
pub fn all(mut self) -> PgRows
```

Alias for `stmt.query()`.

### `PgStmt.query_i64` · [L5269](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5269)

```grace
pub fn query_i64(mut self) -> i64
```

Zero-allocation scalar fast path: decodes first row's first column as `i64` directly out of `rx_buf`!

### `PgStmt.query_f64` · [L5304](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5304)

```grace
pub fn query_f64(mut self) -> f64
```

Zero-`PgRows`-allocation scalar fast path: decodes first cell as `f64` straight from `rx_buf`.

### `PgStmt.query_str` · [L5354](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5354)

```grace
pub fn query_str(mut self) -> str
```

Zero-`PgRows`-allocation scalar fast path: decodes first cell as `str` straight from `rx_buf`.

### `PgStmt.query_bool` · [L5402](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5402)

```grace
pub fn query_bool(mut self) -> bool
```

Zero-`PgRows`-allocation scalar fast path: decodes first cell as `bool` straight from `rx_buf`.

### `PgStmt.to_json` · [L5449](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5449)

```grace
pub fn to_json(mut self) -> str
```

Executes the prepared statement and streams binary/text wire frames STRAIGHT to compact RFC 8259 JSON
with ZERO intermediate `PgRows` allocation!

### `PgStmt.open_cursor` · [L5596](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5596)

```grace
pub fn open_cursor(mut self) -> PgCursor
```

Opens a streaming PostgreSQL Extended Query portal cursor for bounded-memory batch fetching
(`while cursor.fetch(1000) { let batch = cursor.rows(); ... }`).

### `PgStmt.close` · [L5638](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5638)

```grace
pub fn close(mut self)
```

Close the cached server statement and invalidate its other handles.

### `PgCursor.is_valid` · [L5723](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5723)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if the portal cursor was opened cleanly.

### `PgCursor.fetch` · [L5730](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5730)

```grace
pub fn fetch(mut self, batch_size: i64) -> bool
```

Fetches up to `batch_size` rows from the open portal (`Execute(portal, batch_size) + Flush`).
Returns `true` if one or more rows were fetched into `cursor.rows()`.

### `PgCursor.rows` · [L5783](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5783)

```grace
pub fn rows(self) -> PgRows
```

Returns the batch fetched by the last `fetch()` call.

### `PgCursor.close` · [L5786](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5786)

```grace
pub fn close(mut self)
```

Closes the portal and sends `Sync` to restore connection ReadyForQuery state.

### `PgPipeline.push_stmt` · [L5836](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5836)

```grace
pub fn push_stmt(mut self, stmt: PgStmt) -> PgPipeline
```

Queue a snapshot of the bound statement. Invalid input cancels the batch.

### `PgPipeline.len` · [L5866](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5866)

```grace
pub fn len(self) -> i64
```

Returns the number of statements queued in this pipeline.

### `PgPipeline.sync` · [L5869](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5869)

```grace
pub fn sync(mut self) -> bool
```

Flush the entire batch with a single trailing Sync.

### `PgPipeline.exec_all` · [L5943](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5943)

```grace
pub fn exec_all(mut self) -> i64
```

Drain remaining commands and return their combined affected rows, or -1 on error.

### `PgPipeline.query_all_i64` · [L5954](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5954)

```grace
pub fn query_all_i64(mut self) -> Vec[i64]
```

Return the first column of each remaining completed command, or zero for an empty result.
On error, check the connection diagnostics before using any preceding results.

### `PgPipeline.next` · [L5993](https://github.com/egoist/grace/blob/master/std/postgres.grace#L5993)

```grace
pub fn next(mut self) -> bool
```

Advance to the next result, consuming ReadyForQuery after the last command or error.

### `PgPipeline.reset` · [L6034](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6034)

```grace
pub fn reset(mut self) -> bool
```

Reuses this pipeline's buffers for a fresh batch once the previous batch has been drained.
Returns `false` if the pipeline still has unread results on the wire.

### `PgPipeline.rows` · [L6049](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6049)

```grace
pub fn rows(self) -> PgRows
```

Returns the `PgRows` from the most recent `pipe.next()` result.

### `PgPipeline.affected` · [L6053](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6053)

```grace
pub fn affected(self) -> i64
```

Returns affected row count from the most recent `pipe.next()` result.

### `PgBinaryReader.is_valid` · [L6185](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6185)

```grace
pub fn is_valid(self) -> bool
```

True while this reader owns the active COPY stream.

### `PgBinaryReader.col_count` · [L6189](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6189)

```grace
pub fn col_count(self) -> i64
```

### `PgBinaryReader.next` · [L6289](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6289)

```grace
pub fn next(mut self) -> bool
```

Read one complete record. Check finish() for the final server status.

### `PgBinaryReader.finish` · [L6346](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6346)

```grace
pub fn finish(mut self) -> i64
```

Return the server row count, discarding unread rows, or -1 on failure.

### `PgBinaryReader.is_null` · [L6363](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6363)

```grace
pub fn is_null(self, col: i64) -> bool
```

### `PgBinaryReader.size` · [L6367](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6367)

```grace
pub fn size(self, col: i64) -> i64
```

Raw byte length, or -1 for a NULL or absent field.

### `PgBinaryReader.i64` · [L6376](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6376)

```grace
pub fn i64(self, col: i64) -> i64
```

Signed int2, int4 and int8 values. Other widths return zero.

### `PgBinaryReader.u32` · [L6392](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6392)

```grace
pub fn u32(self, col: i64) -> i64
```

Unsigned 32-bit value (e.g. OID).

### `PgBinaryReader.f64` · [L6399](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6399)

```grace
pub fn f64(self, col: i64) -> f64
```

### `PgBinaryReader.bool` · [L6411](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6411)

```grace
pub fn bool(self, col: i64) -> bool
```

### `PgBinaryReader.str` · [L6416](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6416)

```grace
pub fn str(self, col: i64) -> str
```

### `PgBinaryReader.date` · [L6423](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6423)

```grace
pub fn date(self, col: i64) -> DateTime
```

Decode a 4-byte binary DATE column into a `DateTime` (midnight UTC).

### `PgBinaryReader.timestamp` · [L6432](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6432)

```grace
pub fn timestamp(self, col: i64) -> DateTime
```

Decode an 8-byte binary TIMESTAMP or TIMESTAMPTZ column into a `DateTime`.

### `PgBinaryReader.timestamptz` · [L6446](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6446)

```grace
pub fn timestamptz(self, col: i64) -> DateTime
```

Alias for `timestamp(col)` returning a UTC instant for TIMESTAMPTZ columns.

### `PgBinaryReader.uuid` · [L6449](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6449)

```grace
pub fn uuid(self, col: i64) -> str
```

Decode a 16-byte binary UUID column into its canonical hyphenated string.

### `PgBinaryReader.jsonb` · [L6458](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6458)

```grace
pub fn jsonb(self, col: i64) -> str
```

Decode a binary JSONB column (stripping the leading 1-byte version prefix).

### `PgBinaryReader.numeric` · [L6467](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6467)

```grace
pub fn numeric(self, col: i64) -> str
```

Decode a binary NUMERIC column into its exact decimal string.

### `PgBinaryReader.array` · [L6476](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6476)

```grace
pub fn array(self, col: i64) -> PgArray
```

Decode a binary PostgreSQL array column into a `PgArray`.

### `PgBinaryReader.bytes` · [L6483](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6483)

```grace
pub fn bytes(self, col: i64) -> Bytes
```

Copy a field into owned storage that survives the next row.

### `PgBinaryCopy.is_valid` · [L6505](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6505)

```grace
pub fn is_valid(self) -> bool
```

### `PgBinaryCopy.abort` · [L6535](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6535)

```grace
pub fn abort(mut self)
```

Cancel the entire stream, including rows already sent to the server.

### `PgBinaryCopy.row` · [L6558](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6558)

```grace
pub fn row(mut self) -> PgBinaryCopy
```

Start a row. A short previous row aborts the stream.

### `PgBinaryCopy.null` · [L6590](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6590)

```grace
pub fn null(mut self) -> PgBinaryCopy
```

### `PgBinaryCopy.i16` · [L6596](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6596)

```grace
pub fn i16(mut self, v: i64) -> PgBinaryCopy
```

### `PgBinaryCopy.i32` · [L6604](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6604)

```grace
pub fn i32(mut self, v: i64) -> PgBinaryCopy
```

### `PgBinaryCopy.i64` · [L6612](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6612)

```grace
pub fn i64(mut self, v: i64) -> PgBinaryCopy
```

### `PgBinaryCopy.f32` · [L6618](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6618)

```grace
pub fn f32(mut self, v: f64) -> PgBinaryCopy
```

### `PgBinaryCopy.f64` · [L6625](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6625)

```grace
pub fn f64(mut self, v: f64) -> PgBinaryCopy
```

### `PgBinaryCopy.bool` · [L6632](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6632)

```grace
pub fn bool(mut self, v: bool) -> PgBinaryCopy
```

### `PgBinaryCopy.str` · [L6639](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6639)

```grace
pub fn str(mut self, v: str) -> PgBinaryCopy
```

### `PgBinaryCopy.date` · [L6646](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6646)

```grace
pub fn date(mut self, dt: DateTime) -> PgBinaryCopy
```

Write a DATE column in 4-byte binary format.

### `PgBinaryCopy.timestamp` · [L6655](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6655)

```grace
pub fn timestamp(mut self, dt: DateTime) -> PgBinaryCopy
```

Write a TIMESTAMP column (wall calendar time) in 8-byte binary format.

### `PgBinaryCopy.timestamptz` · [L6662](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6662)

```grace
pub fn timestamptz(mut self, dt: DateTime) -> PgBinaryCopy
```

Write a TIMESTAMPTZ column (UTC instant) in 8-byte binary format.

### `PgBinaryCopy.uuid` · [L6669](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6669)

```grace
pub fn uuid(mut self, s: str) -> PgBinaryCopy
```

Write a UUID column in 16-byte binary format.

### `PgBinaryCopy.jsonb` · [L6677](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6677)

```grace
pub fn jsonb(mut self, s: str) -> PgBinaryCopy
```

Write a JSONB column in binary format (`0x01` + UTF-8 JSON).

### `PgBinaryCopy.numeric` · [L6689](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6689)

```grace
pub fn numeric(mut self, s: str) -> PgBinaryCopy
```

Write a NUMERIC column in PostgreSQL binary numeric format.

### `PgBinaryCopy.i64_array` · [L6697](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6697)

```grace
pub fn i64_array(mut self, elem_oid: i64, values: Vec[i64]) -> PgBinaryCopy
```

Write a 1-D integer/oid array column (`elem_oid`: `OID_INT2`, `OID_INT4`, `OID_INT8`, or `OID_OID`).

### `PgBinaryCopy.f64_array` · [L6724](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6724)

```grace
pub fn f64_array(mut self, elem_oid: i64, values: Vec[f64]) -> PgBinaryCopy
```

Write a 1-D floating-point array column (`elem_oid`: `OID_FLOAT4` or `OID_FLOAT8`).

### `PgBinaryCopy.str_array` · [L6749](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6749)

```grace
pub fn str_array(mut self, elem_oid: i64, values: StrVec) -> PgBinaryCopy
```

Write a 1-D UTF-8 text/varchar array column (`elem_oid`: `OID_TEXT`, `OID_VARCHAR`, etc.).

### `PgBinaryCopy.bytes` · [L6773](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6773)

```grace
pub fn bytes(mut self, v: Bytes) -> PgBinaryCopy
```

Raw bytea data or a custom type's binary wire representation.

### `PgBinaryCopy.finish` · [L6780](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6780)

```grace
pub fn finish(mut self) -> i64
```

Returns the server's COPY row count, or -1 on failure.

### `PgConn.connect` · [L6796](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6796)

```grace
pub fn connect(conn_str: str) -> PgConn
```

Connects to PostgreSQL using a `postgres://...` URI, libpq conninfo string, or `PG*` env vars.

### `PgConn.connect_timeout` · [L6801](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6801)

```grace
pub fn connect_timeout(conn_str: str, timeout_ms: i64) -> PgConn
```

Connects with an explicit timeout in milliseconds.

### `PgConn.connect_tls` · [L6808](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6808)

```grace
pub fn connect_tls(conn_str: str, tls_cfg: TlsConfig) -> PgConn
```

Connects with a custom `TlsConfig` (e.g. custom CA PEM for `verify-ca`/`verify-full`).

### `PgConn.connect_config` · [L6815](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6815)

```grace
pub fn connect_config(cfg: PgConfig) -> PgConn
```

Connects using a fully configured `PgConfig`.

### `PgConn.is_valid` · [L6858](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6858)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if connected and healthy.

### `PgConn.is_tls` · [L6862](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6862)

```grace
pub fn is_tls(self) -> bool
```

Returns `true` if the connection is using TLS 1.3 encryption.

### `PgConn.is_channel_bound` · [L6866](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6866)

```grace
pub fn is_channel_bound(self) -> bool
```

True only on a live connection authenticated with SCRAM-SHA-256-PLUS.

### `PgConn.ok` · [L6870](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6870)

```grace
pub fn ok(self) -> bool
```

Returns `true` if the most recent query/command succeeded.

### `PgConn.last_error` · [L6873](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6873)

```grace
pub fn last_error(self) -> str
```

Returns the last PostgreSQL error message (or `""`).

### `PgConn.sqlstate` · [L6876](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6876)

```grace
pub fn sqlstate(self) -> str
```

Returns the 5-character PostgreSQL SQLSTATE error code (e.g. `"23505"` unique violation).

### `PgConn.error_detail` · [L6879](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6879)

```grace
pub fn error_detail(self) -> str
```

Returns the PostgreSQL `DETAIL` error field (or `""`).

### `PgConn.error_hint` · [L6882](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6882)

```grace
pub fn error_hint(self) -> str
```

Returns the PostgreSQL `HINT` error field (or `""`).

### `PgConn.error_constraint` · [L6885](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6885)

```grace
pub fn error_constraint(self) -> str
```

Returns the violated PostgreSQL constraint name (or `""`).

### `PgConn.error_severity` · [L6888](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6888)

```grace
pub fn error_severity(self) -> str
```

Returns the non-localized error severity (`"ERROR"`, `"FATAL"`, etc.) or `""`.

### `PgConn.error_where` · [L6891](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6891)

```grace
pub fn error_where(self) -> str
```

Returns the PostgreSQL `WHERE` context of the last error (or `""`).

### `PgConn.error_position` · [L6894](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6894)

```grace
pub fn error_position(self) -> i64
```

Returns the 1-based SQL character position of the last error (or `0`).

### `PgConn.error_schema` · [L6897](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6897)

```grace
pub fn error_schema(self) -> str
```

Returns the PostgreSQL schema name associated with the last error (or `""`).

### `PgConn.error_table` · [L6900](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6900)

```grace
pub fn error_table(self) -> str
```

Returns the PostgreSQL table name associated with the last error (or `""`).

### `PgConn.error_column` · [L6903](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6903)

```grace
pub fn error_column(self) -> str
```

Returns the PostgreSQL column name associated with the last error (or `""`).

### `PgConn.has_pending_notice` · [L6906](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6906)

```grace
pub fn has_pending_notice(self) -> bool
```

Returns `true` if any server `NoticeResponse` messages (`RAISE NOTICE`, etc.) are queued.

### `PgConn.pop_notice` · [L6911](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6911)

```grace
pub fn pop_notice(mut self) -> PgNotice
```

Pops the next queued server `PgNotice` (or an invalid `PgNotice` if none pending).

### `PgConn.clear_notices` · [L6928](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6928)

```grace
pub fn clear_notices(mut self)
```

Discards all queued server notices.

### `PgConn.rows_affected` · [L6939](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6939)

```grace
pub fn rows_affected(self) -> i64
```

Returns affected row count of the most recent command.

### `PgConn.tx_status` · [L6943](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6943)

```grace
pub fn tx_status(self) -> i64
```

Returns current transaction status byte: `'I'` (73, idle), `'T'` (84, in tx), `'E'` (69, failed tx).

### `PgConn.in_transaction` · [L6947](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6947)

```grace
pub fn in_transaction(self) -> bool
```

Returns `true` if currently inside a transaction block.

### `PgConn.backend_pid` · [L6951](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6951)

```grace
pub fn backend_pid(self) -> i64
```

Returns the server backend process ID.

### `PgConn.server_param` · [L6954](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6954)

```grace
pub fn server_param(self, key: str) -> str
```

Returns a server startup parameter (e.g. `"server_version"`, `"TimeZone"`, `"server_encoding"`).

### `PgConn.server_version` · [L6960](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6960)

```grace
pub fn server_version(self) -> str
```

Returns the PostgreSQL server version string (e.g. `"17.12"`).

### `PgConn.server_version_num` · [L6963](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6963)

```grace
pub fn server_version_num(self) -> i64
```

Returns the numeric PostgreSQL server version (e.g. `170012` for `"17.12"`, `90624` for `"9.6.24"`, `180000` for `"18beta1"`).

### `PgConn.ping` · [L6998](https://github.com/egoist/grace/blob/master/std/postgres.grace#L6998)

```grace
pub fn ping(mut self) -> bool
```

Verifies connection liveness with a minimal round-trip.

### `PgConn.cancel` · [L7003](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7003)

```grace
pub fn cancel(self) -> bool
```

Sends an out-of-band PostgreSQL `CancelRequest` (`80877102`) to abort a running query on this backend.

### `PgConn.deallocate_all` · [L7018](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7018)

```grace
pub fn deallocate_all(mut self) -> bool
```

Deallocates all server-side cached prepared statements and clears the local statement cache.

### `PgConn.cached_statements` · [L7051](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7051)

```grace
pub fn cached_statements(self) -> i64
```

Number of live prepared statements owned by this connection.

### `PgConn.clear_statement_cache` · [L7055](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7055)

```grace
pub fn clear_statement_cache(mut self) -> bool
```

Close all driver-owned statements in one round trip. SQL PREPARE
statements created by the caller are left alone.

### `PgConn.prepare` · [L7069](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7069)

```grace
pub fn prepare(mut self, sql: str) -> PgStmt
```

Prepares (or returns cached!) server-side prepared statement with binary codecs.

### `PgConn.pipeline` · [L7083](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7083)

```grace
pub fn pipeline(self) -> PgPipeline
```

Starts a true wire-level pipeline batch (`PgPipeline`) over this connection!

### `PgConn.exec` · [L7099](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7099)

```grace
pub fn exec(mut self, sql: str) -> bool
```

Executes one or more SQL statements via Simple Query protocol (`'Q'`). Returns `true` iff ok.

### `PgConn.query` · [L7132](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7132)

```grace
pub fn query(mut self, sql: str) -> PgRows
```

Executes `sql` (parameterless) using the cached binary Extended Query protocol when possible,
returning all rows in a flat-arena `PgRows`.

### `PgConn.query_simple` · [L7144](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7144)

```grace
pub fn query_simple(mut self, sql: str) -> PgRows
```

Sends a Simple Query without preparing it. Returns the last row set in text format.

### `PgConn.query_all` · [L7205](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7205)

```grace
pub fn query_all(mut self, sql: str) -> PgRows
```

Alias for `pg.query(sql)`.

### `PgConn.query_i64` · [L7208](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7208)

```grace
pub fn query_i64(mut self, sql: str) -> i64
```

One-liner scalar `i64` query (zero `PgRows` allocation via cached binary statement!).

### `PgConn.query_f64` · [L7215](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7215)

```grace
pub fn query_f64(mut self, sql: str) -> f64
```

One-liner scalar `f64` query (zero `PgRows` allocation via cached binary statement!).

### `PgConn.query_str` · [L7222](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7222)

```grace
pub fn query_str(mut self, sql: str) -> str
```

One-liner scalar `str` query (zero `PgRows` allocation via cached binary statement!).

### `PgConn.query_bool` · [L7229](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7229)

```grace
pub fn query_bool(mut self, sql: str) -> bool
```

One-liner scalar `bool` query (zero `PgRows` allocation via cached binary statement!).

### `PgConn.query_json` · [L7236](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7236)

```grace
pub fn query_json(mut self, sql: str) -> str
```

One-liner JSON export directly from binary/text wire rows (`[{...},...]`).

### `PgConn.begin` · [L7242](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7242)

```grace
pub fn begin(mut self) -> bool
```

### `PgConn.begin_isolation` · [L7244](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7244)

```grace
pub fn begin_isolation(mut self, level: str) -> bool
```

### `PgConn.commit` · [L7254](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7254)

```grace
pub fn commit(mut self) -> bool
```

### `PgConn.rollback` · [L7256](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7256)

```grace
pub fn rollback(mut self) -> bool
```

### `PgConn.savepoint` · [L7258](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7258)

```grace
pub fn savepoint(mut self, name: str) -> bool
```

### `PgConn.release` · [L7266](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7266)

```grace
pub fn release(mut self, name: str) -> bool
```

### `PgConn.rollback_to` · [L7274](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7274)

```grace
pub fn rollback_to(mut self, name: str) -> bool
```

### `PgConn.transaction` · [L7284](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7284)

```grace
pub fn transaction(mut self, body: fn() -> bool) -> bool
```

Runs `body` inside an automatic ACID transaction: commits if `body()` returns `true`
and the connection is healthy, otherwise rolls back automatically.

### `PgConn.copy_binary_out` · [L7419](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7419)

```grace
pub fn copy_binary_out(mut self, sql: str) -> PgBinaryReader
```

Open COPY ... TO STDOUT (FORMAT binary) and consume its file header.

### `PgConn.copy_binary` · [L7437](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7437)

```grace
pub fn copy_binary(mut self, sql: str) -> PgBinaryCopy
```

Start a typed writer with COPY ... FROM STDIN (FORMAT binary).

### `PgConn.copy_begin` · [L7463](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7463)

```grace
pub fn copy_begin(mut self, copy_sql: str) -> bool
```

Starts COPY FROM STDIN. Send text or binary chunks, then call copy_end or copy_abort.

### `PgConn.copy_out_begin` · [L7468](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7468)

```grace
pub fn copy_out_begin(mut self, copy_sql: str) -> bool
```

Starts COPY TO STDOUT. The SQL selects text, CSV, or binary format.

### `PgConn.copy_read_into` · [L7493](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7493)

```grace
pub fn copy_read_into(mut self, mut chunk: Bytes) -> i64
```

Replace chunk with one CopyData payload. Returns its size, 0 at EOF
(last_affected holds the row count), or -1 on error. Reuses capacity.

### `PgConn.copy_read_bytes` · [L7501](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7501)

```grace
pub fn copy_read_bytes(mut self) -> Bytes
```

Returns an owned payload, empty at EOF or error. Check last_ok.

### `PgConn.copy_read_str` · [L7508](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7508)

```grace
pub fn copy_read_str(mut self) -> str
```

Reads a text or CSV payload, empty at EOF or error. Check last_ok.

### `PgConn.copy_out_end` · [L7515](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7515)

```grace
pub fn copy_out_end(mut self) -> i64
```

Discard unread output and return total rows, or -1 on error.

### `PgConn.copy_write_bytes` · [L7525](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7525)

```grace
pub fn copy_write_bytes(mut self, data: Bytes) -> bool
```

Streams a raw byte chunk (`CopyData` `'d'`) during an active `COPY FROM STDIN`.

### `PgConn.copy_write_str` · [L7536](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7536)

```grace
pub fn copy_write_str(mut self, chunk: str) -> bool
```

Streams a UTF-8 CSV/TSV text chunk during an active `COPY FROM STDIN`.

### `PgConn.copy_end` · [L7548](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7548)

```grace
pub fn copy_end(mut self) -> i64
```

Finishes COPY FROM STDIN and returns total copied rows or -1 on error.

### `PgConn.copy_abort` · [L7561](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7561)

```grace
pub fn copy_abort(mut self, reason: str)
```

Abort COPY FROM STDIN and retain the server's diagnostics.

### `PgConn.listen` · [L7572](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7572)

```grace
pub fn listen(mut self, channel: str) -> bool
```

Subscribes to PostgreSQL notification channel `channel`.

### `PgConn.unlisten` · [L7581](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7581)

```grace
pub fn unlisten(mut self, channel: str) -> bool
```

Unsubscribes from PostgreSQL notification channel `channel` (or `"*"` for all channels).

### `PgConn.notify` · [L7593](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7593)

```grace
pub fn notify(mut self, channel: str, payload: str) -> bool
```

Sends a PostgreSQL `NOTIFY` message on `channel` with `payload` (parameterized via `pg_notify`).

### `PgConn.has_pending_notify` · [L7600](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7600)

```grace
pub fn has_pending_notify(self) -> bool
```

Returns `true` if any asynchronous `NOTIFY` messages are already queued.

### `PgConn.pop_notify` · [L7605](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7605)

```grace
pub fn pop_notify(mut self) -> PgNotify
```

Pops the next queued asynchronous `PgNotify` (or invalid `PgNotify` if queue is empty).

### `PgConn.poll_notify` · [L7626](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7626)

```grace
pub fn poll_notify(mut self, timeout_ms: i64) -> PgNotify
```

Waits up to `timeout_ms` ms using OS `poll()` / `WSAPoll()` for an incoming `NOTIFY` message
(draining queued ones first, without mutating socket timeouts!).

### `PgConn.close` · [L7655](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7655)

```grace
pub fn close(mut self)
```

Gracefully sends `Terminate` (`'X'`) and closes the TCP / TLS socket.

### `PgPool.connect` · [L7839](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7839)

```grace
pub fn connect(conn_str: str, max_conns: i64) -> PgPool
```

Creates a thread-safe connection pool for `conn_str` holding up to `max_conns` warm connections.

### `PgPool.connect_config` · [L7844](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7844)

```grace
pub fn connect_config(cfg: PgConfig, max_conns: i64) -> PgPool
```

Creates a thread-safe connection pool from a `PgConfig` (preserving TLS & client cert settings).

### `PgPool.with_max_idle_ms` · [L7862](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7862)

```grace
pub fn with_max_idle_ms(mut self, ms: i64) -> PgPool
```

Evicts idle connections that have been unused for longer than `ms` milliseconds (`0` = disabled).

### `PgPool.with_max_lifetime_ms` · [L7868](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7868)

```grace
pub fn with_max_lifetime_ms(mut self, ms: i64) -> PgPool
```

Evicts connections older than `ms` milliseconds since initial connect (`0` = disabled).

### `PgPool.with_reset_on_release` · [L7875](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7875)

```grace
pub fn with_reset_on_release(mut self, enable: bool) -> PgPool
```

When enabled, runs `DISCARD ALL` and clears pending notifications on every `release()`
to ensure full session isolation between tenants.

### `PgPool.acquire` · [L7881](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7881)

```grace
pub fn acquire(mut self) -> PgConn
```

Acquires a warm idle connection from the pool (or dials a fresh one up to `max_conns`).

### `PgPool.try_acquire` · [L7887](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7887)

```grace
pub fn try_acquire(mut self) -> PgConn
```

Opens or borrows a connection without waiting for a busy pool.

### `PgPool.acquire_timeout` · [L7890](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7890)

```grace
pub fn acquire_timeout(mut self, max_wait: i64) -> PgConn
```

Bounds time waiting for a free slot. Dialing uses the connection timeout.

### `PgPool.release` · [L7955](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7955)

```grace
pub fn release(mut self, mut conn: PgConn)
```

Return a session to the pool, invalidating the handle and its aliases.
Roll back an unfinished transaction and discard sessions with unread results.

### `PgPool.idle_count` · [L7994](https://github.com/egoist/grace/blob/master/std/postgres.grace#L7994)

```grace
pub fn idle_count(self) -> i64
```

Returns the number of currently idle warm connections in the pool.

### `PgPool.active_count` · [L8002](https://github.com/egoist/grace/blob/master/std/postgres.grace#L8002)

```grace
pub fn active_count(self) -> i64
```

Returns the number of currently checked-out active connections.

### `PgPool.is_valid` · [L8011](https://github.com/egoist/grace/blob/master/std/postgres.grace#L8011)

```grace
pub fn is_valid(self) -> bool
```

Returns `true` if the pool is initialized and not closed.

### `PgPool.close_all` · [L8014](https://github.com/egoist/grace/blob/master/std/postgres.grace#L8014)

```grace
pub fn close_all(mut self)
```

Gracefully closes all idle connections held by the pool and marks it closed.

### `PgPool.close` · [L8027](https://github.com/egoist/grace/blob/master/std/postgres.grace#L8027)

```grace
pub fn close(mut self)
```

Alias for `close_all()`.

