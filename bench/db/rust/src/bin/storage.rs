use rusqlite::Connection;
use std::{env, time::Instant};

fn main() -> rusqlite::Result<()> {
    let path = env::var("STORAGE_PATH").unwrap();
    let mode = env::var("STORAGE_MODE").unwrap();
    let start = Instant::now();
    let db = Connection::open(path)?;
    db.execute_batch("PRAGMA synchronous=FULL")?;
    assert_eq!(
        db.query_row("PRAGMA synchronous", [], |r| r.get::<_, i64>(0))?,
        2
    );
    assert_eq!(
        db.query_row("PRAGMA journal_mode", [], |r| r.get::<_, String>(0))?,
        mode
    );
    let mut update = db.prepare("UPDATE items SET value=? WHERE id=?")?;
    let mut read = db.prepare("SELECT value FROM items WHERE id=?")?;
    let setup = start.elapsed();

    let start = Instant::now();
    for batch in 0..12 {
        db.execute_batch("BEGIN")?;
        for i in batch * 16..batch * 16 + 16 {
            assert_eq!(update.execute([10000 + i, i * 7919 % 2048 + 1])?, 1);
        }
        db.execute_batch("COMMIT")?;
    }
    let writes = start.elapsed();

    let start = Instant::now();
    let mut sum = 0i64;
    db.execute_batch("BEGIN")?;
    for i in 0..20480 {
        sum += read.query_row([i * 7919 % 2048 + 1], |r| r.get::<_, i64>(0))?;
    }
    db.execute_batch("COMMIT")?;
    let reads = start.elapsed();

    let start = Instant::now();
    drop(update);
    drop(read);
    if mode == "wal" {
        assert_eq!(
            db.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |r| r
                .get::<_, i64>(0))?,
            0
        );
    }
    db.close().unwrap();
    let finish = start.elapsed();
    println!(
        "{} {} {} {} {}",
        setup.as_nanos(),
        writes.as_nanos(),
        reads.as_nanos(),
        finish.as_nanos(),
        sum
    );
    Ok(())
}
