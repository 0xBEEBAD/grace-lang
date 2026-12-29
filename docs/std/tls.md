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

### `X509Cert` · [L163](https://github.com/egoist/grace/blob/master/std/tls.grace#L163)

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

### `TlsConfig` · [L843](https://github.com/egoist/grace/blob/master/std/tls.grace#L843)

```grace
pub struct TlsConfig {
    pub verify_peer: bool,
    pub ca_pem: str,
    pub alpn_csv: str,
    pub timeout_ms: i64,
}
```

Client TLS 1.3 configuration (CA verification, ALPN protocols, timeouts).

### `TlsServerConfig` · [L893](https://github.com/egoist/grace/blob/master/std/tls.grace#L893)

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
}
```

Server TLS 1.3 configuration holding parsed PEM certificate chain and private key (Ed25519 or ECDSA P-256).

### `TlsStream` · [L1060](https://github.com/egoist/grace/blob/master/std/tls.grace#L1060)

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

### `CIPHER_AES_128_GCM_SHA256` · [L28](https://github.com/egoist/grace/blob/master/std/tls.grace#L28)

```grace
pub const CIPHER_AES_128_GCM_SHA256: i64       = 0x1301
```

### `CIPHER_AES_256_GCM_SHA384` · [L29](https://github.com/egoist/grace/blob/master/std/tls.grace#L29)

```grace
pub const CIPHER_AES_256_GCM_SHA384: i64       = 0x1302
```

### `CIPHER_CHACHA20_POLY1305_SHA256` · [L30](https://github.com/egoist/grace/blob/master/std/tls.grace#L30)

```grace
pub const CIPHER_CHACHA20_POLY1305_SHA256: i64 = 0x1303
```

## Functions

### `parse_x509` · [L327](https://github.com/egoist/grace/blob/master/std/tls.grace#L327)

```grace
pub fn parse_x509(der: Bytes) -> X509Cert
```

Parses an X.509 v3 DER certificate into `X509Cert`.

### `verify_hostname` · [L528](https://github.com/egoist/grace/blob/master/std/tls.grace#L528)

```grace
pub fn verify_hostname(pattern: str, host: str) -> bool
```

RFC 6125 / RFC 9525 hostname matching (exact case-insensitive or single-label left-most wildcard `*.example.com`).

### `parse_x509_pem` · [L698](https://github.com/egoist/grace/blob/master/std/tls.grace#L698)

```grace
pub fn parse_x509_pem(pem: str) -> X509Cert
```

Parses the first `CERTIFICATE` block in a PEM string into an `X509Cert`.

### `verify_pem_chain` · [L709](https://github.com/egoist/grace/blob/master/std/tls.grace#L709)

```grace
pub fn verify_pem_chain(chain_pem: str, host: str, ca_pem: str) -> bool
```

Verifies a PEM certificate chain against `host` and `ca_pem` (or OS system Root CAs if `ca_pem` is empty).

### `cipher_suite_name` · [L743](https://github.com/egoist/grace/blob/master/std/tls.grace#L743)

```grace
pub fn cipher_suite_name(cipher: i64) -> str
```

### `connect` · [L2346](https://github.com/egoist/grace/blob/master/std/tls.grace#L2346)

```grace
pub fn connect(host: str, port: i64) -> TlsStream
```

Convenience helper: connects to `host:port` over TLS 1.3 with system CA verification.

### `connect_config` · [L2351](https://github.com/egoist/grace/blob/master/std/tls.grace#L2351)

```grace
pub fn connect_config(host: str, port: i64, cfg: TlsConfig) -> TlsStream
```

Convenience helper: connects to `host:port` over TLS 1.3 with explicit `TlsConfig`.

## Methods

### `TlsConfig.default` · [L852](https://github.com/egoist/grace/blob/master/std/tls.grace#L852)

```grace
pub fn default() -> TlsConfig
```

Standard secure TLS 1.3 client config (verifies system Root CAs & hostname).

### `TlsConfig.with_alpn` · [L862](https://github.com/egoist/grace/blob/master/std/tls.grace#L862)

```grace
pub fn with_alpn(alpn_csv: str) -> TlsConfig
```

Creates a secure TLS 1.3 client config offering ALPN protocols (e.g. `"h2,http/1.1"`).

### `TlsConfig.with_ca` · [L872](https://github.com/egoist/grace/blob/master/std/tls.grace#L872)

```grace
pub fn with_ca(ca_pem: str, alpn_csv: str) -> TlsConfig
```

Creates a secure TLS 1.3 client config pinned to a custom PEM CA bundle.

### `TlsConfig.insecure` · [L882](https://github.com/egoist/grace/blob/master/std/tls.grace#L882)

```grace
pub fn insecure() -> TlsConfig
```

Creates an insecure config skipping peer certificate verification (for local dev/tests only).

### `TlsServerConfig.from_pem` · [L975](https://github.com/egoist/grace/blob/master/std/tls.grace#L975)

```grace
pub fn from_pem(cert_pem: str, key_pem: str, alpn_csv: str) -> TlsServerConfig
```

Creates a TLS 1.3 server config from PEM certificate chain and PEM private key (Ed25519 or ECDSA P-256).

### `TlsServerConfig.from_pem_files` · [L1046](https://github.com/egoist/grace/blob/master/std/tls.grace#L1046)

```grace
pub fn from_pem_files(cert_path: str, key_path: str, alpn_csv: str) -> TlsServerConfig with fs.Read
```

**Effects:** `with fs.Read`

Loads a TLS 1.3 server config directly from PEM files on disk.

### `TlsServerConfig.is_valid` · [L1052](https://github.com/egoist/grace/blob/master/std/tls.grace#L1052)

```grace
pub fn is_valid(self) -> bool
```

### `TlsStream.connect` · [L2146](https://github.com/egoist/grace/blob/master/std/tls.grace#L2146)

```grace
pub fn connect(host: str, port: i64) -> TlsStream
```

Connects to `host:port` using TLS 1.3 with default OS Root CA verification.

### `TlsStream.connect_config` · [L2151](https://github.com/egoist/grace/blob/master/std/tls.grace#L2151)

```grace
pub fn connect_config(host: str, port: i64, cfg: TlsConfig) -> TlsStream
```

Connects to `host:port` using TLS 1.3 with custom `TlsConfig` (ALPN, custom CA, timeout).

### `TlsStream.wrap_client` · [L2160](https://github.com/egoist/grace/blob/master/std/tls.grace#L2160)

```grace
pub fn wrap_client(sock: TcpStream, host: str, cfg: TlsConfig) -> TlsStream
```

Performs a TLS 1.3 client handshake over an already-connected `TcpStream`.

### `TlsStream.accept` · [L2169](https://github.com/egoist/grace/blob/master/std/tls.grace#L2169)

```grace
pub fn accept(sock: TcpStream, cfg: TlsServerConfig) -> TlsStream
```

Performs a TLS 1.3 server handshake over an accepted `TcpStream`.

### `TlsStream.accept_fd` · [L2178](https://github.com/egoist/grace/blob/master/std/tls.grace#L2178)

```grace
pub fn accept_fd(fd: i64, cfg: TlsServerConfig) -> TlsStream
```

High-speed server accept over raw socket `fd`, reusing thread-local recycled `TlsStream` buffers.

### `TlsStream.is_valid` · [L2186](https://github.com/egoist/grace/blob/master/std/tls.grace#L2186)

```grace
pub fn is_valid(self) -> bool
```

### `TlsStream.fd` · [L2187](https://github.com/egoist/grace/blob/master/std/tls.grace#L2187)

```grace
pub fn fd(self) -> i64
```

### `TlsStream.has_buffered` · [L2188](https://github.com/egoist/grace/blob/master/std/tls.grace#L2188)

```grace
pub fn has_buffered(self) -> bool
```

### `TlsStream.last_error` · [L2189](https://github.com/egoist/grace/blob/master/std/tls.grace#L2189)

```grace
pub fn last_error(self) -> str
```

### `TlsStream.alpn` · [L2190](https://github.com/egoist/grace/blob/master/std/tls.grace#L2190)

```grace
pub fn alpn(self) -> str
```

### `TlsStream.cipher_name` · [L2191](https://github.com/egoist/grace/blob/master/std/tls.grace#L2191)

```grace
pub fn cipher_name(self) -> str
```

### `TlsStream.peer_cn` · [L2192](https://github.com/egoist/grace/blob/master/std/tls.grace#L2192)

```grace
pub fn peer_cn(self) -> str
```

### `TlsStream.read_into` · [L2197](https://github.com/egoist/grace/blob/master/std/tls.grace#L2197)

```grace
pub fn read_into(mut self, mut buf: Bytes, max_bytes: i64) -> i64
```

Reads decrypted application bytes onto the end of `buf` (up to `max_bytes`).
Transparently handles post-handshake `NewSessionTicket` and `KeyUpdate` messages.
Returns bytes appended (> 0), `0` on clean EOF / `close_notify`, or `-1` on error.

### `TlsStream.write_all` · [L2264](https://github.com/egoist/grace/blob/master/std/tls.grace#L2264)

```grace
pub fn write_all(mut self, buf: Bytes) -> bool
```

Encrypts and writes all bytes of `buf` over the TLS 1.3 connection.

### `TlsStream.write_all_slice` · [L2271](https://github.com/egoist/grace/blob/master/std/tls.grace#L2271)

```grace
pub fn write_all_slice(mut self, buf: Bytes, off: i64, len: i64) -> bool
```

Encrypts and writes `buf[off..off+len]` over the TLS 1.3 connection.

### `TlsStream.write_str` · [L2278](https://github.com/egoist/grace/blob/master/std/tls.grace#L2278)

```grace
pub fn write_str(mut self, s: str) -> bool
```

Encrypts and writes string `s` over the TLS 1.3 connection.

### `TlsStream.close` · [L2283](https://github.com/egoist/grace/blob/master/std/tls.grace#L2283)

```grace
pub fn close(mut self)
```

Sends a TLS 1.3 `close_notify` alert (when peer hasn't closed), closes TCP, and releases record buffers.

### `TlsStream.close_and_recycle` · [L2313](https://github.com/egoist/grace/blob/master/std/tls.grace#L2313)

```grace
pub fn close_and_recycle(mut self)
```

Closes the TLS stream and returns it to the thread-local buffer recycler (for zero-alloc server loops).

