import { Database } from "bun:sqlite";

const path = process.env.STORAGE_PATH!;
const mode = process.env.STORAGE_MODE!;
const start = Bun.nanoseconds();
const db = new Database(path, { readwrite: true });
db.exec("PRAGMA synchronous=FULL");
if (db.query("PRAGMA synchronous").values()[0][0] !== 2 ||
    db.query("PRAGMA journal_mode").values()[0][0] !== mode)
  throw new Error("unexpected storage settings");
const update = db.prepare("UPDATE items SET value=? WHERE id=?");
const read = db.prepare("SELECT value FROM items WHERE id=?");
const ready = Bun.nanoseconds();

for (let batch = 0; batch < 12; batch++) {
  db.exec("BEGIN");
  for (let i = batch * 16; i < batch * 16 + 16; i++) {
    if (update.run(10000 + i, i * 7919 % 2048 + 1).changes !== 1)
      throw new Error("update failed");
  }
  db.exec("COMMIT");
}
const written = Bun.nanoseconds();

let sum = 0;
db.exec("BEGIN");
for (let i = 0; i < 20480; i++)
  sum += read.values(i * 7919 % 2048 + 1)[0][0] as number;
db.exec("COMMIT");
const scanned = Bun.nanoseconds();

update.finalize();
read.finalize();
if (mode === "wal" && db.query("PRAGMA wal_checkpoint(TRUNCATE)").values()[0][0] !== 0)
  throw new Error("checkpoint busy");
db.close();
const done = Bun.nanoseconds();
console.log(ready - start, written - ready, scanned - written, done - scanned, sum);
