//! Pure-Rust VM implementations of the entire Grace Standard Library (`std.*`).
//!
//! Produces bit-for-bit identical results to the native LLVM + C/SIMD runtime kernels
//! so `grace test` / `grace run` (VM) and `grace build --release` (LLVM x86_64)
//! have 100% behavioral parity across all 19 `std` modules.

use crate::vm::{Control, Value};
use std::collections::{BinaryHeap, HashMap, HashSet, VecDeque};
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug)]
pub enum StdObj {
    IntMap(HashMap<i64, i64>),
    IntSet(HashSet<i64>),
    StrMap(HashMap<String, i64>),
    BitSet { words: Vec<u64>, nbits: usize },
    Deque(VecDeque<i64>),
    Heap(BinaryHeap<i64>),
    StrBuilder(String),
    Html(String),
    UiNode(VmUiNode),
    JsonDoc(VmJsonDoc),
    Rng([u64; 4]),
    Atomic(AtomicI64),
}

#[derive(Debug, Clone, PartialEq)]
pub struct VmUiNode {
    pub tag: String,
    pub id: String,
    pub cls: String,
    pub text: String,
    pub props: Vec<(String, String)>,
    pub children: Vec<VmUiNode>,
}

impl VmUiNode {
    pub fn elem(tag: impl Into<String>, id: impl Into<String>, cls: impl Into<String>) -> Self {
        Self {
            tag: tag.into(),
            id: id.into(),
            cls: cls.into(),
            text: String::new(),
            props: Vec::new(),
            children: Vec::new(),
        }
    }

    pub fn fragment() -> Self {
        Self::elem("fragment", "", "")
    }

    pub fn text_node(text: impl Into<String>) -> Self {
        let mut n = Self::elem("#text", "", "");
        n.text = text.into();
        n
    }

    pub fn set_prop(&mut self, key: &str, val: String) {
        if key == "id" {
            self.id = val;
            return;
        }
        if key == "class" {
            if !self.cls.is_empty() && !val.is_empty() {
                self.cls.push(' ');
                self.cls.push_str(&val);
            } else if !val.is_empty() {
                self.cls = val;
            }
            return;
        }
        for (k, v) in &mut self.props {
            if k == key {
                *v = val;
                return;
            }
        }
        self.props.push((key.to_string(), val));
    }

    pub fn append_child(&mut self, child: VmUiNode) {
        if child.tag == "fragment" && child.id.is_empty() && child.cls.is_empty() {
            for c in child.children {
                self.append_child(c);
            }
        } else {
            self.children.push(child);
        }
    }

    pub fn collect_text(&self, out: &mut String) {
        if !self.text.is_empty() {
            out.push_str(&self.text);
        }
        for c in &self.children {
            c.collect_text(out);
        }
    }

    pub fn prop(&self, key: &str) -> String {
        if key == "id" {
            return self.id.clone();
        }
        if key == "class" {
            return self.cls.clone();
        }
        self.props
            .iter()
            .find(|(k, _)| k == key)
            .map(|(_, v)| v.clone())
            .unwrap_or_default()
    }

    pub fn has_prop(&self, key: &str) -> bool {
        if key == "id" {
            return !self.id.is_empty();
        }
        if key == "class" {
            return !self.cls.is_empty();
        }
        self.props.iter().any(|(k, _)| k == key)
    }

    pub fn find_id(&self, id: &str) -> Option<&VmUiNode> {
        if self.id == id {
            return Some(self);
        }
        for c in &self.children {
            if let Some(f) = c.find_id(id) {
                return Some(f);
            }
        }
        None
    }

    pub fn to_json(&self) -> String {
        let mut out = String::new();
        self.write_json(&mut out);
        out
    }

    fn write_json_str(out: &mut String, s: &str) {
        out.push('"');
        for ch in s.chars() {
            match ch {
                '"' => out.push_str("\\\""),
                '\\' => out.push_str("\\\\"),
                '\n' => out.push_str("\\n"),
                '\r' => out.push_str("\\r"),
                '\t' => out.push_str("\\t"),
                c => out.push(c),
            }
        }
        out.push('"');
    }

    fn write_json(&self, out: &mut String) {
        if self.tag == "#text" {
            out.push_str("{\"text\":");
            Self::write_json_str(out, &self.text);
            out.push('}');
            return;
        }
        out.push_str("{\"tag\":");
        Self::write_json_str(out, &self.tag);
        if !self.id.is_empty() {
            out.push_str(",\"id\":");
            Self::write_json_str(out, &self.id);
        }
        if !self.cls.is_empty() {
            out.push_str(",\"class\":");
            Self::write_json_str(out, &self.cls);
        }
        if !self.props.is_empty() {
            out.push_str(",\"props\":{");
            for (i, (k, v)) in self.props.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                Self::write_json_str(out, k);
                out.push(':');
                Self::write_json_str(out, v);
            }
            out.push('}');
        }
        if !self.children.is_empty() {
            out.push_str(",\"children\":[");
            for (i, c) in self.children.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                c.write_json(out);
            }
            out.push(']');
        }
        out.push('}');
    }

    pub fn to_html(&self) -> String {
        let mut out = String::new();
        self.write_html(&mut out);
        out
    }

    fn write_html(&self, out: &mut String) {
        if self.tag == "#text" {
            out.push_str(&crate::html_dsl::escape_html_str(&self.text));
            return;
        }
        let is_frag = self.tag == "fragment";
        if !is_frag {
            out.push('<');
            out.push_str(&self.tag);
            if !self.id.is_empty() {
                out.push_str(" id=\"");
                out.push_str(&crate::html_dsl::escape_html_str(&self.id));
                out.push('"');
            }
            if !self.cls.is_empty() {
                out.push_str(" class=\"");
                out.push_str(&crate::html_dsl::escape_html_str(&self.cls));
                out.push('"');
            }
            for (k, v) in &self.props {
                out.push(' ');
                out.push_str(k);
                out.push_str("=\"");
                out.push_str(&crate::html_dsl::escape_html_str(v));
                out.push('"');
            }
            out.push('>');
        }
        for c in &self.children {
            c.write_html(out);
        }
        if !is_frag {
            out.push_str("</");
            out.push_str(&self.tag);
            out.push('>');
        }
    }

    pub fn diff_count(&self, other: &VmUiNode) -> i64 {
        let mut diffs = 0i64;
        if self.tag != other.tag {
            diffs += 1;
        }
        if self.id != other.id {
            diffs += 1;
        }
        if self.cls != other.cls {
            diffs += 1;
        }
        if self.text != other.text {
            diffs += 1;
        }
        diffs += (self.props.len() as i64 - other.props.len() as i64).abs();
        let mp = self.props.len().min(other.props.len());
        for i in 0..mp {
            if self.props[i] != other.props[i] {
                diffs += 1;
            }
        }
        let mc = self.children.len().min(other.children.len());
        for i in 0..mc {
            diffs += self.children[i].diff_count(&other.children[i]);
        }
        diffs += (self.children.len() as i64 - other.children.len() as i64).abs();
        diffs
    }
}

#[derive(Debug, Clone)]
pub struct VmJsonDoc {
    pub valid: bool,
    pub root: Option<JsonVal>,
    pub node_count: usize,
}

#[derive(Debug, Clone)]
pub enum JsonVal {
    Null,
    Bool(bool),
    Int(i64),
    Float(f64),
    Str(String),
    Array(Vec<JsonVal>),
    Object(Vec<(String, JsonVal)>),
}

fn as_i64(v: Option<&Value>) -> i64 {
    match v {
        Some(Value::Int(n)) => *n as i64,
        Some(Value::Bool(b)) => i64::from(*b),
        Some(Value::Char(c)) => *c as i64,
        _ => 0,
    }
}

fn as_str(v: Option<&Value>) -> String {
    match v {
        Some(Value::Str(s)) => s.clone(),
        Some(other) => other.display_str(),
        None => String::new(),
    }
}

fn as_bytes_vec(v: Option<&Value>) -> Vec<u8> {
    match v {
        Some(Value::Bytes(b)) => b.lock().unwrap().clone(),
        Some(Value::Str(s)) => s.as_bytes().to_vec(),
        _ => Vec::new(),
    }
}

fn wrap_obj(obj: StdObj) -> Value {
    Value::StdObj(Arc::new(Mutex::new(obj)))
}

