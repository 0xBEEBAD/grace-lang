# `std.tls`

```grace
use std.tls
```

Grace 100% Pure-Grace TLS 1.3 (RFC 8446) & X.509 v3 PKI (`std.tls`).

Zero OpenSSL, zero BoringSSL, zero external C TLS libraries — works out of
the box across statically linked musl and all 8 cross-compiled targets!
- Full TLS 1.3 client & server state machines (RFC 8446)
- Cipher suites: `TLS_AES_128_GCM_SHA256` (0x1301), `TLS_AES_256_GCM_SHA384` (0x1302),
  and `TLS_CHACHA20_POLY1305_SHA256` (0x1303)
- Key exchange: `x25519` (1-RTT default) & `secp256r1` (with `HelloRetryRequest`)
- Full ASN.1 DER/PEM + X.509 v3 certificate chain, validity, BasicConstraints,
  SAN/CN wildcard hostname matching, and Ed25519 / ECDSA P-256 / ECDSA P-384 /
  RSA-PKCS1v15 / RSA-PSS signature verification
- Native SNI, ALPN (`h2`, `http/1.1`), `KeyUpdate`, `NewSessionTicket`, `close_notify`

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/tls.grace)

## Types & Structs

### `X509Cert` · [L228](https://github.com/egoist/grace/blob/master/std/tls.grace#L228)

```grace
pub struct X509Cert {
    pub valid: bool,
    pub tbs_raw: Bytes,
    pub issuer_raw: Bytes,
    pub subject_raw: Bytes,
    pub subject_hash: str,
    pub issuer_hash: str,
    pub common_name: str,
    pub san_dns: StrVec,
    pub san_ips: StrVec,
    pub not_before: i64,
    pub not_after: i64,
    pub is_ca: bool,
    pub pubkey_kind: i64,
    pub pubkey_a: Bytes, // RSA modulus `n`, or EC uncompressed point, or Ed25519 32B pub
    pub pubkey_b: Bytes, // RSA exponent `e`
    pub sig_alg: i64,
    pub sig_bytes: Bytes,
}
```

### `TlsConfig` · [L969](https://github.com/egoist/grace/blob/master/std/tls.grace#L969)

```grace
pub struct TlsConfig {
    pub verify_peer: bool,
    pub verify_hostname: bool,
    pub ca_pem: str,
    pub alpn_csv: str,
    pub timeout_ms: i64,
    pub client_cert_pem: str,
    pub client_key_pem: str,
    client_cert_err: str,
}
```

Client TLS 1.3 configuration (CA verification, hostname verification, client certificates, ALPN, timeouts).

### `TlsServerConfig` · [L1085](https://github.com/egoist/grace/blob/master/std/tls.grace#L1085)

```grace
pub struct TlsServerConfig {
    pub valid: bool,
    pub cert_der: Bytes,
    pub cert_offs: Vec,
    pub cert_lens: Vec,
    pub cert_hs_msg: Bytes,
    pub empty_hash_256: Bytes,
    pub derived_early_256: Bytes,
    pub empty_hash_384: Bytes,
    pub derived_early_384: Bytes,
    pub alpn_protos: StrVec,
    pub alpn_has_h1: bool,
    pub key_kind: i64,    // PUBKEY_ED25519 or PUBKEY_P256
    pub priv_key: Bytes,  // 32-byte Ed25519 seed or 32-byte P-256 scalar
    pub alpn_csv: str,
    pub client_ca_pem: str,
    pub request_client_cert: bool,
    pub require_client_cert: bool,
    pub client_req_ctx: Bytes,
    pub client_sig_algs: Vec,
}
```

Server TLS 1.3 configuration holding parsed PEM certificate chain and private key (Ed25519 or ECDSA P-256).

### `TlsStream` · [L1483](https://github.com/egoist/grace/blob/master/std/tls.grace#L1483)

```grace
pub struct TlsStream {
    pub sock: TcpStream,
    pub ok: bool,
    pub err: str,
    pub cipher: i64,
    pub alpn_proto: str,
    pub peer_cn: str,
    pub eof: bool,
    // Traffic keys & sequence counters
    pub r_secret: Bytes,
    pub r_key: Bytes,
    pub r_iv: Bytes,
    pub r_seq: i64,
    pub w_secret: Bytes,
    pub w_key: Bytes,
    pub w_iv: Bytes,
    pub w_seq: i64,
    pub encrypted_r: bool,
    pub encrypted_w: bool,
    // Reusable wire / plaintext & AEAD scratch buffers (zero per-record heap churn!)
    pub rx_wire: Bytes,
    pub rx_app: Bytes,
    pub hs_buf: Bytes,
    pub tx_inner: Bytes,
    pub tx_hdr: Bytes,
    pub tx_ct: Bytes,
    pub tx_wire: Bytes,
    pub rx_aad: Bytes,
    pub rx_ct: Bytes,
    pub rx_inner: Bytes,
    pub nonce_buf: Bytes,
}
```

