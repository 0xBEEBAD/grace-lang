// examples/comptime_sql_regex.grace — Compile-time Regex DFA, `comptime for` JSON reflection,
// and statically checked parameterized SQL.

use std.bytes.Bytes
use std.sql

const SLUG_RE = re"^[a-z0-9]+(-[a-z0-9]+)*$"

@derive(sql.Row, Eq, Display)
pub struct Order {
    pub id: i64
    pub customer: str
    pub total_cents: i64
}

pub fn encode_json_object[T](val: T, mut out: Bytes) {
    out.push_byte(b'{')
    comptime for i, field in Type.fields(T) {
        comptime if i > 0 { out.push_byte(b',') }
        out.push_str(comptime "\"${field.name}\":")
        std.json.encode_into(val.(field), mut out)
    }
    out.push_byte(b'}')
}

test "compile-time regex, comptime reflection and typed SQL" {
    assert SLUG_RE.is_match("grace-lang-01")
    assert !SLUG_RE.is_match("Invalid Slug!")

    var buf = Bytes.new()
    let ord = Order { id: 7, customer: "Ada", total_cents: 18_000 }
    encode_json_object[Order](ord, mut buf)
    assert buf.as_str()? == r#"{"id":7,"customer":"Ada","total_cents":18000}"#

    with sql.sqlite.memory() {
        sql.exec(sql"CREATE TABLE orders(id INTEGER, customer TEXT, total_cents INTEGER)")?
        let min_cents: i64 = 10_000
        sql.exec(sql"INSERT INTO orders VALUES (7, 'Ada', 18000), (8, 'Bob', 4500)")?

        let big = sql.query_as[Order](
            sql"SELECT id, customer, total_cents FROM orders WHERE total_cents > $min_cents"
        )?
        assert big.len() == 1 && big[0] == ord
    }
}