pub fn eval_static(
    full: &str,
    vals: &[Value],
    stdout: &Arc<Mutex<String>>,
) -> Result<Option<Value>, Control> {
    match full {
        // Vec / Bytes extra constructors
        "Vec.zeroed" => {
            let n = as_i64(vals.first()).max(0) as usize;
            return Ok(Some(Value::Vec(Arc::new(Mutex::new(vec![Value::Int(0); n])))));
        }
        "Bytes.with_capacity" => {
            let cap = as_i64(vals.first()).max(0) as usize;
            return Ok(Some(Value::Bytes(Arc::new(Mutex::new(Vec::with_capacity(cap))))));
        }
        "Bytes.zeroed" => {
            let n = as_i64(vals.first()).max(0) as usize;
            return Ok(Some(Value::Bytes(Arc::new(Mutex::new(vec![0u8; n])))));
        }

        // Collection constructors
        "HashMap.new" | "HashMap.with_capacity" | "SecureMap.new" | "SecureMap.with_capacity" => {
            let cap = as_i64(vals.first()).max(0) as usize;
            return Ok(Some(wrap_obj(StdObj::IntMap(HashMap::with_capacity(cap)))));
        }
        "HashSet.new" | "HashSet.with_capacity" => {
            let cap = as_i64(vals.first()).max(0) as usize;
            return Ok(Some(wrap_obj(StdObj::IntSet(HashSet::with_capacity(cap)))));
        }
        "StrMap.new" | "StrMap.with_capacity" => {
            let cap = as_i64(vals.first()).max(0) as usize;
            return Ok(Some(wrap_obj(StdObj::StrMap(HashMap::with_capacity(cap)))));
        }
        "BitSet.new" => {
            let nbits = as_i64(vals.first()).max(0) as usize;
            let nwords = (nbits + 63) / 64;
            return Ok(Some(wrap_obj(StdObj::BitSet {
                words: vec![0u64; nwords],
                nbits,
            })));
        }
        "Deque.new" | "Deque.with_capacity" => {
            let cap = as_i64(vals.first()).max(0) as usize;
            return Ok(Some(wrap_obj(StdObj::Deque(VecDeque::with_capacity(cap)))));
        }
        "BinaryHeap.new" | "BinaryHeap.with_capacity" => {
            let cap = as_i64(vals.first()).max(0) as usize;
            return Ok(Some(wrap_obj(StdObj::Heap(BinaryHeap::with_capacity(cap)))));
        }
        "StringBuilder.new" | "StringBuilder.with_capacity" => {
            let cap = as_i64(vals.first()).max(0) as usize;
            return Ok(Some(wrap_obj(StdObj::StrBuilder(String::with_capacity(cap)))));
        }
        "Html.new" | "Html.with_capacity" => {
            let cap = as_i64(vals.first()).max(0) as usize;
            return Ok(Some(wrap_obj(StdObj::Html(String::with_capacity(cap.max(256))))));
        }
        "JsonDoc.parse" => {
            let s = as_str(vals.first());
            return Ok(Some(wrap_obj(StdObj::JsonDoc(parse_json_doc(&s)))));
        }
        "Rng.seeded" => {
            let mut st = as_i64(vals.first()) as u64;
            let mut s = [0u64; 4];
            for slot in &mut s {
                st = st.wrapping_add(0x9E37_79B9_7F4A_7C15);
                *slot = splitmix64_u64(st.wrapping_sub(0x9E37_79B9_7F4A_7C15));
            }
            return Ok(Some(wrap_obj(StdObj::Rng(s))));
        }
        "AtomicI64.new" => {
            let v = as_i64(vals.first());
            return Ok(Some(wrap_obj(StdObj::Atomic(AtomicI64::new(v)))));
        }

        // Math & Bits
        "math.popcnt" => return Ok(Some(Value::Int((as_i64(vals.first()) as u64).count_ones() as i128))),
        "math.clz" => return Ok(Some(Value::Int((as_i64(vals.first()) as u64).leading_zeros() as i128))),
        "math.ctz" => return Ok(Some(Value::Int((as_i64(vals.first()) as u64).trailing_zeros() as i128))),
        "math.rotl" => {
            let x = as_i64(vals.first()) as u64;
            let k = (as_i64(vals.get(1)) as u32) & 63;
            return Ok(Some(Value::Int(x.rotate_left(k) as i64 as i128)));
        }
        "math.rotr" => {
            let x = as_i64(vals.first()) as u64;
            let k = (as_i64(vals.get(1)) as u32) & 63;
            return Ok(Some(Value::Int(x.rotate_right(k) as i64 as i128)));
        }
        "math.saturating_add" => {
            return Ok(Some(Value::Int(as_i64(vals.first()).saturating_add(as_i64(vals.get(1))) as i128)));
        }
        "math.saturating_sub" => {
            return Ok(Some(Value::Int(as_i64(vals.first()).saturating_sub(as_i64(vals.get(1))) as i128)));
        }
        "bits.zigzag_decode" => {
            let u = as_i64(vals.first()) as u64;
            let d = ((u >> 1) ^ (0u64.wrapping_sub(u & 1))) as i64;
            return Ok(Some(Value::Int(d as i128)));
        }
        "bits.varint_len" => {
            let mut u = as_i64(vals.first()) as u64;
            let mut n = 1i128;
            while u >= 0x80 {
                u >>= 7;
                n += 1;
            }
            return Ok(Some(Value::Int(n)));
        }
        "bits.bswap64" => return Ok(Some(Value::Int((as_i64(vals.first()) as u64).swap_bytes() as i64 as i128))),
        "bits.bswap32" => return Ok(Some(Value::Int((as_i64(vals.first()) as u32).swap_bytes() as i128))),

        // Bytes static module
        "bytes.find_byte" => {
            let bs = as_bytes_vec(vals.first());
            let needle = (as_i64(vals.get(1)) & 0xFF) as u8;
            let from = as_i64(vals.get(2));
            if from < 0 || (from as usize) >= bs.len() {
                return Ok(Some(Value::Int(-1)));
            }
            let pos = bs[from as usize..]
                .iter()
                .position(|&b| b == needle)
                .map(|i| (from as usize + i) as i128)
                .unwrap_or(-1);
            return Ok(Some(Value::Int(pos)));
        }
        "bytes.count_byte" => {
            let bs = as_bytes_vec(vals.first());
            let needle = (as_i64(vals.get(1)) & 0xFF) as u8;
            let c = bs.iter().filter(|&&b| b == needle).count();
            return Ok(Some(Value::Int(c as i128)));
        }
        "bytes.eq" => {
            return Ok(Some(Value::Bool(as_bytes_vec(vals.first()) == as_bytes_vec(vals.get(1)))));
        }
        "bytes.fill" => {
            if let Some(Value::Bytes(b)) = vals.first() {
                let val = (as_i64(vals.get(1)) & 0xFF) as u8;
                b.lock().unwrap().fill(val);
            }
            return Ok(Some(Value::Unit));
        }

        // Text static module
        "text.len" => return Ok(Some(Value::Int(as_str(vals.first()).len() as i128))),
        "text.eq" => return Ok(Some(Value::Bool(as_str(vals.first()) == as_str(vals.get(1))))),
        "text.cmp" => {
            let a = as_str(vals.first());
            let b = as_str(vals.get(1));
            let c = match a.cmp(&b) {
                std::cmp::Ordering::Less => -1,
                std::cmp::Ordering::Equal => 0,
                std::cmp::Ordering::Greater => 1,
            };
            return Ok(Some(Value::Int(c)));
        }
        "text.find" => {
            let hay = as_str(vals.first());
            let ndl = as_str(vals.get(1));
            let pos = hay.find(&ndl).map(|i| i as i128).unwrap_or(-1);
            return Ok(Some(Value::Int(pos)));
        }
        "text.starts_with" => {
            return Ok(Some(Value::Bool(as_str(vals.first()).starts_with(&as_str(vals.get(1))))));
        }
        "text.ends_with" => {
            return Ok(Some(Value::Bool(as_str(vals.first()).ends_with(&as_str(vals.get(1))))));
        }
        "text.count_byte" => {
            let s = as_str(vals.first());
            let ch = (as_i64(vals.get(1)) & 0xFF) as u8;
            return Ok(Some(Value::Int(s.as_bytes().iter().filter(|&&b| b == ch).count() as i128)));
        }
        "text.is_valid_utf8" => return Ok(Some(Value::Bool(true))),
        "text.parse_i64_or" => {
            let s = as_str(vals.first());
            let def = as_i64(vals.get(1));
            let v = s.trim().parse::<i64>().unwrap_or(def);
            return Ok(Some(Value::Int(v as i128)));
        }
        "text.trim" => return Ok(Some(Value::Str(as_str(vals.first()).trim().to_string()))),
        "text.to_ascii_lower" => return Ok(Some(Value::Str(as_str(vals.first()).to_ascii_lowercase()))),
        "text.to_ascii_upper" => return Ok(Some(Value::Str(as_str(vals.first()).to_ascii_uppercase()))),
        "text.from_i64" => return Ok(Some(Value::Str(as_i64(vals.first()).to_string()))),

        // Sort static module
        "sort.i64_asc" | "sort.i64_desc" => {
            if let Some(Value::Vec(v)) = vals.first() {
                let mut g = v.lock().unwrap();
                let mut nums: Vec<i64> = g.iter().map(|x| as_i64(Some(x))).collect();
                nums.sort_unstable();
                if full.ends_with("desc") {
                    nums.reverse();
                }
                for (slot, n) in g.iter_mut().zip(nums) {
                    *slot = Value::Int(n as i128);
                }
            }
            return Ok(Some(Value::Unit));
        }
        "sort.nth_i64" => {
            if let Some(Value::Vec(v)) = vals.first() {
                let mut g = v.lock().unwrap();
                if g.is_empty() {
                    return Ok(Some(Value::Int(0)));
                }
                let k = (as_i64(vals.get(1)).max(0) as usize).min(g.len() - 1);
                let mut nums: Vec<i64> = g.iter().map(|x| as_i64(Some(x))).collect();
                nums.select_nth_unstable(k);
                let res = nums[k];
                for (slot, n) in g.iter_mut().zip(nums) {
                    *slot = Value::Int(n as i128);
                }
                return Ok(Some(Value::Int(res as i128)));
            }
            return Ok(Some(Value::Int(0)));
        }

        // Hash static module
        "hash.wyhash_u64" => {
            let h = wymum(
                (as_i64(vals.first()) as u64) ^ 0xa076_1d64_78bd_642f,
                (as_i64(vals.get(1)) as u64) ^ 0xe703_7ed1_a0b4_28db,
            );
            return Ok(Some(Value::Int(h as i64 as i128)));
        }
        "hash.wyhash_bytes" => {
            let bs = as_bytes_vec(vals.first());
            let seed = as_i64(vals.get(1)) as u64;
            return Ok(Some(Value::Int(wyhash_raw(&bs, seed) as i64 as i128)));
        }
        "hash.wyhash_str" => {
            let s = as_str(vals.first());
            let seed = as_i64(vals.get(1)) as u64;
            return Ok(Some(Value::Int(wyhash_raw(s.as_bytes(), seed) as i64 as i128)));
        }
        "hash.crc32c_bytes" => {
            let bs = as_bytes_vec(vals.first());
            return Ok(Some(Value::Int(crc32c_raw(&bs) as i128)));
        }
        "hash.crc32c_str" => {
            let s = as_str(vals.first());
            return Ok(Some(Value::Int(crc32c_raw(s.as_bytes()) as i128)));
        }
        "hash.siphash13_bytes" => {
            let bs = as_bytes_vec(vals.first());
            let k0 = as_i64(vals.get(1)) as u64;
            let k1 = as_i64(vals.get(2)) as u64;
            return Ok(Some(Value::Int(siphash13_raw(&bs, k0, k1) as i64 as i128)));
        }
        "hash.fnv1a_bytes" => {
            let bs = as_bytes_vec(vals.first());
            let mut h: u64 = 14_695_981_039_346_656_037;
            for b in bs {
                h ^= b as u64;
                h = h.wrapping_mul(1_099_511_628_211);
            }
            return Ok(Some(Value::Int(h as i64 as i128)));
        }

        // Crypto static module
        "crypto.sha256_str" => {
            let s = as_str(vals.first());
            return Ok(Some(Value::Str(hex_encode(&sha256_digest(s.as_bytes())))));
        }
        "crypto.sha256_bytes" => {
            let bs = as_bytes_vec(vals.first());
            return Ok(Some(Value::Str(hex_encode(&sha256_digest(&bs)))));
        }
        "crypto.sha256_raw" => {
            let bs = as_bytes_vec(vals.first());
            return Ok(Some(Value::Bytes(Arc::new(Mutex::new(
                sha256_digest(&bs).to_vec(),
            )))));
        }
        "crypto.hmac_sha256_str" => {
            let key = as_str(vals.first());
            let msg = as_str(vals.get(1));
            return Ok(Some(Value::Str(hex_encode(&hmac_sha256(
                key.as_bytes(),
                msg.as_bytes(),
            )))));
        }
        "crypto.chacha20_xor" => {
            let key = as_bytes_vec(vals.get(1));
            let nonce = as_bytes_vec(vals.get(2));
            let counter = as_i64(vals.get(3)) as u32;
            if let Some(Value::Bytes(b)) = vals.first() {
                chacha20_xor_inplace(&mut b.lock().unwrap(), &key, &nonce, counter)?;
            }
            return Ok(Some(Value::Unit));
        }
        "crypto.ct_eq_bytes" => {
            let a = as_bytes_vec(vals.first());
            let b = as_bytes_vec(vals.get(1));
            let eq = a.len() == b.len() && a.iter().zip(b.iter()).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0;
            return Ok(Some(Value::Bool(eq)));
        }
        "crypto.ct_eq_str" => {
            let a = as_str(vals.first());
            let b = as_str(vals.get(1));
            let ab = a.as_bytes();
            let bb = b.as_bytes();
            let eq = ab.len() == bb.len() && ab.iter().zip(bb.iter()).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0;
            return Ok(Some(Value::Bool(eq)));
        }

        // Enc static module
        "enc.hex_encode_bytes" => return Ok(Some(Value::Str(hex_encode(&as_bytes_vec(vals.first()))))),
        "enc.hex_encode_str" => return Ok(Some(Value::Str(hex_encode(as_str(vals.first()).as_bytes())))),
        "enc.hex_decode" => return Ok(Some(Value::Bytes(Arc::new(Mutex::new(hex_decode(&as_str(vals.first()))))))),
        "enc.base64_encode_bytes" => return Ok(Some(Value::Str(b64_encode(&as_bytes_vec(vals.first()), B64_STD, true)))),
        "enc.base64_encode_str" => return Ok(Some(Value::Str(b64_encode(as_str(vals.first()).as_bytes(), B64_STD, true)))),
        "enc.base64url_encode_bytes" => return Ok(Some(Value::Str(b64_encode(&as_bytes_vec(vals.first()), B64_URL, false)))),
        "enc.base64_decode" => return Ok(Some(Value::Bytes(Arc::new(Mutex::new(b64_decode(&as_str(vals.first()))))))),

        // Json static module
        "json.validate" => {
            let doc = parse_json_doc(&as_str(vals.first()));
            return Ok(Some(Value::Bool(doc.valid)));
        }
        "json.minify" => return Ok(Some(Value::Str(json_minify(&as_str(vals.first()))))),
        "json.stringify_i64_vec" => {
            let mut out = String::from("[");
            if let Some(Value::Vec(v)) = vals.first() {
                for (i, item) in v.lock().unwrap().iter().enumerate() {
                    if i > 0 {
                        out.push(',');
                    }
                    out.push_str(&as_i64(Some(item)).to_string());
                }
            }
            out.push(']');
            return Ok(Some(Value::Str(out)));
        }

        // IO, FS, Time, Rand static modules
        "io.print" => {
            stdout.lock().unwrap().push_str(&as_str(vals.first()));
            return Ok(Some(Value::Unit));
        }
        "io.println" => {
            let mut g = stdout.lock().unwrap();
            g.push_str(&as_str(vals.first()));
            g.push('\n');
            return Ok(Some(Value::Unit));
        }
        "io.eprintln" => {
            eprintln!("{}", as_str(vals.first()));
            return Ok(Some(Value::Unit));
        }
        "io.flush" => return Ok(Some(Value::Unit)),
        "fs.write_text" => {
            let path = as_str(vals.first());
            let content = as_str(vals.get(1));
            return Ok(Some(Value::Bool(std::fs::write(&path, content).is_ok())));
        }
        "fs.write_bytes" => {
            let path = as_str(vals.first());
            let content = as_bytes_vec(vals.get(1));
            return Ok(Some(Value::Bool(std::fs::write(&path, content).is_ok())));
        }
        "fs.exists" => {
            let path = as_str(vals.first());
            return Ok(Some(Value::Bool(std::path::Path::new(&path).exists())));
        }
        "fs.file_size" => {
            let path = as_str(vals.first());
            let sz = std::fs::metadata(&path).map(|m| m.len() as i128).unwrap_or(-1);
            return Ok(Some(Value::Int(sz)));
        }
        "fs.remove" => {
            let path = as_str(vals.first());
            return Ok(Some(Value::Bool(std::fs::remove_file(&path).is_ok())));
        }
        "fs.mkdir_all" => {
            let path = as_str(vals.first());
            return Ok(Some(Value::Bool(std::fs::create_dir_all(&path).is_ok())));
        }
        "fs.copy_file" => {
            let src = as_str(vals.first());
            let dst = as_str(vals.get(1));
            return Ok(Some(Value::Bool(std::fs::copy(&src, &dst).is_ok())));
        }
        "web.escape_html" | "web.escape_attr" => {
            return Ok(Some(Value::Str(vm_escape_html(&as_str(vals.first())))));
        }
        "web.slugify" => {
            return Ok(Some(Value::Str(vm_slugify(&as_str(vals.first())))));
        }
        "web.minify_css" => {
            return Ok(Some(Value::Str(vm_minify_css(&as_str(vals.first())))));
        }
        "web.highlight_grace" => {
            return Ok(Some(Value::Str(vm_highlight_grace(&as_str(vals.first())))));
        }
        "web.markdown_to_html" => {
            return Ok(Some(Value::Str(vm_markdown_to_html(&as_str(vals.first())))));
        }
        "web.document" => {
            let title = as_str(vals.first());
            let desc = as_str(vals.get(1));
            let css = as_str(vals.get(2));
            let body = as_str(vals.get(3));
            let scripts = as_str(vals.get(4));
            let mut out = String::from(
                "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n\
                 <meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\n\
                 <meta name=\"theme-color\" content=\"#f6f3ec\">\n<title>",
            );
            out.push_str(&vm_escape_html(&title));
            out.push_str("</title>\n");
            if !desc.is_empty() {
                out.push_str("<meta name=\"description\" content=\"");
                out.push_str(&vm_escape_html(&desc));
                out.push_str("\">\n<meta property=\"og:title\" content=\"");
                out.push_str(&vm_escape_html(&title));
                out.push_str("\">\n<meta property=\"og:description\" content=\"");
                out.push_str(&vm_escape_html(&desc));
                out.push_str("\">\n<meta property=\"og:type\" content=\"website\">\n<meta name=\"twitter:card\" content=\"summary_large_image\">\n");
            }
            if !css.is_empty() {
                out.push_str("<style>");
                out.push_str(&vm_minify_css(&css));
                out.push_str("</style>\n");
            }
            out.push_str("</head>\n<body>\n");
            out.push_str(&body);
            if !scripts.is_empty() {
                out.push('\n');
                out.push_str(&scripts);
            }
            out.push_str("\n</body>\n</html>\n");
            return Ok(Some(Value::Str(out)));
        }
        "web.island_tag" => {
            let name = as_str(vals.first());
            let wasm_url = as_str(vals.get(1));
            let trig = as_str(vals.get(2));
            let props = as_str(vals.get(3));
            let ssr = as_str(vals.get(4));
            let mut out = String::new();
            vm_push_island(&mut out, &name, &wasm_url, &trig, &props, &ssr);
            return Ok(Some(Value::Str(out)));
        }
        "web.islands_runtime_js" => {
            return Ok(Some(Value::Str(VM_ISLANDS_JS.to_string())));
        }
        "time.now_ns" => {
            let ns = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_nanos() as i64)
                .unwrap_or(0);
            return Ok(Some(Value::Int(ns as i128)));
        }
        "rand.splitmix64" => {
            return Ok(Some(Value::Int(
                splitmix64_u64(as_i64(vals.first()) as u64) as i64 as i128,
            )));
        }
        _ => {}
    }
    Ok(None)
}