Active TLS 1.3 encrypted connection (client or server) with reusable record buffers.

## Constants

### `CIPHER_AES_128_GCM_SHA256` · [L30](https://github.com/egoist/grace/blob/master/std/tls.grace#L30)

```grace
pub const CIPHER_AES_128_GCM_SHA256: i64       = 0x1301
```

### `CIPHER_AES_256_GCM_SHA384` · [L31](https://github.com/egoist/grace/blob/master/std/tls.grace#L31)

```grace
pub const CIPHER_AES_256_GCM_SHA384: i64       = 0x1302
```

### `CIPHER_CHACHA20_POLY1305_SHA256` · [L32](https://github.com/egoist/grace/blob/master/std/tls.grace#L32)

```grace
pub const CIPHER_CHACHA20_POLY1305_SHA256: i64 = 0x1303
```

## Functions

### `parse_x509` · [L417](https://github.com/egoist/grace/blob/master/std/tls.grace#L417)

```grace
pub fn parse_x509(der: Bytes) -> X509Cert
```

Parses an X.509 v3 DER certificate into `X509Cert`.

### `verify_hostname` · [L618](https://github.com/egoist/grace/blob/master/std/tls.grace#L618)

```grace
pub fn verify_hostname(pattern: str, host: str) -> bool
```

RFC 6125 / RFC 9525 hostname matching (exact case-insensitive or single-label left-most wildcard `*.example.com`).

### `parse_x509_pem` · [L804](https://github.com/egoist/grace/blob/master/std/tls.grace#L804)

```grace
pub fn parse_x509_pem(pem: str) -> X509Cert
```

Parses the first `CERTIFICATE` block in a PEM string into an `X509Cert`.

### `has_valid_pem_cert` · [L815](https://github.com/egoist/grace/blob/master/std/tls.grace#L815)

```grace
pub fn has_valid_pem_cert(pem: str) -> bool
```

Returns `true` iff `pem` contains at least one valid X.509 `CERTIFICATE` block and no malformed blocks.

### `verify_pem_chain` · [L831](https://github.com/egoist/grace/blob/master/std/tls.grace#L831)

```grace
pub fn verify_pem_chain(chain_pem: str, host: str, ca_pem: str) -> bool
```

Verifies a PEM certificate chain against `host` and `ca_pem` (or OS system Root CAs if `ca_pem` is empty).

### `cipher_suite_name` · [L865](https://github.com/egoist/grace/blob/master/std/tls.grace#L865)

```grace
pub fn cipher_suite_name(cipher: i64) -> str
```

### `validate_client_cert` · [L1372](https://github.com/egoist/grace/blob/master/std/tls.grace#L1372)

```grace
pub fn validate_client_cert(cfg: TlsConfig) -> str
```

Validates any client certificate & private key configured on `cfg`.
Returns `""` if no client certificate is configured or if the certificate chain and private key are valid and match.

### `connect` · [L3121](https://github.com/egoist/grace/blob/master/std/tls.grace#L3121)

```grace
pub fn connect(host: str, port: i64) -> TlsStream
```

Convenience helper: connects to `host:port` over TLS 1.3 with system CA verification.

### `connect_config` · [L3126](https://github.com/egoist/grace/blob/master/std/tls.grace#L3126)

```grace
pub fn connect_config(host: str, port: i64, cfg: TlsConfig) -> TlsStream
```

Convenience helper: connects to `host:port` over TLS 1.3 with explicit `TlsConfig`.

## Methods

### `TlsConfig.default` · [L982](https://github.com/egoist/grace/blob/master/std/tls.grace#L982)

```grace
pub fn default() -> TlsConfig
```

Standard secure TLS 1.3 client config (verifies system Root CAs & hostname).

### `TlsConfig.with_alpn` · [L996](https://github.com/egoist/grace/blob/master/std/tls.grace#L996)

