// examples/frame_parser.grace — Zero-Copy Binary Frame Parser with DBM Proofs,
// Caller-Owned Arena & Modular Split Borrows.

use std.mem.Arena

pub copy enum ParseError {
    Truncated { need: usize, have: usize }
    BadMagic(u32)
    InvalidUtf8
}

pub struct Header {
    pub version: u16
    pub kind: u16
    pub body_len: usize
}

// Static relational preconditions: Octagon/DBM proves zero bounds & overflow checks!
pub fn read_u32_be(buf: [u8], at: usize) -> u32
    requires at + 4 <= buf.len()
{
    u32.from_be_bytes(buf[at..at + 4])
}

pub fn read_u16_be(buf: [u8], at: usize) -> u16
    requires at + 2 <= buf.len()
{
    u16.from_be_bytes(buf[at..at + 2])
}

pub fn parse_header(buf: [u8]) -> Header throws ParseError {
    check buf.len() >= 12 else throw .Truncated { need: 12, have: buf.len() }

    let magic = read_u32_be(buf, 0)
    if magic != 0x4752_4143 { throw .BadMagic(magic) }

    let version = read_u16_be(buf, 4)
    let kind = read_u16_be(buf, 6)
    let body_len = usize.from(read_u32_be(buf, 8))
    Header { version, kind, body_len }
}

// Allocates tag slices directly into the CALLER's arena — zero heap copies!
pub fn parse_tags(
    mut arena: Arena,
    src: [u8],
) -> [ref str of(src)] of(arena) throws ParseError {
    let text = std.str.from_utf8(src) ?? throw .InvalidUtf8
    text.split(",")
        .map { part => part.trim() }
        .filter { part => !part.is_empty() }
        .collect_in(mut arena)
}

pub struct Session {
    pub(read) id: str
    pub rx_bytes: u64 = 0
    pub frames: u64 = 0
}

impl Session {
    pub fn record_frame(self.{mut rx_bytes, mut frames}, size: usize) {
        self.rx_bytes += u64.from(size)
        self.frames += 1
    }
}

test "zero-copy binary parser with DBM proofs, caller arena and split borrows" {
    let raw = b"GRAC\x00\x01\x00\x02\x00\x00\x00\x05hello"
    let hdr = parse_header(raw)?
    assert hdr.version == 1
    assert hdr.kind == 2
    assert hdr.body_len == 5

    var arena = Arena.new()
    let tags = parse_tags(mut arena, b"alpha, beta, , gamma")?
    assert tags == ["alpha", "beta", "gamma"]

    var sess = Session { id: "conn-01" }
    let sid: ref str = sess.id
    sess.record_frame(raw.len())
    assert sid == "conn-01"
    assert sess.frames == 1
    assert sess.rx_bytes == 17
}