pub fn eval_method(recv: &Value, method: &str, vals: &[Value]) -> Result<Option<Value>, Control> {
    // Extra Bytes / Vec / Str methods
    match (recv, method) {
        (Value::Vec(v), "clear") => {
            v.lock().unwrap().clear();
            return Ok(Some(Value::Unit));
        }
        (Value::Bytes(b), "is_empty") => return Ok(Some(Value::Bool(b.lock().unwrap().is_empty()))),
        (Value::Bytes(b), "clear") => {
            b.lock().unwrap().clear();
            return Ok(Some(Value::Unit));
        }
        (Value::Bytes(b), "push") => {
            b.lock().unwrap().push((as_i64(vals.first()) & 0xFF) as u8);
            return Ok(Some(Value::Unit));
        }
        (Value::Bytes(b), "push_u32_le") => {
            b.lock().unwrap().extend_from_slice(&(as_i64(vals.first()) as u32).to_le_bytes());
            return Ok(Some(Value::Unit));
        }
        (Value::Bytes(b), "push_u32_be") => {
            b.lock().unwrap().extend_from_slice(&(as_i64(vals.first()) as u32).to_be_bytes());
            return Ok(Some(Value::Unit));
        }
        (Value::Bytes(b), "push_u64_le") => {
            b.lock().unwrap().extend_from_slice(&(as_i64(vals.first()) as u64).to_le_bytes());
            return Ok(Some(Value::Unit));
        }
        (Value::Bytes(b), "push_u64_be") => {
            b.lock().unwrap().extend_from_slice(&(as_i64(vals.first()) as u64).to_be_bytes());
            return Ok(Some(Value::Unit));
        }
        (Value::Bytes(b), "read_u32_le" | "read_u32_be") => {
            let g = b.lock().unwrap();
            let off = as_i64(vals.first()) as usize;
            if off + 4 > g.len() {
                return Err(Control::Trap("Bytes.read_u32 out of bounds".into()));
            }
            let arr = [g[off], g[off + 1], g[off + 2], g[off + 3]];
            let v = if method.ends_with("le") {
                u32::from_le_bytes(arr)
            } else {
                u32::from_be_bytes(arr)
            };
            return Ok(Some(Value::Int(v as i128)));
        }
        (Value::Bytes(b), "read_u64_le" | "read_u64_be") => {
            let g = b.lock().unwrap();
            let off = as_i64(vals.first()) as usize;
            if off + 8 > g.len() {
                return Err(Control::Trap("Bytes.read_u64 out of bounds".into()));
            }
            let arr: [u8; 8] = g[off..off + 8].try_into().unwrap();
            let v = if method.ends_with("le") {
                u64::from_le_bytes(arr)
            } else {
                u64::from_be_bytes(arr)
            };
            return Ok(Some(Value::Int(v as i64 as i128)));
        }
        (Value::Bytes(b), "find_byte") => {
            let g = b.lock().unwrap();
            let ndl = (as_i64(vals.first()) & 0xFF) as u8;
            let from = as_i64(vals.get(1));
            if from < 0 || (from as usize) >= g.len() {
                return Ok(Some(Value::Int(-1)));
            }
            let p = g[from as usize..]
                .iter()
                .position(|&x| x == ndl)
                .map(|i| (from as usize + i) as i128)
                .unwrap_or(-1);
            return Ok(Some(Value::Int(p)));
        }
        (Value::Bytes(b), "count_byte") => {
            let g = b.lock().unwrap();
            let ndl = (as_i64(vals.first()) & 0xFF) as u8;
            return Ok(Some(Value::Int(g.iter().filter(|&&x| x == ndl).count() as i128)));
        }
        (Value::Bytes(b), "fill") => {
            b.lock().unwrap().fill((as_i64(vals.first()) & 0xFF) as u8);
            return Ok(Some(Value::Unit));
        }
        (Value::Bytes(b), "to_str") => {
            let s = String::from_utf8_lossy(&b.lock().unwrap()).to_string();
            return Ok(Some(Value::Str(s)));
        }
        (Value::Str(s), "ends_with") => {
            return Ok(Some(Value::Bool(s.ends_with(&as_str(vals.first())))));
        }
        _ => {}
    }

    let Value::StdObj(arc) = recv else {
        return Ok(None);
    };
    let mut guard = arc.lock().unwrap();
    let out = match (&mut *guard, method) {
        // HashMap / SecureMap
        (StdObj::IntMap(m), "insert") => {
            m.insert(as_i64(vals.first()), as_i64(vals.get(1)));
            Value::Unit
        }
        (StdObj::IntMap(m), "get_or") => {
            let k = as_i64(vals.first());
            let def = as_i64(vals.get(1));
            Value::Int(*m.get(&k).unwrap_or(&def) as i128)
        }
        (StdObj::IntMap(m), "contains") => Value::Bool(m.contains_key(&as_i64(vals.first()))),
        (StdObj::IntMap(m), "remove") => Value::Bool(m.remove(&as_i64(vals.first())).is_some()),
        (StdObj::IntMap(m), "len") => Value::Int(m.len() as i128),
        (StdObj::IntMap(m), "is_empty") => Value::Bool(m.is_empty()),
        (StdObj::IntMap(m), "clear") => {
            m.clear();
            Value::Unit
        }
        (StdObj::IntMap(m), "sum_values") => {
            let s: i64 = m.values().copied().fold(0i64, i64::wrapping_add);
            Value::Int(s as i128)
        }
        // HashSet
        (StdObj::IntSet(s), "insert") => Value::Bool(s.insert(as_i64(vals.first()))),
        (StdObj::IntSet(s), "contains") => Value::Bool(s.contains(&as_i64(vals.first()))),
        (StdObj::IntSet(s), "remove") => Value::Bool(s.remove(&as_i64(vals.first()))),
        (StdObj::IntSet(s), "len") => Value::Int(s.len() as i128),
        (StdObj::IntSet(s), "clear") => {
            s.clear();
            Value::Unit
        }
        // StrMap
        (StdObj::StrMap(m), "insert") => {
            m.insert(as_str(vals.first()), as_i64(vals.get(1)));
            Value::Unit
        }
        (StdObj::StrMap(m), "get_or") => {
            let k = as_str(vals.first());
            let def = as_i64(vals.get(1));
            Value::Int(*m.get(&k).unwrap_or(&def) as i128)
        }
        (StdObj::StrMap(m), "contains") => Value::Bool(m.contains_key(&as_str(vals.first()))),
        (StdObj::StrMap(m), "remove") => Value::Bool(m.remove(&as_str(vals.first())).is_some()),
        (StdObj::StrMap(m), "len") => Value::Int(m.len() as i128),
        (StdObj::StrMap(m), "clear") => {
            m.clear();
            Value::Unit
        }
        // BitSet
        (StdObj::BitSet { words, nbits }, "set") => {
            let i = as_i64(vals.first()) as usize;
            if i >= *nbits {
                return Err(Control::Trap("BitSet.set out of bounds".into()));
            }
            words[i >> 6] |= 1u64 << (i & 63);
            Value::Unit
        }
        (StdObj::BitSet { words, nbits }, "clear") => {
            let i = as_i64(vals.first()) as usize;
            if i >= *nbits {
                return Err(Control::Trap("BitSet.clear out of bounds".into()));
            }
            words[i >> 6] &= !(1u64 << (i & 63));
            Value::Unit
        }
        (StdObj::BitSet { words, nbits }, "test") => {
            let i = as_i64(vals.first()) as usize;
            if i >= *nbits {
                return Err(Control::Trap("BitSet.test out of bounds".into()));
            }
            Value::Bool(((words[i >> 6] >> (i & 63)) & 1) != 0)
        }
        (StdObj::BitSet { words, nbits }, "toggle") => {
            let i = as_i64(vals.first()) as usize;
            if i >= *nbits {
                return Err(Control::Trap("BitSet.toggle out of bounds".into()));
            }
            words[i >> 6] ^= 1u64 << (i & 63);
            Value::Unit
        }
        (StdObj::BitSet { words, .. }, "count") => {
            let c: u32 = words.iter().map(|w| w.count_ones()).sum();
            Value::Int(c as i128)
        }
        (StdObj::BitSet { words, nbits }, "next_set") => {
            let from = as_i64(vals.first()).max(0) as usize;
            let mut ans = -1i128;
            if from < *nbits {
                let mut w = from >> 6;
                let mut word = words[w] & (!0u64 << (from & 63));
                loop {
                    if word != 0 {
                        let idx = (w << 6) + word.trailing_zeros() as usize;
                        if idx < *nbits {
                            ans = idx as i128;
                        }
                        break;
                    }
                    w += 1;
                    if w >= words.len() {
                        break;
                    }
                    word = words[w];
                }
            }
            Value::Int(ans)
        }
        (StdObj::BitSet { words, .. }, "clear_all") => {
            words.fill(0);
            Value::Unit
        }
        (StdObj::BitSet { words, .. }, "union_with" | "intersect_with") => {
            let is_union = method == "union_with";
            let other_words = if let Some(Value::StdObj(o)) = vals.first() {
                if let StdObj::BitSet { words: ow, .. } = &*o.lock().unwrap() {
                    ow.clone()
                } else {
                    Vec::new()
                }
            } else {
                Vec::new()
            };
            let nw = words.len().min(other_words.len());
            if is_union {
                for i in 0..nw {
                    words[i] |= other_words[i];
                }
            } else {
                for i in 0..nw {
                    words[i] &= other_words[i];
                }
                for w in &mut words[nw..] {
                    *w = 0;
                }
            }
            Value::Unit
        }
        // Deque
        (StdObj::Deque(d), "push_back") => {
            d.push_back(as_i64(vals.first()));
            Value::Unit
        }
        (StdObj::Deque(d), "push_front") => {
            d.push_front(as_i64(vals.first()));
            Value::Unit
        }
        (StdObj::Deque(d), "pop_back") => Value::Int(d.pop_back().unwrap_or(0) as i128),
        (StdObj::Deque(d), "pop_front") => Value::Int(d.pop_front().unwrap_or(0) as i128),
        (StdObj::Deque(d), "peek_front") => Value::Int(d.front().copied().unwrap_or(0) as i128),
        (StdObj::Deque(d), "peek_back") => Value::Int(d.back().copied().unwrap_or(0) as i128),
        (StdObj::Deque(d), "len") => Value::Int(d.len() as i128),
        (StdObj::Deque(d), "clear") => {
            d.clear();
            Value::Unit
        }
        // BinaryHeap
        (StdObj::Heap(h), "push") => {
            h.push(as_i64(vals.first()));
            Value::Unit
        }
        (StdObj::Heap(h), "pop") => Value::Int(h.pop().unwrap_or(0) as i128),
        (StdObj::Heap(h), "peek") => Value::Int(h.peek().copied().unwrap_or(0) as i128),
        (StdObj::Heap(h), "len") => Value::Int(h.len() as i128),
        (StdObj::Heap(h), "clear") => {
            h.clear();
            Value::Unit
        }
        // StringBuilder
        (StdObj::StrBuilder(sb), "push_str") => {
            sb.push_str(&as_str(vals.first()));
            Value::Unit
        }
        (StdObj::StrBuilder(sb), "push_byte") => {
            sb.push((as_i64(vals.first()) & 0xFF) as u8 as char);
            Value::Unit
        }
        (StdObj::StrBuilder(sb), "push_i64") => {
            sb.push_str(&as_i64(vals.first()).to_string());
            Value::Unit
        }
        (StdObj::StrBuilder(sb), "len") => Value::Int(sb.len() as i128),
        (StdObj::StrBuilder(sb), "clear") => {
            sb.clear();
            Value::Unit
        }
        (StdObj::StrBuilder(sb), "finish") => Value::Str(sb.clone()),
        // Html builder
        (StdObj::Html(h), "raw") => {
            h.push_str(&as_str(vals.first()));
            Value::Unit
        }
        (StdObj::Html(h), "text") => {
            h.push_str(&vm_escape_html(&as_str(vals.first())));
            Value::Unit
        }
        (StdObj::Html(h), "i64") => {
            h.push_str(&as_i64(vals.first()).to_string());
            Value::Unit
        }
        (StdObj::Html(h), "open") => {
            let tag = as_str(vals.first());
            let cls = as_str(vals.get(1));
            h.push('<');
            h.push_str(&tag);
            if !cls.is_empty() {
                h.push_str(" class=\"");
                h.push_str(&vm_escape_html(&cls));
                h.push('"');
            }
            h.push('>');
            Value::Unit
        }
        (StdObj::Html(h), "open_id") => {
            let tag = as_str(vals.first());
            let id = as_str(vals.get(1));
            let cls = as_str(vals.get(2));
            h.push('<');
            h.push_str(&tag);
            if !id.is_empty() {
                h.push_str(" id=\"");
                h.push_str(&vm_escape_html(&id));
                h.push('"');
            }
            if !cls.is_empty() {
                h.push_str(" class=\"");
                h.push_str(&vm_escape_html(&cls));
                h.push('"');
            }
            h.push('>');
            Value::Unit
        }
        (StdObj::Html(h), "open_attrs") => {
            let tag = as_str(vals.first());
            let attrs = as_str(vals.get(1));
            h.push('<');
            h.push_str(&tag);
            if !attrs.is_empty() {
                h.push(' ');
                h.push_str(&attrs);
            }
            h.push('>');
            Value::Unit
        }
        (StdObj::Html(h), "close") => {
            h.push_str("</");
            h.push_str(&as_str(vals.first()));
            h.push('>');
            Value::Unit
        }
        (StdObj::Html(h), "elem") => {
            let tag = as_str(vals.first());
            let cls = as_str(vals.get(1));
            let txt = as_str(vals.get(2));
            h.push('<');
            h.push_str(&tag);
            if !cls.is_empty() {
                h.push_str(" class=\"");
                h.push_str(&vm_escape_html(&cls));
                h.push('"');
            }
            h.push('>');
            h.push_str(&vm_escape_html(&txt));
            h.push_str("</");
            h.push_str(&tag);
            h.push('>');
            Value::Unit
        }
        (StdObj::Html(h), "link") => {
            let cls = as_str(vals.first());
            let href = as_str(vals.get(1));
            let txt = as_str(vals.get(2));
            h.push_str("<a");
            if !cls.is_empty() {
                h.push_str(" class=\"");
                h.push_str(&vm_escape_html(&cls));
                h.push('"');
            }
            h.push_str(" href=\"");
            h.push_str(&vm_escape_html(&href));
            h.push_str("\">");
            h.push_str(&vm_escape_html(&txt));
            h.push_str("</a>");
            Value::Unit
        }
        (StdObj::Html(h), "code_grace") => {
            h.push_str("<pre class=\"gr-code\"><code>");
            h.push_str(&vm_highlight_grace(&as_str(vals.first())));
            h.push_str("</code></pre>");
            Value::Unit
        }
        (StdObj::Html(h), "island") => {
            vm_push_island(
                h,
                &as_str(vals.first()),
                &as_str(vals.get(1)),
                &as_str(vals.get(2)),
                &as_str(vals.get(3)),
                &as_str(vals.get(4)),
            );
            Value::Unit
        }
        (StdObj::Html(h), "len") => Value::Int(h.len() as i128),
        (StdObj::Html(h), "clear") => {
            h.clear();
            Value::Unit
        }
        (StdObj::Html(h), "finish") => Value::Str(h.clone()),
        // UiNode (declarative native UI widget tree)
        (StdObj::UiNode(u), "tag") => Value::Str(u.tag.clone()),
        (StdObj::UiNode(u), "id") => Value::Str(u.id.clone()),
        (StdObj::UiNode(u), "class") => Value::Str(u.cls.clone()),
        (StdObj::UiNode(u), "text") => {
            let mut s = String::new();
            u.collect_text(&mut s);
            Value::Str(s)
        }
        (StdObj::UiNode(u), "prop") => Value::Str(u.prop(&as_str(vals.first()))),
        (StdObj::UiNode(u), "has_prop") => Value::Bool(u.has_prop(&as_str(vals.first()))),
        (StdObj::UiNode(u), "child_count") => Value::Int(u.children.len() as i128),
        (StdObj::UiNode(u), "child") => {
            let idx = as_i64(vals.first());
            let node = if idx >= 0 && (idx as usize) < u.children.len() {
                u.children[idx as usize].clone()
            } else {
                VmUiNode::fragment()
            };
            wrap_obj(StdObj::UiNode(node))
        }
        (StdObj::UiNode(u), "find_id") => {
            let found = u
                .find_id(&as_str(vals.first()))
                .cloned()
                .unwrap_or_else(VmUiNode::fragment);
            wrap_obj(StdObj::UiNode(found))
        }
        (StdObj::UiNode(u), "to_json") => Value::Str(u.to_json()),
        (StdObj::UiNode(u), "to_html") => Value::Str(u.to_html()),
        (StdObj::UiNode(u), "diff_count") => {
            if let Some(Value::StdObj(other_arc)) = vals.first() {
                if let Ok(other_guard) = other_arc.lock() {
                    if let StdObj::UiNode(other) = &*other_guard {
                        return Ok(Some(Value::Int(u.diff_count(other) as i128)));
                    }
                }
            }
            Value::Int(1)
        }
        // JsonDoc
        (StdObj::JsonDoc(doc), "is_valid") => Value::Bool(doc.valid),
        (StdObj::JsonDoc(doc), "root_kind") => {
            let k = match doc.root {
                Some(JsonVal::Null) => 0,
                Some(JsonVal::Bool(_)) => 1,
                Some(JsonVal::Int(_)) => 2,
                Some(JsonVal::Float(_)) => 3,
                Some(JsonVal::Str(_)) => 4,
                Some(JsonVal::Array(_)) => 5,
                Some(JsonVal::Object(_)) => 6,
                None => -1,
            };
            Value::Int(k)
        }
        (StdObj::JsonDoc(doc), "len") => {
            let n = match &doc.root {
                Some(JsonVal::Array(a)) => a.len(),
                Some(JsonVal::Object(o)) => o.len(),
                _ => 0,
            };
            Value::Int(n as i128)
        }
        (StdObj::JsonDoc(doc), "count_nodes") => Value::Int(if doc.valid { doc.node_count as i128 } else { 0 }),
        (StdObj::JsonDoc(doc), "get_i64") => {
            let key = as_str(vals.first());
            let mut ans = 0i64;
            if let Some(JsonVal::Object(entries)) = &doc.root {
                if let Some((_, v)) = entries.iter().find(|(k, _)| k == &key) {
                    ans = match v {
                        JsonVal::Int(n) => *n,
                        JsonVal::Bool(b) => i64::from(*b),
                        JsonVal::Float(f) => *f as i64,
                        _ => 0,
                    };
                }
            }
            Value::Int(ans as i128)
        }
        (StdObj::JsonDoc(doc), "get_bool") => {
            let key = as_str(vals.first());
            let mut ans = false;
            if let Some(JsonVal::Object(entries)) = &doc.root {
                if let Some((_, JsonVal::Bool(b))) = entries.iter().find(|(k, _)| k == &key) {
                    ans = *b;
                }
            }
            Value::Bool(ans)
        }
        (StdObj::JsonDoc(doc), "get_str") => {
            let key = as_str(vals.first());
            let mut ans = String::new();
            if let Some(JsonVal::Object(entries)) = &doc.root {
                if let Some((_, JsonVal::Str(s))) = entries.iter().find(|(k, _)| k == &key) {
                    ans = s.clone();
                }
            }
            Value::Str(ans)
        }
        (StdObj::JsonDoc(doc), "at_i64") => {
            let idx = as_i64(vals.first());
            let mut ans = 0i64;
            if idx >= 0 {
                if let Some(JsonVal::Array(items)) = &doc.root {
                    if let Some(v) = items.get(idx as usize) {
                        ans = match v {
                            JsonVal::Int(n) => *n,
                            JsonVal::Bool(b) => i64::from(*b),
                            JsonVal::Float(f) => *f as i64,
                            _ => 0,
                        };
                    }
                }
            }
            Value::Int(ans as i128)
        }
        (StdObj::JsonDoc(doc), "at_str") => {
            let idx = as_i64(vals.first());
            let mut ans = String::new();
            if idx >= 0 {
                if let Some(JsonVal::Array(items)) = &doc.root {
                    if let Some(JsonVal::Str(s)) = items.get(idx as usize) {
                        ans = s.clone();
                    }
                }
            }
            Value::Str(ans)
        }
        // Xoshiro256++ Rng
        (StdObj::Rng(s), "next_i64") => Value::Int(xoshiro_next(s) as i64 as i128),
        (StdObj::Rng(s), "range") => {
            let lo = as_i64(vals.first());
            let hi = as_i64(vals.get(1));
            if hi <= lo {
                Value::Int(lo as i128)
            } else {
                let span = (hi - lo) as u64;
                let mut m = (xoshiro_next(s) as u128) * (span as u128);
                let mut l = m as u64;
                if l < span {
                    let t = (0u64.wrapping_sub(span)) % span;
                    while l < t {
                        m = (xoshiro_next(s) as u128) * (span as u128);
                        l = m as u64;
                    }
                }
                Value::Int((lo + (m >> 64) as i64) as i128)
            }
        }
        (StdObj::Rng(s), "fill_bytes") => {
            if let Some(Value::Bytes(b)) = vals.first() {
                let mut g = b.lock().unwrap();
                let mut i = 0;
                while i + 8 <= g.len() {
                    let v = xoshiro_next(s).to_le_bytes();
                    g[i..i + 8].copy_from_slice(&v);
                    i += 8;
                }
                if i < g.len() {
                    let v = xoshiro_next(s).to_le_bytes();
                    let rem = g.len() - i;
                    g[i..].copy_from_slice(&v[..rem]);
                }
            }
            Value::Unit
        }
        // AtomicI64
        (StdObj::Atomic(a), "load") => Value::Int(a.load(Ordering::Acquire) as i128),
        (StdObj::Atomic(a), "store") => {
            a.store(as_i64(vals.first()), Ordering::Release);
            Value::Unit
        }
        (StdObj::Atomic(a), "fetch_add") => {
            Value::Int(a.fetch_add(as_i64(vals.first()), Ordering::AcqRel) as i128)
        }
        (StdObj::Atomic(a), "fetch_sub") => {
            Value::Int(a.fetch_sub(as_i64(vals.first()), Ordering::AcqRel) as i128)
        }
        (StdObj::Atomic(a), "cas") => {
            let exp = as_i64(vals.first());
            let des = as_i64(vals.get(1));
            Value::Bool(
                a.compare_exchange(exp, des, Ordering::AcqRel, Ordering::Acquire)
                    .is_ok(),
            )
        }
        _ => return Ok(None),
    };
    Ok(Some(out))
}

