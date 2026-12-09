# PostgreSQL Practical Tutorial — Parch & Posey

Three hands-on modules, all run against `parch_&_posey_db` from VS Code.

| Module | File | Time | You will learn |
|---|---|---|---|
| 1 | `01_indexing.sql` | ~2 h | Reading EXPLAIN, B-tree / composite / partial / expression / covering / trigram indexes, sargable queries, join plans |
| 2 | `02_transactions.sql` | ~2 h | ACID, savepoints, isolation levels, lost updates, row locks, deadlocks, SKIP LOCKED |
| 3 | `03_python_demo.py` | ~2 h | psycopg 3, parameterized queries, transactions in code, COPY, benchmarking, pooling, pandas |

## 1. VS Code setup (10 min)

1. Extensions: **PostgreSQL** (Microsoft) or **SQLTools + SQLTools PostgreSQL Driver**, and **Python** (Microsoft).
2. Add a connection: host `localhost`, port `5432`, user `postgres`, database `parch_&_posey_db`.
   The `&` is legal but must be **quoted** in psql: `psql -U postgres -d "parch_&_posey_db"`.
3. Keep `psql` handy in the VS Code terminal (**Ctrl+`**). It is needed for the two-session labs in Module 2.
   Useful psql commands: `\dt` tables, `\d orders` structure + indexes, `\di+` index sizes, `\timing on`, `\x` expanded output.
4. Python:
   ```
   python -m venv .venv
   .venv\Scripts\activate          # macOS/Linux: source .venv/bin/activate
   pip install -r requirements.txt
   ```
5. Set the password once per terminal (never hard-code it):
   `$env:PGPASSWORD="..."` (PowerShell) or `export PGPASSWORD=...` (bash).

## 2. How to work through it

- Run SQL **one block at a time** (select, then run). Read the plan before moving on.
- Predict first, run second: *"which scan will this use? roughly how many rows?"* The prediction is what builds the skill.
- Parch & Posey is small (~7k orders), so PostgreSQL often keeps a Seq Scan even with an index. This is correct behavior, and it is why Module 1 Step 9 builds a 2-million-row copy (`orders_big`) where the difference is dramatic.
- Everything destructive happens on scratch tables (`demo_*`, `py_*`, `orders_big`). Your five real tables are never modified, and the only objects added to them are the indexes you create. Cleanup commands sit at the end of each file.

## 3. Suggested schedule

| Session | Do |
|---|---|
| 1 | Module 1, Steps 0-7 (your original queries a-h, annotated) |
| 2 | Module 1, Steps 8-10 + exercises (scale-up, covering index, query rewrites) |
| 3 | Module 2, Labs 1-4 (transactions, savepoints, isolation) |
| 4 | Module 2, Labs 5-8 (lost update, deadlock, queues) + exercises |
| 5 | Module 3, lessons `basics` -> `bulk` |
| 6 | Module 3, `bench`, `race`, `pool`, `pandas`, then build a mini project (below) |

## 4. Mini project to finish

Write `report.py`: given an account name from the command line, safely look it up (parameterized), print its last 5 orders and its total revenue, and print the `EXPLAIN` plan. Run it before and after creating `(account_id, occurred_at DESC)`, and handle "account not found" cleanly.

## 5. Quick reference

**Index choice**

| Need | Index |
|---|---|
| `=`, `<`, `>`, `BETWEEN`, `ORDER BY` | B-tree (default) |
| Filter + sort on several columns | Composite: equality columns first, range/sort last |
| Small hot slice of a big table | Partial (`WHERE ...`) |
| `WHERE LOWER(col) = ...` | Expression index on the same expression |
| `LIKE '%text%'`, fuzzy match | GIN + `pg_trgm` |
| Avoid visiting the table | Covering (`INCLUDE (...)`) -> Index Only Scan |

**Isolation levels**

| Level | Behavior | App must |
|---|---|---|
| READ COMMITTED (default) | Each statement sees the latest committed data | Use atomic SQL or row locks for read-modify-write |
| REPEATABLE READ | One snapshot per transaction | Retry on SQLSTATE `40001` |
| SERIALIZABLE | As if transactions ran one at a time | Retry on SQLSTATE `40001` |

**Habits that pay off:** index foreign keys you join or filter on; don't wrap indexed columns in functions; keep transactions short; lock rows in a consistent order; always parameterize SQL; drop indexes that never get used.

## 6. Next topics

`pg_stat_statements` (find your slowest queries), `VACUUM`/autovacuum and bloat, table partitioning, BRIN indexes for time-series, `EXPLAIN` visualizers (explain.dalibo.com), SQLAlchemy / async `psycopg` or `asyncpg`.
