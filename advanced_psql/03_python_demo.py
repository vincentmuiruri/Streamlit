"""
MODULE 3: PYTHON + POSTGRESQL (psycopg 3)

Run one lesson at a time from the VS Code terminal:
    python 03_python_demo.py basics
    python 03_python_demo.py params
    python 03_python_demo.py tx
    python 03_python_demo.py bulk
    python 03_python_demo.py bench
    python 03_python_demo.py race
    python 03_python_demo.py pool
    python 03_python_demo.py pandas
    python 03_python_demo.py all

Credentials come from environment variables, never from the source code:
    PGHOST (default localhost)  PGPORT (5432)  PGUSER (postgres)  PGPASSWORD  PGDATABASE
Windows PowerShell:  $env:PGPASSWORD = "your_password"
macOS/Linux:         export PGPASSWORD=your_password
(Or create a ~/.pgpass file / a .env file you keep OUT of git.)

The lessons 'tx', 'bulk' and 'race' use scratch tables named py_*; 'bench' needs
orders_big from Module 1 (Step 9); it makes its own
index-free copy py_bench.
"""
import os
import sys
import time
import threading

import psycopg
from psycopg import sql
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool

# A keyword-argument config sidesteps quoting problems: our DB name contains '&'.
DB = dict(
    host=os.getenv("PGHOST", "localhost"),
    port=int(os.getenv("PGPORT", "5432")),
    user=os.getenv("PGUSER", "postgres"),
    password=os.getenv("PGPASSWORD"),
    dbname=os.getenv("PGDATABASE", "parch_&_posey_db"),
)


def connect(**kw):
    return psycopg.connect(**DB, **kw)


def title(text):
    print(f"\n{'=' * 8} {text} {'=' * 8}")


# ---------------------------------------------------------------- 1. basics
def basics():
    title("1. Connect, query, fetch")
    # 'with connect()' closes the connection AND commits (or rolls back on error).
    with connect() as conn:
        with conn.cursor() as cur:
            cur.execute("SELECT version()")
            print(cur.fetchone()[0])

            cur.execute("SELECT id, name FROM accounts ORDER BY id LIMIT 3")
            print(cur.fetchall())          # list of tuples

        # dict_row gives column names - far more readable
        with conn.cursor(row_factory=dict_row) as cur:
            cur.execute("SELECT id, name, website FROM accounts ORDER BY id LIMIT 3")
            for row in cur:                # iterate = streaming, no giant list in memory
                print(row)


# ---------------------------------------------------------------- 2. params
def params():
    title("2. Parameterized queries (SQL injection defence)")
    user_input = "Walmart'; DROP TABLE accounts; --"   # hostile input

    with connect(row_factory=dict_row) as conn:
        # WRONG: string formatting. Never do this.
        unsafe = f"SELECT id FROM accounts WHERE name = '{user_input}'"
        print("UNSAFE query text would be:\n  ", unsafe)

        # RIGHT: placeholders. The value travels separately, it is never parsed as SQL.
        rows = conn.execute("SELECT id, name FROM accounts WHERE name = %s",
                            (user_input,)).fetchall()
        print("Safe query returned:", rows)    # [] - no injection, no harm

        # Identifiers (table/column names) can't be parameters; use sql.Identifier.
        table, col = "accounts", "name"
        q = sql.SQL("SELECT {c} FROM {t} ORDER BY {c} LIMIT 3").format(
            c=sql.Identifier(col), t=sql.Identifier(table))
        print(conn.execute(q).fetchall())

        # Lists -> ANY(%s)
        ids = [1001, 1011, 1021]
        print(conn.execute("SELECT id, name FROM accounts WHERE id = ANY(%s)", (ids,)).fetchall())


# ---------------------------------------------------------------- 3. transactions
def transfer(conn, src, dst, amount):
    """Atomic money transfer. conn.transaction() = BEGIN ... COMMIT, or ROLLBACK on exception."""
    with conn.transaction():
        cur = conn.execute(
            "UPDATE py_wallet SET balance = balance - %s WHERE id = %s", (amount, src))
        if cur.rowcount != 1:
            raise ValueError(f"unknown source account {src}")
        conn.execute("UPDATE py_wallet SET balance = balance + %s WHERE id = %s", (amount, dst))


