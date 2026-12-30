fn main() {
    let raw = std::fs::read_to_string("/tmp/grace_std_bench/payload.json").unwrap();
    let v: serde_json::Value = serde_json::from_str(&raw).unwrap();
    let arr = v.as_array().unwrap();
    println!("{}", arr.len());
}
