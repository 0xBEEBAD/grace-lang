fn main() {
    let raw = std::fs::read_to_string("/tmp/grace_std_bench/config.toml").unwrap();
    let doc: toml::Table = raw.parse().unwrap();
    println!("{}", doc.len());
}
