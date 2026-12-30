-- Run only in the empty, disposable server started by run.py.
CREATE TABLE pg_bench (
    id integer PRIMARY KEY,
    dept integer NOT NULL,
    name text NOT NULL,
    score double precision NOT NULL,
    active boolean NOT NULL
);
-- Round 0.1 to binary64 *before* multiplying, exactly as in the client inserts.
INSERT INTO pg_bench
SELECT i, i % 500, 'user_name_' || (i % 500), (i % 1000) * 0.1::float8, i % 3 <> 0
FROM generate_series(1, 50000) AS i;
ANALYZE pg_bench;
