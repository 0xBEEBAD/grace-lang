use std.sqlite.{Sqlite}
use std.enc

test "RETURNING expands wildcards alongside expressions for all write kinds" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE items(id INTEGER PRIMARY KEY, label TEXT, data BLOB)")
    let inserted = db.query("INSERT INTO items(label,data) VALUES ('a',x'00ff'),('b',NULL) RETURNING *, id+10 AS n")
    assert(inserted.len() == 2 && inserted.col_count() == 4, db.last_error())
    assert inserted.i64(0,0) == 1 && inserted.i64(1,3) == 12
    assert inserted.bytes(0,2).eq(enc.hex_decode("00ff")) && inserted.is_null(1,2)
    let changed = db.query("UPDATE items SET label=upper(label) RETURNING id AS key, *, length(label)")
    assert changed.len() == 2 && changed.col_count() == 5
    assert changed.str(1,2) == "B" && changed.i64(0,4) == 1
    let removed = db.query("DELETE FROM items WHERE id=1 RETURNING *")
    assert removed.len() == 1 && removed.str(0,1) == "A" && removed.bytes(0,2).eq(inserted.bytes(0,2))
    assert !db.exec("DELETE FROM items RETURNING count(*)")
    assert !db.exec("DELETE FROM items RETURNING items.*")
    assert db.row_count("items") == 1
    assert inserted.str(0,1) == "a"
}

test "RETURNING wildcard metadata follows schema changes and upserts" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE m(id INTEGER PRIMARY KEY, body TEXT)")
    var q = db.prepare("INSERT INTO m(id,body) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET body=excluded.body RETURNING *")
    assert q.col_count() == 2 && q.col_name(1) == "body"
    assert q.reset().arg_i64(2).arg_str("old").all().str(0,1) == "old"
    assert db.exec("ALTER TABLE m ADD COLUMN n INTEGER DEFAULT 7")
    let r = q.reset().arg_i64(2).arg_str("new").all()
    assert r.col_count() == 3 && r.str(0,1) == "new" && r.i64(0,2) == 7
    assert q.col_name(2) == "n"
}
