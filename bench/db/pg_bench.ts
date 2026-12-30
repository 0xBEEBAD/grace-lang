import { SQL } from "bun";

const uri = process.env.GRACE_DB_TEST_URL;
if (!uri) throw new Error("use bench/db/run.py");
const sql = new SQL(uri, {max: 1});

// 1. Serial Point SELECT by PK (10,000 queries)
await sql`SELECT id, dept, score, active FROM pg_bench WHERE id = ${1}`.values();
const t0 = Bun.nanoseconds();
let pk_sum = 0;
for (let i = 0; i < 10000; i++) {
  const key = ((i * 7919) % 50000) + 1;
  const r = await sql`SELECT id, dept, score, active FROM pg_bench WHERE id = ${key}`.values();
  pk_sum += (r[0][0] as number) + (r[0][1] as number) + (r[0][3] ? 1 : 0);
}
const t_serial_ms = (Bun.nanoseconds() - t0) / 1e6;

// 2. Pipelined Point SELECT (10,000 queries in batches of 100, 1 col)
await sql`SELECT id + dept + (CASE WHEN active THEN 1 ELSE 0 END) FROM pg_bench WHERE id = ${1}`.values();
const t1 = Bun.nanoseconds();
let pipe_sum = 0;
for (let i = 0; i < 10000; i += 100) {
  const ps = new Array(100);
  for (let j = 0; j < 100; j++) {
    const key = (((i + j) * 7919) % 50000) + 1;
    ps[j] = sql`SELECT id + dept + (CASE WHEN active THEN 1 ELSE 0 END) FROM pg_bench WHERE id = ${key}`.values();
  }
  const res = await Promise.all(ps);
  for (let j = 0; j < 100; j++) {
    pipe_sum += (res[j][0][0] as number);
  }
}
const t_pipe_ms = (Bun.nanoseconds() - t1) / 1e6;

// 2b. Full 4-column Pipelined Point SELECT (10,000 queries in batches of 100)
const t1b = Bun.nanoseconds();
let pipe4_sum = 0;
for (let i = 0; i < 10000; i += 100) {
  const ps = new Array(100);
  for (let j = 0; j < 100; j++) {
    const key = (((i + j) * 7919) % 50000) + 1;
    ps[j] = sql`SELECT id, dept, score, active FROM pg_bench WHERE id = ${key}`.values();
  }
  const res = await Promise.all(ps);
  for (let j = 0; j < 100; j++) {
    const row = res[j][0];
    pipe4_sum += (row[0] as number) + (row[1] as number) + (row[3] ? 1 : 0);
  }
}
const t_pipe4_ms = (Bun.nanoseconds() - t1b) / 1e6;

// 3. Wide Multi-Row SELECT + Decode (50,000 rows x 5 iters = 250,000 rows)
await sql`SELECT id, dept, name, score, active FROM pg_bench`.values();
const t2 = Bun.nanoseconds();
let wide_sum = 0;
for (let i = 0; i < 5; i++) {
  const rows = await sql`SELECT id, dept, name, score, active FROM pg_bench`.values();
  for (let r = 0; r < rows.length; r++) {
    const row = rows[r];
    wide_sum += (row[0] as number) + (row[1] as number) + (row[4] ? 1 : 0);
  }
}
const t_wide_ms = (Bun.nanoseconds() - t2) / 1e6;

// 4. Wide Multi-Row SELECT -> JSON (10,000 rows x 5 iters)
let last_json = JSON.stringify(await sql`SELECT id, dept, name, score, active FROM pg_bench WHERE id <= 10000 ORDER BY id`);
const t3 = Bun.nanoseconds();
let json_bytes = 0;
for (let i = 0; i < 5; i++) {
  const rows = await sql`SELECT id, dept, name, score, active FROM pg_bench WHERE id <= 10000 ORDER BY id`;
  last_json = JSON.stringify(rows);
  json_bytes += Buffer.byteLength(last_json);
}
const t_json_ms = (Bun.nanoseconds() - t3) / 1e6;

// 5. The same 100 batches of 500 bound rows as the other clients.
await sql`CREATE TEMP TABLE pg_bench_copy (LIKE pg_bench INCLUDING ALL)`;
const placeholders = Array.from({length: 500}, (_, r) =>
  "(" + Array.from({length: 5}, (_, c) => "$" + (5 * r + c + 1)).join(",") + ")"
);
const insert = "INSERT INTO pg_temp.pg_bench_copy (id, dept, name, score, active) VALUES " + placeholders.join(",");
const t4 = Bun.nanoseconds();
for (let base = 1; base <= 50000; base += 500) {
  const params = [];
  for (let i = base; i < base + 500; i++) {
    const dept = i % 500;
    params.push(i, dept, `user_name_${dept}`, (i % 1000) * 0.1, i % 3 !== 0);
  }
  await sql.unsafe(insert, params);
}
const t_insert_ms = (Bun.nanoseconds() - t4) / 1e6;
const [{matched}] = await sql`SELECT count(*)::int AS matched FROM pg_temp.pg_bench_copy JOIN pg_bench USING (id, dept, name, score, active)`;
if (matched !== 50000) throw new Error(`bulk insert matched ${matched} of 50000 rows`);

await sql.close();
console.log(
  `BUN_PG   serial_ms=${t_serial_ms.toFixed(2)} pipe1_ms=${t_pipe_ms.toFixed(2)} pipe4_ms=${t_pipe4_ms.toFixed(2)} wide_ms=${t_wide_ms.toFixed(2)} json_ms=${t_json_ms.toFixed(2)} insert_ms=${t_insert_ms.toFixed(2)} | chk=${pk_sum},${pipe_sum},${pipe4_sum},${wide_sum},${json_bytes}`
);
console.log(last_json);