def tx():
    title("3. Transactions from Python")
    with connect(row_factory=dict_row) as conn:
        conn.execute("DROP TABLE IF EXISTS py_wallet")
        conn.execute("""CREATE TABLE py_wallet (id int PRIMARY KEY, owner text,
                        balance numeric CHECK (balance >= 0))""")
        conn.execute("INSERT INTO py_wallet VALUES (1,'Alice',1000),(2,'Bob',500)")
        conn.commit()

        transfer(conn, 1, 2, 300)
        print("after good transfer:", conn.execute("SELECT * FROM py_wallet ORDER BY id").fetchall())

        try:
            transfer(conn, 1, 2, 99999)        # violates CHECK -> whole transfer rolled back
        except psycopg.errors.CheckViolation as e:
            print("rejected:", e.diag.constraint_name)
        print("after failed transfer:", conn.execute("SELECT * FROM py_wallet ORDER BY id").fetchall())

        # Retry pattern for serialization failures / deadlocks (SQLSTATE 40001 / 40P01)
        conn.commit()    # SET TRANSACTION must be the first statement of a fresh transaction
        for attempt in range(1, 4):
            try:
                with conn.transaction():
                    conn.execute("SET TRANSACTION ISOLATION LEVEL SERIALIZABLE")
                    conn.execute("UPDATE py_wallet SET balance = balance + 1 WHERE id = 1")
                break
            except (psycopg.errors.SerializationFailure, psycopg.errors.DeadlockDetected):
                time.sleep(0.05 * attempt)     # back off, then retry the WHOLE transaction
        conn.commit()
        print("final:", conn.execute("SELECT * FROM py_wallet ORDER BY id").fetchall())


# ---------------------------------------------------------------- 4. bulk
def bulk(n=50_000):
    title(f"4. Loading {n:,} rows: executemany vs COPY")
    with connect() as conn:
        conn.execute("DROP TABLE IF EXISTS py_events")
        conn.execute("CREATE TABLE py_events (id int, account_id int, amount numeric)")
        data = [(i, 1001 + i % 300, i % 977) for i in range(n)]

        t = time.perf_counter()
        with conn.cursor() as cur:
            cur.executemany("INSERT INTO py_events VALUES (%s,%s,%s)", data)
        conn.commit()
        print(f"executemany : {time.perf_counter() - t:6.2f}s")

        conn.execute("TRUNCATE py_events")
        t = time.perf_counter()
        with conn.cursor() as cur, cur.copy("COPY py_events FROM STDIN") as cp:
            for row in data:
                cp.write_row(row)
        conn.commit()
        print(f"COPY        : {time.perf_counter() - t:6.2f}s   <- the fast path for bulk loads")


# ---------------------------------------------------------------- 5. benchmark
def timed(conn, query, params=(), runs=20):
    best = float("inf")
    for _ in range(runs):
        t = time.perf_counter()
        conn.execute(query, params).fetchall()
        best = min(best, time.perf_counter() - t)
    return best * 1000


def bench():
    title("5. Measure an index from Python (needs orders_big from Module 1, Step 9)")
    q = "SELECT id, occurred_at, total_amt_usd FROM py_bench WHERE account_id = %s"
    with connect() as conn:
        # Private, index-free copy so Module 1's indexes don't contaminate the baseline.
        conn.execute("DROP TABLE IF EXISTS py_bench")
        conn.execute("CREATE TABLE py_bench AS SELECT * FROM orders_big")
        conn.execute("ANALYZE py_bench")
        conn.commit()
        before = timed(conn, q, (1001,))
        conn.execute("CREATE INDEX idx_bench ON py_bench (account_id)")
        conn.execute("ANALYZE py_bench")
        conn.commit()
        after = timed(conn, q, (1001,))
        print(f"no index : {before:8.2f} ms (best of 20)")
        print(f"index    : {after:8.2f} ms (best of 20)  -> {before / after:.1f}x faster")
        plan = conn.execute("EXPLAIN " + q, (1001,)).fetchall()
        print("\n".join(r[0] for r in plan))
        conn.execute("DROP TABLE py_bench")
        conn.commit()