// ---------- Pure-Rust Bit-Exact Algorithms Matching Native C/SIMD Kernels ----------

fn splitmix64_u64(x: u64) -> u64 {
    let mut z = x.wrapping_add(0x9E37_79B9_7F4A_7C15);
    z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
    z ^ (z >> 31)
}

fn xoshiro_next(s: &mut [u64; 4]) -> u64 {
    let res = s[0].wrapping_add(s[3]).rotate_left(23).wrapping_add(s[0]);
    let t = s[1] << 17;
    s[2] ^= s[0];
    s[3] ^= s[1];
    s[1] ^= s[2];
    s[0] ^= s[3];
    s[2] ^= t;
    s[3] = s[3].rotate_left(45);
    res
}

fn wymum(a: u64, b: u64) -> u64 {
    let r = (a as u128) * (b as u128);
    (r as u64) ^ ((r >> 64) as u64)
}

fn read8_le(p: &[u8]) -> u64 {
    u64::from_le_bytes(p[..8].try_into().unwrap())
}

fn read4_le(p: &[u8]) -> u64 {
    u32::from_le_bytes(p[..4].try_into().unwrap()) as u64
}

fn wyhash_raw(p: &[u8], mut seed: u64) -> u64 {
    const S0: u64 = 0xa076_1d64_78bd_642f;
    const S1: u64 = 0xe703_7ed1_a0b4_28db;
    const S2: u64 = 0x8ebc_6af0_9c88_c6e3;
    const S3: u64 = 0x5899_65cc_7537_4cc3;
    let len = p.len();
    seed ^= wymum(seed ^ S0, S1);
    let (a, b);
    if len <= 16 {
        if len >= 4 {
            a = (read4_le(p) << 32) | read4_le(&p[(len >> 3) << 2..]);
            b = (read4_le(&p[len - 4..]) << 32) | read4_le(&p[len - 4 - ((len >> 3) << 2)..]);
        } else if len > 0 {
            a = ((p[0] as u64) << 16) | ((p[len >> 1] as u64) << 8) | (p[len - 1] as u64);
            b = 0;
        } else {
            a = 0;
            b = 0;
        }
    } else {
        let mut idx = 0usize;
        let mut i = len;
        if i > 48 {
            let mut see1 = seed;
            let mut see2 = seed;
            while i > 48 {
                seed = wymum(read8_le(&p[idx..]) ^ S1, read8_le(&p[idx + 8..]) ^ seed);
                see1 = wymum(read8_le(&p[idx + 16..]) ^ S2, read8_le(&p[idx + 24..]) ^ see1);
                see2 = wymum(read8_le(&p[idx + 32..]) ^ S3, read8_le(&p[idx + 40..]) ^ see2);
                idx += 48;
                i -= 48;
            }
            seed ^= see1 ^ see2;
        }
        while i > 16 {
            seed = wymum(read8_le(&p[idx..]) ^ S1, read8_le(&p[idx + 8..]) ^ seed);
            idx += 16;
            i -= 16;
        }
        a = read8_le(&p[idx + i - 16..]);
        b = read8_le(&p[idx + i - 8..]);
    }
    wymum(S1 ^ (len as u64), wymum(a ^ S1, b ^ seed))
}