```grace
pub fn with_alpn(alpn_csv: str) -> TlsConfig
```

Creates a secure TLS 1.3 client config offering ALPN protocols (e.g. `"h2,http/1.1"`).

### `TlsConfig.with_ca` · [L1010](https://github.com/egoist/grace/blob/master/std/tls.grace#L1010)

```grace
pub fn with_ca(ca_pem: str, alpn_csv: str) -> TlsConfig
```

Creates a secure TLS 1.3 client config pinned to a custom PEM CA bundle.

### `TlsConfig.insecure` · [L1024](https://github.com/egoist/grace/blob/master/std/tls.grace#L1024)

```grace
pub fn insecure() -> TlsConfig
```

Creates an insecure config skipping peer certificate verification (for local dev/tests only).

### `TlsConfig.copy` · [L1038](https://github.com/egoist/grace/blob/master/std/tls.grace#L1038)

```grace
pub fn copy(self) -> TlsConfig
```

Returns a fresh independent copy of this `TlsConfig`.

### `TlsConfig.with_client_cert_pem` · [L1052](https://github.com/egoist/grace/blob/master/std/tls.grace#L1052)

```grace
pub fn with_client_cert_pem(take self, cert_pem: str, key_pem: str) -> TlsConfig
```

Configures a client certificate chain and matching private key in PEM format (Ed25519 or ECDSA P-256).

### `TlsConfig.with_client_cert_files` · [L1061](https://github.com/egoist/grace/blob/master/std/tls.grace#L1061)

```grace
pub fn with_client_cert_files(take self, cert_path: str, key_path: str) -> TlsConfig with fs.Read
```

**Effects:** `with fs.Read`

Loads a client certificate chain and private key from regular PEM files on disk.
On Unix, the private key must be owned by the current effective UID (or root with at most `0640`) and have no group/world permissions (`0600`).

### `TlsConfig.client_cert_error` · [L1081](https://github.com/egoist/grace/blob/master/std/tls.grace#L1081)

```grace
pub fn client_cert_error(self) -> str
```

Returns any file-load error captured by `with_client_cert_files`, or `""`.

### `TlsServerConfig.from_pem` · [L1379](https://github.com/egoist/grace/blob/master/std/tls.grace#L1379)

```grace
pub fn from_pem(cert_pem: str, key_pem: str, alpn_csv: str) -> TlsServerConfig
```

Creates a TLS 1.3 server config from PEM certificate chain and PEM private key (Ed25519 or ECDSA P-256).

### `TlsServerConfig.from_pem_files` · [L1461](https://github.com/egoist/grace/blob/master/std/tls.grace#L1461)

```grace
pub fn from_pem_files(cert_path: str, key_path: str, alpn_csv: str) -> TlsServerConfig with fs.Read
```

**Effects:** `with fs.Read`

Loads a TLS 1.3 server config directly from PEM files on disk.

### `TlsServerConfig.with_client_ca` · [L1468](https://github.com/egoist/grace/blob/master/std/tls.grace#L1468)

```grace
pub fn with_client_ca(take self, ca_pem: str, required: bool) -> TlsServerConfig
```

Requests (and optionally requires) a client certificate verified against `ca_pem`.

### `TlsServerConfig.is_valid` · [L1475](https://github.com/egoist/grace/blob/master/std/tls.grace#L1475)

```grace
pub fn is_valid(self) -> bool
```

### `TlsStream.empty` · [L2875](https://github.com/egoist/grace/blob/master/std/tls.grace#L2875)

```grace
pub fn empty() -> TlsStream
```

Creates an inert, closed `TlsStream` placeholder with zero buffer pre-allocations and no handshake.

### `TlsStream.connect` · [L2909](https://github.com/egoist/grace/blob/master/std/tls.grace#L2909)

```grace
pub fn connect(host: str, port: i64) -> TlsStream
```

Connects to `host:port` using TLS 1.3 with default OS Root CA verification.

### `TlsStream.connect_config` · [L2914](https://github.com/egoist/grace/blob/master/std/tls.grace#L2914)

```grace
pub fn connect_config(host: str, port: i64, cfg: TlsConfig) -> TlsStream
```

Connects to `host:port` using TLS 1.3 with custom `TlsConfig` (ALPN, custom CA, timeout).

### `TlsStream.wrap_client` · [L2923](https://github.com/egoist/grace/blob/master/std/tls.grace#L2923)