# ---------------------------------------------------------------- 6. race
def race(workers=8, per_worker=25):
    title("6. Concurrency: lost updates from Python threads")
    with connect() as conn:
        conn.execute("DROP TABLE IF EXISTS py_counter")
        conn.execute("CREATE TABLE py_counter (id int PRIMARY KEY, n int)")
        conn.execute("INSERT INTO py_counter VALUES (1, 0)")
        conn.commit()
    expected = workers * per_worker

    def run(strategy):
        with connect() as c:
            c.execute("UPDATE py_counter SET n = 0"); c.commit()

        def worker():
            with connect() as c:                       # one connection per thread
                for _ in range(per_worker):
                    with c.transaction():
                        if strategy == "naive":        # read-modify-write: RACY
                            n = c.execute("SELECT n FROM py_counter WHERE id=1").fetchone()[0]
                            c.execute("UPDATE py_counter SET n=%s WHERE id=1", (n + 1,))
                        elif strategy == "for_update": # pessimistic lock
                            n = c.execute("SELECT n FROM py_counter WHERE id=1 FOR UPDATE").fetchone()[0]
                            c.execute("UPDATE py_counter SET n=%s WHERE id=1", (n + 1,))
                        else:                          # atomic in SQL
                            c.execute("UPDATE py_counter SET n=n+1 WHERE id=1")

        threads = [threading.Thread(target=worker) for _ in range(workers)]
        [t.start() for t in threads]; [t.join() for t in threads]
        with connect() as c:
            return c.execute("SELECT n FROM py_counter WHERE id=1").fetchone()[0]

    for s in ("naive", "for_update", "atomic"):
        got = run(s)
        print(f"{s:11s} -> {got:4d} / {expected}   {'OK' if got == expected else 'LOST UPDATES'}")


# ---------------------------------------------------------------- 7. pool
def pool():
    title("7. Connection pooling")
    # Opening a connection costs milliseconds; web apps use a pool instead.
    conninfo = psycopg.conninfo.make_conninfo(**DB)
    with ConnectionPool(conninfo, min_size=2, max_size=5, kwargs={"row_factory": dict_row}) as p:
        def job(i):
            with p.connection() as conn:               # borrow, auto-return
                n = conn.execute("SELECT count(*) AS n FROM orders").fetchone()["n"]
                print(f"thread {i}: orders = {n}")
        ts = [threading.Thread(target=job, args=(i,)) for i in range(10)]
        [t.start() for t in ts]; [t.join() for t in ts]
        print(p.get_stats())


# ---------------------------------------------------------------- 8. pandas
def pandas_demo():
    title("8. From PostgreSQL to a DataFrame")
    import pandas as pd
    q = """SELECT r.name AS region, date_trunc('year', o.occurred_at)::date AS year,
                  SUM(o.total_amt_usd) AS revenue
           FROM orders o JOIN accounts a ON a.id = o.account_id
           JOIN sales_reps s ON s.id = a.sales_rep_id
           JOIN region r ON r.id = s.region_id
           GROUP BY 1, 2 ORDER BY 1, 2"""
    with connect() as conn:
        with conn.cursor() as cur:                     # cursor -> DataFrame avoids pandas' DBAPI warning
            cur.execute(q)
            df = pd.DataFrame(cur.fetchall(), columns=[d.name for d in cur.description])
    print(df.pivot(index="year", columns="region", values="revenue").round(0))
    # Rule of thumb: let SQL filter/aggregate; use pandas for the last mile.


LESSONS = {"basics": basics, "params": params, "tx": tx, "bulk": bulk,
           "bench": bench, "race": race, "pool": pool, "pandas": pandas_demo}

if __name__ == "__main__":
    choice = sys.argv[1] if len(sys.argv) > 1 else ""
    if choice == "all":
        for fn in LESSONS.values():
            fn()
    elif choice in LESSONS:
        LESSONS[choice]()
    else:
        print(__doc__)
