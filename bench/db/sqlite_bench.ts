import { Database } from "bun:sqlite";

const N = 100000;
const db = new Database(":memory:");
db.exec(`
  CREATE TABLE bench_users (
    id INTEGER PRIMARY KEY,
    dept INTEGER NOT NULL,
    name TEXT NOT NULL,
    score REAL NOT NULL,
    active INTEGER NOT NULL
  );
  CREATE INDEX idx_bench_dept ON bench_users(dept);
`);

const names: string[] = [];
for (let i = 0; i < 500; i++) names.push(`user_name_${i}`);

// 1. Bulk INSERT 100k rows
const ins = db.prepare("INSERT INTO bench_users (id, dept, name, score, active) VALUES (?, ?, ?, ?, ?)");
const tx = db.transaction(() => {
  for (let i = 1; i <= N; i++) {
    const dept = i % 500;
    const sc = (i % 1000) * 0.1;
    const act = (i % 3) !== 0 ? 1 : 0;
    ins.run(i, dept, names[dept], sc, act);
  }
});
const t0 = Bun.nanoseconds();
tx();
const t_insert_ms = (Bun.nanoseconds() - t0) / 1e6;

// 2. Point SELECT by PK (100k lookups)
const pk_q = db.prepare("SELECT id, dept, score, active FROM bench_users WHERE id = ?");
const t1 = Bun.nanoseconds();
let pk_sum = 0;
for (let i = 0; i < 100000; i++) {
  const key = ((i * 7919) % N) + 1;
  const row = pk_q.values(key);
  if (row.length > 0) {
    pk_sum += (row[0][0] as number) + (row[0][1] as number) + (row[0][3] as number);
  }
}
const t_pk_ms = (Bun.nanoseconds() - t1) / 1e6;

// 3. Secondary Index SELECT (2,000 lookups x 200 rows = 400k rows)
const idx_q = db.prepare("SELECT id, score FROM bench_users WHERE dept = ?");
const t2 = Bun.nanoseconds();
let idx_sum = 0;
for (let i = 0; i < 2000; i++) {
  const rows = idx_q.values(i % 500);
  for (let r = 0; r < rows.length; r++) {
    idx_sum += rows[r][0] as number;
  }
}
const t_idx_ms = (Bun.nanoseconds() - t2) / 1e6;

// 4. Aggregation (200 iters of SUM(dept) WHERE active = 1)
const agg_q = db.prepare("SELECT SUM(dept) FROM bench_users WHERE active = 1");
const t3 = Bun.nanoseconds();
let agg_sum = 0;
for (let i = 0; i < 200; i++) {
  const r = agg_q.values();
  agg_sum += r[0][0] as number;
}
const t_agg_ms = (Bun.nanoseconds() - t3) / 1e6;

// 5. Filtered Scan + ORDER BY score DESC, id ASC LIMIT 20 (500 iters)
const ord_q = db.prepare("SELECT id, name, score FROM bench_users WHERE dept = ? ORDER BY score DESC, id ASC LIMIT 20");
const top_ids: number[] = [];
const t4 = Bun.nanoseconds();
let ord_sum = 0;
for (let i = 0; i < 500; i++) {
  const rows = ord_q.values(i % 500);
  for (let r = 0; r < rows.length; r++) {
    const id = rows[r][0] as number;
    ord_sum += id;
    top_ids.push(id);
  }
}
const t_ord_ms = (Bun.nanoseconds() - t4) / 1e6;

// 6. JSON export of 10k rows (10 iters)
const json_q = db.prepare("SELECT id, dept, name, score, active FROM bench_users WHERE id <= 10000 ORDER BY id");
let last_json = "";
const t5 = Bun.nanoseconds();
let json_bytes = 0;
for (let i = 0; i < 10; i++) {
  last_json = JSON.stringify(json_q.all());
  json_bytes += Buffer.byteLength(last_json);
}
const t_json_ms = (Bun.nanoseconds() - t5) / 1e6;

db.exec("CREATE TABLE sparse(id INTEGER PRIMARY KEY, v INTEGER)");
const put = db.prepare("INSERT INTO sparse VALUES(?,?)");
const get = db.prepare("SELECT v FROM sparse WHERE id=?");
const t6 = Bun.nanoseconds();
db.exec("BEGIN");
for (let j = 1; j <= N; j++) {
  const key = j % 2 === 0 ? j * 7919 : -j * 7919;
  if (put.run(key, j).changes !== 1) throw new Error("sparse insert");
}
db.exec("COMMIT");
const t7 = Bun.nanoseconds();
let signed_sum = 0;
for (let j = 0; j < N; j++) {
  const id = (j * 7919) % N + 1;
  const key = id % 2 === 0 ? id * 7919 : -id * 7919;
  signed_sum += (get.values(key)[0][0] as number) * (j + 1);
}
const t8 = Bun.nanoseconds();

db.exec("CREATE TABLE pairs(a INTEGER,b INTEGER,v INTEGER,PRIMARY KEY(a,b))");
const addPair = db.prepare("INSERT INTO pairs VALUES(?,?,?)");
const pair = db.prepare("SELECT v FROM pairs WHERE a=? AND b=?");
const t9 = Bun.nanoseconds();
db.exec("BEGIN");
for (let j = 0; j < N; j++) {
  if (addPair.run(j%100, Math.floor(j/100), j).changes !== 1) throw new Error("pair insert");
}
db.exec("COMMIT");
const t10 = Bun.nanoseconds();
let pair_sum = 0;
for (let j = 0; j < N; j++) {
  const id = (j*7919)%N;
  pair_sum += (pair.values(id%100, Math.floor(id/100))[0][0] as number) * (j+1);
}
const t11 = Bun.nanoseconds();
console.log(
  `BUN_SQLITE   insert_ms=${t_insert_ms.toFixed(2)} pk_ms=${t_pk_ms.toFixed(2)} idx_ms=${t_idx_ms.toFixed(2)} agg_ms=${t_agg_ms.toFixed(2)} ord_ms=${t_ord_ms.toFixed(2)} json_ms=${t_json_ms.toFixed(2)} sparse_insert_ms=${((t7-t6)/1e6).toFixed(2)} sparse_lookup_ms=${((t8-t7)/1e6).toFixed(2)} pair_insert_ms=${((t10-t9)/1e6).toFixed(2)} pair_lookup_ms=${((t11-t10)/1e6).toFixed(2)} | chk=${pk_sum},${idx_sum},${agg_sum},${ord_sum},${json_bytes},${signed_sum},${pair_sum}`
);
console.log(JSON.stringify(top_ids));
console.log(last_json);
db.close();