```grace
pub fn wrap_client(take sock: TcpStream, host: str, cfg: TlsConfig) -> TlsStream
```

Performs a TLS 1.3 client handshake over an already-connected `TcpStream`.

### `TlsStream.wrap_client_bound` · [L2934](https://github.com/egoist/grace/blob/master/std/tls.grace#L2934)

```grace
pub fn wrap_client_bound(take sock: TcpStream, host: str, cfg: TlsConfig, mut endpoint: Bytes) -> TlsStream
```

Like wrap_client, with the raw RFC 5929 tls-server-end-point digest
in endpoint. The buffer is empty on failure or an unsupported signature.

### `TlsStream.accept` · [L2944](https://github.com/egoist/grace/blob/master/std/tls.grace#L2944)

```grace
pub fn accept(take sock: TcpStream, cfg: TlsServerConfig) -> TlsStream
```

Performs a TLS 1.3 server handshake over an accepted `TcpStream`.

### `TlsStream.accept_fd` · [L2953](https://github.com/egoist/grace/blob/master/std/tls.grace#L2953)

```grace
pub fn accept_fd(fd: i64, cfg: TlsServerConfig) -> TlsStream
```

High-speed server accept over raw socket `fd`, reusing thread-local recycled `TlsStream` buffers.

### `TlsStream.is_valid` · [L2961](https://github.com/egoist/grace/blob/master/std/tls.grace#L2961)

```grace
pub fn is_valid(self) -> bool
```

### `TlsStream.fd` · [L2962](https://github.com/egoist/grace/blob/master/std/tls.grace#L2962)

```grace
pub fn fd(self) -> i64
```

### `TlsStream.has_buffered` · [L2963](https://github.com/egoist/grace/blob/master/std/tls.grace#L2963)

```grace
pub fn has_buffered(self) -> bool
```

### `TlsStream.last_error` · [L2964](https://github.com/egoist/grace/blob/master/std/tls.grace#L2964)

```grace
pub fn last_error(self) -> str
```

### `TlsStream.alpn` · [L2965](https://github.com/egoist/grace/blob/master/std/tls.grace#L2965)

```grace
pub fn alpn(self) -> str
```

### `TlsStream.cipher_name` · [L2966](https://github.com/egoist/grace/blob/master/std/tls.grace#L2966)

```grace
pub fn cipher_name(self) -> str
```

### `TlsStream.peer_cn` · [L2967](https://github.com/egoist/grace/blob/master/std/tls.grace#L2967)

```grace
pub fn peer_cn(self) -> str
```

### `TlsStream.read_into` · [L2972](https://github.com/egoist/grace/blob/master/std/tls.grace#L2972)

```grace
pub fn read_into(mut self, mut buf: Bytes, max_bytes: i64) -> i64
```

Reads decrypted application bytes onto the end of `buf` (up to `max_bytes`).
Transparently handles post-handshake `NewSessionTicket` and `KeyUpdate` messages.
Returns bytes appended (> 0), `0` on clean EOF / `close_notify`, or `-1` on error.

### `TlsStream.write_all` · [L3039](https://github.com/egoist/grace/blob/master/std/tls.grace#L3039)

```grace
pub fn write_all(mut self, buf: Bytes) -> bool
```

Encrypts and writes all bytes of `buf` over the TLS 1.3 connection.

### `TlsStream.write_all_slice` · [L3046](https://github.com/egoist/grace/blob/master/std/tls.grace#L3046)

```grace
pub fn write_all_slice(mut self, buf: Bytes, off: i64, len: i64) -> bool
```

Encrypts and writes `buf[off..off+len]` over the TLS 1.3 connection.

### `TlsStream.write_str` · [L3053](https://github.com/egoist/grace/blob/master/std/tls.grace#L3053)

```grace
pub fn write_str(mut self, s: str) -> bool
```

Encrypts and writes string `s` over the TLS 1.3 connection.

### `TlsStream.close` · [L3058](https://github.com/egoist/grace/blob/master/std/tls.grace#L3058)

```grace
pub fn close(mut self)
```

Sends a TLS 1.3 `close_notify` alert (when peer hasn't closed), closes TCP, and releases record buffers.

### `TlsStream.close_and_recycle` · [L3088](https://github.com/egoist/grace/blob/master/std/tls.grace#L3088)

```grace
pub fn close_and_recycle(mut self)
```

Closes the TLS stream and returns it to the thread-local buffer recycler (for zero-alloc server loops).