fn crc32c_raw(data: &[u8]) -> u32 {
    let mut crc = 0xFFFF_FFFFu32;
    for &byte in data {
        crc ^= byte as u32;
        for _ in 0..8 {
            let mask = 0u32.wrapping_sub(crc & 1);
            crc = (crc >> 1) ^ (0x82F6_3B78 & mask);
        }
    }
    crc ^ 0xFFFF_FFFF
}

fn sip_round(v0: &mut u64, v1: &mut u64, v2: &mut u64, v3: &mut u64) {
    *v0 = v0.wrapping_add(*v1);
    *v1 = v1.rotate_left(13) ^ *v0;
    *v0 = v0.rotate_left(32);
    *v2 = v2.wrapping_add(*v3);
    *v3 = v3.rotate_left(16) ^ *v2;
    *v0 = v0.wrapping_add(*v3);
    *v3 = v3.rotate_left(21) ^ *v0;
    *v2 = v2.wrapping_add(*v1);
    *v1 = v1.rotate_left(17) ^ *v2;
    *v2 = v2.rotate_left(32);
}

fn siphash13_raw(data: &[u8], k0: u64, k1: u64) -> u64 {
    let mut v0 = 0x736f_6d65_7073_6575u64 ^ k0;
    let mut v1 = 0x646f_7261_6e64_6f6du64 ^ k1;
    let mut v2 = 0x6c79_6765_6e65_7261u64 ^ k0;
    let mut v3 = 0x7465_6462_7974_6573u64 ^ k1;
    let mut i = 0;
    while i + 8 <= data.len() {
        let m = read8_le(&data[i..]);
        v3 ^= m;
        sip_round(&mut v0, &mut v1, &mut v2, &mut v3);
        v0 ^= m;
        i += 8;
    }
    let mut b = (data.len() as u64) << 56;
    for (shift, &byte) in data[i..].iter().enumerate() {
        b |= (byte as u64) << (shift * 8);
    }
    v3 ^= b;
    sip_round(&mut v0, &mut v1, &mut v2, &mut v3);
    v0 ^= b;
    v2 ^= 0xff;
    sip_round(&mut v0, &mut v1, &mut v2, &mut v3);
    sip_round(&mut v0, &mut v1, &mut v2, &mut v3);
    sip_round(&mut v0, &mut v1, &mut v2, &mut v3);
    v0 ^ v1 ^ v2 ^ v3
}

const SHA256_K: [u32; 64] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

fn sha256_digest(data: &[u8]) -> [u8; 32] {
    let mut state: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ];
    let mut padded = data.to_vec();
    let bitlen = (data.len() as u64) * 8;
    padded.push(0x80);
    while (padded.len() % 64) != 56 {
        padded.push(0);
    }
    padded.extend_from_slice(&bitlen.to_be_bytes());
    for chunk in padded.chunks_exact(64) {
        let mut w = [0u32; 64];
        for i in 0..16 {
            w[i] = u32::from_be_bytes(chunk[i * 4..i * 4 + 4].try_into().unwrap());
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16].wrapping_add(s0).wrapping_add(w[i - 7]).wrapping_add(s1);
        }
        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut h] = state;
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let t1 = h.wrapping_add(s1).wrapping_add(ch).wrapping_add(SHA256_K[i]).wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let t2 = s0.wrapping_add(maj);
            h = g;
            g = f;
            f = e;
            e = d.wrapping_add(t1);
            d = c;
            c = b;
            b = a;
            a = t1.wrapping_add(t2);
        }
        state[0] = state[0].wrapping_add(a);
        state[1] = state[1].wrapping_add(b);
        state[2] = state[2].wrapping_add(c);
        state[3] = state[3].wrapping_add(d);
        state[4] = state[4].wrapping_add(e);
        state[5] = state[5].wrapping_add(f);
        state[6] = state[6].wrapping_add(g);
        state[7] = state[7].wrapping_add(h);
    }
    let mut out = [0u8; 32];
    for (i, w) in state.iter().enumerate() {
        out[i * 4..i * 4 + 4].copy_from_slice(&w.to_be_bytes());
    }
    out
}

fn hmac_sha256(key: &[u8], msg: &[u8]) -> [u8; 32] {
    let mut kblk = [0u8; 64];
    if key.len() > 64 {
        kblk[..32].copy_from_slice(&sha256_digest(key));
    } else {
        kblk[..key.len()].copy_from_slice(key);
    }
    let mut inner = Vec::with_capacity(64 + msg.len());
    for &b in &kblk {
        inner.push(b ^ 0x36);
    }
    inner.extend_from_slice(msg);
    let ih = sha256_digest(&inner);
    let mut outer = [0u8; 96];
    for i in 0..64 {
        outer[i] = kblk[i] ^ 0x5c;
    }
    outer[64..].copy_from_slice(&ih);
    sha256_digest(&outer)
}

fn chacha20_xor_inplace(data: &mut [u8], key: &[u8], nonce: &[u8], counter: u32) -> Result<(), Control> {
    if key.len() < 32 || nonce.len() < 12 {
        return Err(Control::Trap("ChaCha20 requires 32-byte key and 12-byte nonce".into()));
    }
    let mut init = [0u32; 16];
    init[0] = 0x6170_7865;
    init[1] = 0x3320_646e;
    init[2] = 0x7962_2d32;
    init[3] = 0x6b20_6574;
    for i in 0..8 {
        init[4 + i] = u32::from_le_bytes(key[i * 4..i * 4 + 4].try_into().unwrap());
    }
    init[12] = counter;
    for i in 0..3 {
        init[13 + i] = u32::from_le_bytes(nonce[i * 4..i * 4 + 4].try_into().unwrap());
    }
    let qr = |x: &mut [u32; 16], a: usize, b: usize, c: usize, d: usize| {
        x[a] = x[a].wrapping_add(x[b]); x[d] = (x[d] ^ x[a]).rotate_left(16);
        x[c] = x[c].wrapping_add(x[d]); x[b] = (x[b] ^ x[c]).rotate_left(12);
        x[a] = x[a].wrapping_add(x[b]); x[d] = (x[d] ^ x[a]).rotate_left(8);
        x[c] = x[c].wrapping_add(x[d]); x[b] = (x[b] ^ x[c]).rotate_left(7);
    };
    for chunk in data.chunks_mut(64) {
        let mut x = init;
        for _ in 0..10 {
            qr(&mut x, 0, 4, 8, 12); qr(&mut x, 1, 5, 9, 13);
            qr(&mut x, 2, 6, 10, 14); qr(&mut x, 3, 7, 11, 15);
            qr(&mut x, 0, 5, 10, 15); qr(&mut x, 1, 6, 11, 12);
            qr(&mut x, 2, 7, 8, 13); qr(&mut x, 3, 4, 9, 14);
        }
        let mut ks = [0u8; 64];
        for i in 0..16 {
            let w = x[i].wrapping_add(init[i]).to_le_bytes();
            ks[i * 4..i * 4 + 4].copy_from_slice(&w);
        }
        init[12] = init[12].wrapping_add(1);
        for (b, &k) in chunk.iter_mut().zip(ks.iter()) {
            *b ^= k;
        }
    }
    Ok(())
}

fn hex_encode(data: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(data.len() * 2);
    for &b in data {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

fn hex_decode(s: &str) -> Vec<u8> {
    let bytes = s.as_bytes();
    if bytes.len() % 2 != 0 {
        return Vec::new();
    }
    let nib = |c: u8| -> Option<u8> {
        match c {
            b'0'..=b'9' => Some(c - b'0'),
            b'a'..=b'f' => Some(c - b'a' + 10),
            b'A'..=b'F' => Some(c - b'A' + 10),
            _ => None,
        }
    };
    let mut out = Vec::with_capacity(bytes.len() / 2);
    for pair in bytes.chunks_exact(2) {
        let (Some(hi), Some(lo)) = (nib(pair[0]), nib(pair[1])) else {
            return Vec::new();
        };
        out.push((hi << 4) | lo);
    }
    out
}

const B64_STD: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
const B64_URL: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

fn b64_encode(data: &[u8], tbl: &[u8; 64], pad: bool) -> String {
    let mut out = String::with_capacity(((data.len() + 2) / 3) * 4);
    let mut i = 0;
    while i + 3 <= data.len() {
        let v = ((data[i] as u32) << 16) | ((data[i + 1] as u32) << 8) | (data[i + 2] as u32);
        out.push(tbl[((v >> 18) & 63) as usize] as char);
        out.push(tbl[((v >> 12) & 63) as usize] as char);
        out.push(tbl[((v >> 6) & 63) as usize] as char);
        out.push(tbl[(v & 63) as usize] as char);
        i += 3;
    }
    let rem = data.len() - i;
    if rem == 1 {
        let v = (data[i] as u32) << 16;
        out.push(tbl[((v >> 18) & 63) as usize] as char);
        out.push(tbl[((v >> 12) & 63) as usize] as char);
        if pad {
            out.push('=');
            out.push('=');
        }
    } else if rem == 2 {
        let v = ((data[i] as u32) << 16) | ((data[i + 1] as u32) << 8);
        out.push(tbl[((v >> 18) & 63) as usize] as char);
        out.push(tbl[((v >> 12) & 63) as usize] as char);
        out.push(tbl[((v >> 6) & 63) as usize] as char);
        if pad {
            out.push('=');
        }
    }
    out
}

fn b64_decode(s: &str) -> Vec<u8> {
    let val = |c: u8| -> i8 {
        match c {
            b'A'..=b'Z' => (c - b'A') as i8,
            b'a'..=b'z' => (c - b'a' + 26) as i8,
            b'0'..=b'9' => (c - b'0' + 52) as i8,
            b'+' | b'-' => 62,
            b'/' | b'_' => 63,
            b'=' => -2,
            _ => -1,
        }
    };
    let mut out = Vec::with_capacity((s.len() / 4) * 3);
    let mut acc = 0u32;
    let mut bits = 0u32;
    for &b in s.as_bytes() {
        let v = val(b);
        if v == -2 {
            break;
        }
        if v < 0 {
            return Vec::new();
        }
        acc = (acc << 6) | (v as u32);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push(((acc >> bits) & 0xff) as u8);
        }
    }
    out
}

fn json_minify(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut in_str = false;
    let mut esc = false;
    for ch in s.chars() {
        if in_str {
            out.push(ch);
            if esc {
                esc = false;
            } else if ch == '\\' {
                esc = true;
            } else if ch == '"' {
                in_str = false;
            }
        } else {
            if matches!(ch, ' ' | '\t' | '\n' | '\r') {
                continue;
            }
            if ch == '"' {
                in_str = true;
            }
            out.push(ch);
        }
    }
    out
}

fn parse_json_doc(s: &str) -> VmJsonDoc {
    let b = s.as_bytes();
    let mut p = 0usize;
    let mut nodes = 0usize;
    let skip_ws = |p: &mut usize| {
        while *p < b.len() && matches!(b[*p], b' ' | b'\t' | b'\n' | b'\r') {
            *p += 1;
        }
    };
    fn parse_str(b: &[u8], p: &mut usize) -> Option<String> {
        if *p >= b.len() || b[*p] != b'"' {
            return None;
        }
        *p += 1;
        let start = *p;
        while *p < b.len() {
            let c = b[*p];
            if c == b'"' {
                let s = std::str::from_utf8(&b[start..*p]).ok()?.to_string();
                *p += 1;
                return Some(s);
            }
            if c == b'\\' {
                *p += 1;
                if *p >= b.len() {
                    return None;
                }
                match b[*p] {
                    b'"' | b'\\' | b'/' | b'b' | b'f' | b'n' | b'r' | b't' => *p += 1,
                    b'u' => {
                        if *p + 5 > b.len() {
                            return None;
                        }
                        if !b[*p + 1..*p + 5].iter().all(|c| c.is_ascii_hexdigit()) {
                            return None;
                        }
                        *p += 5;
                    }
                    _ => return None,
                }
                continue;
            }
            if c < 0x20 {
                return None;
            }
            *p += 1;
        }
        None
    }
    fn parse_val(b: &[u8], p: &mut usize, nodes: &mut usize, depth: usize) -> Option<JsonVal> {
        if depth > 256 {
            return None;
        }
        while *p < b.len() && matches!(b[*p], b' ' | b'\t' | b'\n' | b'\r') {
            *p += 1;
        }
        if *p >= b.len() {
            return None;
        }
        match b[*p] {
            b'{' => {
                *nodes += 1;
                *p += 1;
                while *p < b.len() && matches!(b[*p], b' ' | b'\t' | b'\n' | b'\r') {
                    *p += 1;
                }
                let mut entries = Vec::new();
                if *p < b.len() && b[*p] == b'}' {
                    *p += 1;
                    return Some(JsonVal::Object(entries));
                }
                loop {
                    while *p < b.len() && matches!(b[*p], b' ' | b'\t' | b'\n' | b'\r') {
                        *p += 1;
                    }
                    let k = parse_str(b, p)?;
                    *nodes += 1;
                    while *p < b.len() && matches!(b[*p], b' ' | b'\t' | b'\n' | b'\r') {
                        *p += 1;
                    }
                    if *p >= b.len() || b[*p] != b':' {
                        return None;
                    }
                    *p += 1;
                    let v = parse_val(b, p, nodes, depth + 1)?;
                    entries.push((k, v));
                    while *p < b.len() && matches!(b[*p], b' ' | b'\t' | b'\n' | b'\r') {
                        *p += 1;
                    }
                    if *p < b.len() && b[*p] == b',' {
                        *p += 1;
                        continue;
                    }
                    if *p < b.len() && b[*p] == b'}' {
                        *p += 1;
                        return Some(JsonVal::Object(entries));
                    }
                    return None;
                }
            }
            b'[' => {
                *nodes += 1;
                *p += 1;
                while *p < b.len() && matches!(b[*p], b' ' | b'\t' | b'\n' | b'\r') {
                    *p += 1;
                }
                let mut items = Vec::new();
                if *p < b.len() && b[*p] == b']' {
                    *p += 1;
                    return Some(JsonVal::Array(items));
                }
                loop {
                    items.push(parse_val(b, p, nodes, depth + 1)?);
                    while *p < b.len() && matches!(b[*p], b' ' | b'\t' | b'\n' | b'\r') {
                        *p += 1;
                    }
                    if *p < b.len() && b[*p] == b',' {
                        *p += 1;
                        continue;
                    }
                    if *p < b.len() && b[*p] == b']' {
                        *p += 1;
                        return Some(JsonVal::Array(items));
                    }
                    return None;
                }
            }
            b'"' => {
                let s = parse_str(b, p)?;
                *nodes += 1;
                Some(JsonVal::Str(s))
            }
            b't' if b[*p..].starts_with(b"true") => {
                *p += 4;
                *nodes += 1;
                Some(JsonVal::Bool(true))
            }
            b'f' if b[*p..].starts_with(b"false") => {
                *p += 5;
                *nodes += 1;
                Some(JsonVal::Bool(false))
            }
            b'n' if b[*p..].starts_with(b"null") => {
                *p += 4;
                *nodes += 1;
                Some(JsonVal::Null)
            }
            b'-' | b'0'..=b'9' => {
                let start = *p;
                if b[*p] == b'-' {
                    *p += 1;
                    if *p >= b.len() {
                        return None;
                    }
                }
                if b[*p] == b'0' {
                    *p += 1;
                    if *p < b.len() && b[*p].is_ascii_digit() {
                        return None;
                    }
                } else if b[*p].is_ascii_digit() {
                    while *p < b.len() && b[*p].is_ascii_digit() {
                        *p += 1;
                    }
                } else {
                    return None;
                }
                let mut is_float = false;
                if *p < b.len() && b[*p] == b'.' {
                    is_float = true;
                    *p += 1;
                    if *p >= b.len() || !b[*p].is_ascii_digit() {
                        return None;
                    }
                    while *p < b.len() && b[*p].is_ascii_digit() {
                        *p += 1;
                    }
                }
                if *p < b.len() && matches!(b[*p], b'e' | b'E') {
                    is_float = true;
                    *p += 1;
                    if *p < b.len() && matches!(b[*p], b'+' | b'-') {
                        *p += 1;
                    }
                    if *p >= b.len() || !b[*p].is_ascii_digit() {
                        return None;
                    }
                    while *p < b.len() && b[*p].is_ascii_digit() {
                        *p += 1;
                    }
                }
                let tok = std::str::from_utf8(&b[start..*p]).ok()?;
                *nodes += 1;
                if is_float {
                    Some(JsonVal::Float(tok.parse::<f64>().unwrap_or(0.0)))
                } else {
                    Some(JsonVal::Int(tok.parse::<i64>().unwrap_or(0)))
                }
            }
            _ => None,
        }
    }

    if let Some(root) = parse_val(b, &mut p, &mut nodes, 0) {
        skip_ws(&mut p);
        if p == b.len() {
            return VmJsonDoc {
                valid: true,
                root: Some(root),
                node_count: nodes,
            };
        }
    }
    VmJsonDoc {
        valid: false,
        root: None,
        node_count: 0,
    }
}

/* ---------- Pure-Rust VM Parity for `std.web` ---------- */

const VM_ISLANDS_JS: &str = "// Grace Islands Runtime v0.1\n";

fn vm_escape_html(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            _ => out.push(ch),
        }
    }
    out
}

fn vm_slugify(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut prev_dash = true;
    for b in s.bytes() {
        if b.is_ascii_uppercase() {
            out.push((b + 32) as char);
            prev_dash = false;
        } else if b.is_ascii_lowercase() || b.is_ascii_digit() {
            out.push(b as char);
            prev_dash = false;
        } else if !prev_dash {
            out.push('-');
            prev_dash = true;
        }
    }
    while out.ends_with('-') {
        out.pop();
    }
    out
}

fn vm_minify_css(css: &str) -> String {
    let b = css.as_bytes();
    let mut out = String::with_capacity(b.len());
    let mut i = 0;
    let mut quote: u8 = 0;
    let mut pending_sp = false;
    while i < b.len() {
        let c = b[i];
        if quote != 0 {
            out.push(c as char);
            if c == b'\\' && i + 1 < b.len() {
                i += 1;
                out.push(b[i] as char);
            } else if c == quote {
                quote = 0;
            }
            i += 1;
            continue;
        }
        if c == b'/' && i + 1 < b.len() && b[i + 1] == b'*' {
            i += 2;
            while i + 1 < b.len() && !(b[i] == b'*' && b[i + 1] == b'/') {
                i += 1;
            }
            if i + 1 < b.len() {
                i += 2;
            }
            continue;
        }
        if c == b'"' || c == b'\'' {
            if pending_sp
                && !matches!(
                    out.as_bytes().last(),
                    None | Some(b'{') | Some(b':') | Some(b';') | Some(b',') | Some(b'(')
                )
            {
                out.push(' ');
            }
            pending_sp = false;
            quote = c;
            out.push(c as char);
            i += 1;
            continue;
        }
        if matches!(c, b' ' | b'\t' | b'\n' | b'\r') {
            pending_sp = true;
            i += 1;
            continue;
        }
        if matches!(c, b'{' | b'}' | b';' | b',' | b'>' | b'~') {
            pending_sp = false;
            out.push(c as char);
            i += 1;
            continue;
        }
        if pending_sp
            && !matches!(
                out.as_bytes().last(),
                None | Some(b'{')
                    | Some(b'}')
                    | Some(b';')
                    | Some(b',')
                    | Some(b':')
                    | Some(b'(')
                    | Some(b'>')
                    | Some(b'~')
            )
        {
            out.push(' ');
        }
        pending_sp = false;
        out.push(c as char);
        i += 1;
    }
    out
}

pub(crate) fn vm_highlight_grace(code: &str) -> String {
    const KWS: &[&str] = &[
        "fn", "pub", "priv", "let", "var", "mut", "take", "move", "struct", "enum", "trait",
        "impl", "effect", "with", "throws", "throw", "return", "if", "else", "match", "while",
        "for", "in", "loop", "break", "continue", "become", "assert", "check", "requires",
        "ensures", "true", "false", "use", "const", "type", "comptime", "test", "sync", "abort",
        "ctl", "where", "as", "self", "Self", "html", "ui", "island",
    ];
    const TYS: &[&str] = &[
        "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64", "f32", "f64", "bool", "str", "char",
        "never", "Vec", "Bytes", "Arena", "HashMap", "SecureMap", "HashSet", "StrMap", "BitSet",
        "Deque", "BinaryHeap", "StringBuilder", "Html", "UiNode", "JsonDoc", "Rng", "AtomicI64", "Duration",
        "Option", "Result", "HttpServer",
    ];
    let b = code.as_bytes();
    let mut out = String::with_capacity(code.len() * 2);
    let mut i = 0;
    while i < b.len() {
        let c = b[i];
        if c == b'/' && i + 1 < b.len() && b[i + 1] == b'/' {
            let st = i;
            while i < b.len() && b[i] != b'\n' {
                i += 1;
            }
            out.push_str("<span class=\"tok-cm\">");
            out.push_str(&vm_escape_html(&code[st..i]));
            out.push_str("</span>");
            continue;
        }
        if c == b'"' {
            let st = i;
            i += 1;
            while i < b.len() && b[i] != b'"' {
                if b[i] == b'\\' && i + 1 < b.len() {
                    i += 2;
                } else {
                    i += 1;
                }
            }
            if i < b.len() {
                i += 1;
            }
            out.push_str("<span class=\"tok-str\">");
            out.push_str(&vm_escape_html(&code[st..i]));
            out.push_str("</span>");
            continue;
        }
        if c == b'@' && i + 1 < b.len() && (b[i + 1].is_ascii_alphabetic() || b[i + 1] == b'_') {
            let st = i;
            i += 1;
            while i < b.len() && (b[i].is_ascii_alphanumeric() || b[i] == b'_') {
                i += 1;
            }
            out.push_str("<span class=\"tok-at\">");
            out.push_str(&vm_escape_html(&code[st..i]));
            out.push_str("</span>");
            continue;
        }
        if c.is_ascii_digit() {
            let st = i;
            i += 1;
            while i < b.len()
                && (b[i].is_ascii_alphanumeric()
                    || b[i] == b'_'
                    || (b[i] == b'.' && i + 1 < b.len() && b[i + 1].is_ascii_digit()))
            {
                i += 1;
            }
            out.push_str("<span class=\"tok-num\">");
            out.push_str(&vm_escape_html(&code[st..i]));
            out.push_str("</span>");
            continue;
        }
        if c.is_ascii_alphabetic() || c == b'_' {
            let st = i;
            i += 1;
            while i < b.len() && (b[i].is_ascii_alphanumeric() || b[i] == b'_') {
                i += 1;
            }
            let tok = &code[st..i];
            let cls = if KWS.contains(&tok) {
                Some("tok-kw")
            } else if TYS.contains(&tok) || tok.as_bytes()[0].is_ascii_uppercase() {
                Some("tok-ty")
            } else if i < b.len() && b[i] == b'(' {
                Some("tok-fn")
            } else {
                None
            };
            if let Some(cl) = cls {
                out.push_str("<span class=\"");
                out.push_str(cl);
                out.push_str("\">");
                out.push_str(&vm_escape_html(tok));
                out.push_str("</span>");
            } else {
                out.push_str(&vm_escape_html(tok));
            }
            continue;
        }
        let ch = code[i..].chars().next().unwrap();
        out.push_str(&vm_escape_html(&ch.to_string()));
        i += ch.len_utf8();
    }
    out
}

fn vm_markdown_to_html(md: &str) -> String {
    let mut out = String::with_capacity(md.len() * 2);
    let mut in_code = false;
    let mut is_grace = false;
    let mut code_buf = String::new();
    for line in md.lines() {
        let trim = line.trim();
        if let Some(rest) = trim.strip_prefix("```") {
            if !in_code {
                in_code = true;
                is_grace = rest.trim() == "grace";
                code_buf.clear();
            } else {
                in_code = false;
                out.push_str("<pre class=\"gr-code\"><code>");
                if is_grace {
                    out.push_str(&vm_highlight_grace(code_buf.trim_end_matches('\n')));
                } else {
                    out.push_str(&vm_escape_html(code_buf.trim_end_matches('\n')));
                }
                out.push_str("</code></pre>\n");
            }
            continue;
        }
        if in_code {
            code_buf.push_str(line);
            code_buf.push('\n');
            continue;
        }
        if trim.is_empty() {
            continue;
        }
        if let Some(h) = trim.strip_prefix("# ") {
            out.push_str(&format!("<h1 id=\"{}\">{}</h1>\n", vm_slugify(h), vm_escape_html(h)));
        } else if let Some(h) = trim.strip_prefix("## ") {
            out.push_str(&format!("<h2 id=\"{}\">{}</h2>\n", vm_slugify(h), vm_escape_html(h)));
        } else if let Some(h) = trim.strip_prefix("### ") {
            out.push_str(&format!("<h3 id=\"{}\">{}</h3>\n", vm_slugify(h), vm_escape_html(h)));
        } else {
            out.push_str(&format!("<p>{}</p>\n", vm_escape_html(trim)));
        }
    }
    out
}

fn vm_push_island(out: &mut String, name: &str, wasm_url: &str, trigger: &str, props: &str, ssr: &str) {
    out.push_str("<grace-island data-island=\"");
    out.push_str(&vm_escape_html(name));
    out.push_str("\" data-wasm=\"");
    out.push_str(&vm_escape_html(wasm_url));
    out.push_str("\" data-trigger=\"");
    out.push_str(&vm_escape_html(if trigger.is_empty() { "visible" } else { trigger }));
    if !props.is_empty() {
        out.push_str("\" data-props=\"");
        out.push_str(&vm_escape_html(props));
    }
    out.push_str("\">");
    out.push_str(ssr);
    out.push_str("</grace-island>");
}
