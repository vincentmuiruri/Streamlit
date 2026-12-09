--------------------------------------------------------
-- MODULE 2: TRANSACTIONS & CONCURRENCY
-- Uses a scratch table so your Parch & Posey data is never modified.
--
-- SETUP FOR TWO-SESSION LABS (the heart of this module)
--   In VS Code open the integrated terminal (Ctrl+`), click "Split Terminal",
--   and start psql in both panes:
--        psql -U postgres -d "parch_&_posey_db"
--   Label them SESSION A (left) and SESSION B (right). Steps below say who runs what.
--------------------------------------------------------

--------------------------------------------------------
-- STEP 0: Scratch table (run once, any session)
--------------------------------------------------------
DROP TABLE IF EXISTS demo_wallet;
CREATE TABLE demo_wallet (
    id      int PRIMARY KEY,
    owner   text NOT NULL,
    balance numeric(12,2) NOT NULL CHECK (balance >= 0)
);
INSERT INTO demo_wallet VALUES (1,'Alice',1000), (2,'Bob',500), (3,'Carol',250);

--------------------------------------------------------
-- LAB 1: ACID in action - atomicity (all-or-nothing)
--------------------------------------------------------
BEGIN;
UPDATE demo_wallet SET balance = balance - 200 WHERE owner = 'Alice';
UPDATE demo_wallet SET balance = balance + 200 WHERE owner = 'Bob';
SELECT * FROM demo_wallet ORDER BY id;     -- you see the new balances (your own txn)
ROLLBACK;                                  -- ...and now they're gone
SELECT * FROM demo_wallet ORDER BY id;     -- unchanged

-- Same, but COMMIT makes it durable
BEGIN;
UPDATE demo_wallet SET balance = balance - 200 WHERE owner = 'Alice';
UPDATE demo_wallet SET balance = balance + 200 WHERE owner = 'Bob';
COMMIT;
SELECT *, (SELECT SUM(balance) FROM demo_wallet) AS total FROM demo_wallet ORDER BY id;
-- Total money is conserved: that's the point of a transaction.

--------------------------------------------------------
-- LAB 2: Errors abort the whole transaction
--------------------------------------------------------
BEGIN;
UPDATE demo_wallet SET balance = balance + 50  WHERE owner = 'Bob';
UPDATE demo_wallet SET balance = balance - 99999 WHERE owner = 'Carol';  -- violates CHECK
SELECT 1;     -- ERROR: current transaction is aborted, commands ignored until end of transaction block
ROLLBACK;
SELECT * FROM demo_wallet ORDER BY id;   -- Bob's +50 was undone too

-- Savepoints: partial rollback inside one transaction
BEGIN;
UPDATE demo_wallet SET balance = balance + 50 WHERE owner = 'Bob';
SAVEPOINT before_risky;
UPDATE demo_wallet SET balance = balance - 99999 WHERE owner = 'Carol';  -- fails
ROLLBACK TO SAVEPOINT before_risky;      -- transaction is usable again
UPDATE demo_wallet SET balance = balance - 10 WHERE owner = 'Carol';
COMMIT;
SELECT * FROM demo_wallet ORDER BY id;   -- Bob +50 and Carol -10 both kept

--------------------------------------------------------
-- LAB 3: Isolation - what can another session see? (READ COMMITTED default)
--------------------------------------------------------
-- A: BEGIN;
-- A: UPDATE demo_wallet SET balance = 0 WHERE owner = 'Carol';
-- B: SELECT balance FROM demo_wallet WHERE owner = 'Carol';   -- old value (no dirty reads)
-- B: UPDATE demo_wallet SET balance = balance + 1 WHERE owner = 'Carol';  -- BLOCKS (waits for A's row lock)
-- A: COMMIT;                         -- B's UPDATE now proceeds, using A's committed value
-- B: SELECT balance FROM demo_wallet WHERE owner = 'Carol';   -- 1, not old+1
-- Takeaways: readers don't block writers (MVCC); writers block writers on the same row.

--------------------------------------------------------
-- LAB 4: Non-repeatable read (READ COMMITTED) vs REPEATABLE READ
--------------------------------------------------------
-- Part 1 - READ COMMITTED
-- A: BEGIN;
-- A: SELECT balance FROM demo_wallet WHERE owner = 'Bob';      -- value X
-- B: UPDATE demo_wallet SET balance = balance + 100 WHERE owner = 'Bob';   -- autocommits
-- A: SELECT balance FROM demo_wallet WHERE owner = 'Bob';      -- X+100  (changed mid-transaction!)
-- A: COMMIT;
--
-- Part 2 - REPEATABLE READ (snapshot taken at first query)
-- A: BEGIN ISOLATION LEVEL REPEATABLE READ;
-- A: SELECT balance FROM demo_wallet WHERE owner = 'Bob';      -- value Y
-- B: UPDATE demo_wallet SET balance = balance + 100 WHERE owner = 'Bob';
-- A: SELECT balance FROM demo_wallet WHERE owner = 'Bob';      -- still Y
-- A: UPDATE demo_wallet SET balance = balance + 1 WHERE owner = 'Bob';
--      -> ERROR: could not serialize access due to concurrent update
--         (A's snapshot is stale; the application must ROLLBACK and RETRY)
-- A: ROLLBACK;

--------------------------------------------------------
-- LAB 5: The LOST UPDATE and three ways to fix it
--------------------------------------------------------
-- Broken read-modify-write (what naive application code does):
-- A: BEGIN;  SELECT balance FROM demo_wallet WHERE id = 1;     -- app reads, e.g. 800
-- B: BEGIN;  SELECT balance FROM demo_wallet WHERE id = 1;     -- app reads 800
-- A: UPDATE demo_wallet SET balance = 800 - 100 WHERE id = 1;  COMMIT;
-- B: UPDATE demo_wallet SET balance = 800 - 50  WHERE id = 1;  COMMIT;
--      -> final 750; A's withdrawal of 100 is LOST (should be 650).
--
-- FIX 1 - Do the arithmetic in SQL (atomic, simplest, usually best):
--      UPDATE demo_wallet SET balance = balance - 100 WHERE id = 1;
--
-- FIX 2 - Pessimistic lock: lock the row when you read it:
-- A: BEGIN;  SELECT balance FROM demo_wallet WHERE id = 1 FOR UPDATE;
-- B: BEGIN;  SELECT balance FROM demo_wallet WHERE id = 1 FOR UPDATE;   -- BLOCKS
-- A: UPDATE ... ; COMMIT;                          -- B unblocks and sees A's result
--
-- FIX 3 - Optimistic concurrency: add a version column, update only if unchanged
ALTER TABLE demo_wallet ADD COLUMN IF NOT EXISTS version int NOT NULL DEFAULT 0;
-- UPDATE demo_wallet SET balance = 700, version = version + 1
--  WHERE id = 1 AND version = 0;     -- 0 rows updated => someone else changed it; re-read & retry

--------------------------------------------------------
-- LAB 6: Deadlock
--------------------------------------------------------
-- A: BEGIN;  UPDATE demo_wallet SET balance = balance + 1 WHERE id = 1;
-- B: BEGIN;  UPDATE demo_wallet SET balance = balance + 1 WHERE id = 2;
-- A: UPDATE demo_wallet SET balance = balance + 1 WHERE id = 2;   -- waits for B
-- B: UPDATE demo_wallet SET balance = balance + 1 WHERE id = 1;   -- circular wait!
--      -> after ~1s PostgreSQL aborts one: ERROR: deadlock detected
-- A, B: ROLLBACK;
-- Prevention: always touch rows in a consistent order (e.g. ORDER BY id), keep
-- transactions short, and be ready to retry on SQLSTATE 40P01.

--------------------------------------------------------
-- LAB 7: Work queues with SKIP LOCKED
--------------------------------------------------------
DROP TABLE IF EXISTS demo_jobs;
CREATE TABLE demo_jobs (id serial PRIMARY KEY, payload text, status text DEFAULT 'new');
INSERT INTO demo_jobs (payload) SELECT 'job ' || g FROM generate_series(1,6) g;
-- A: BEGIN;
-- A: SELECT * FROM demo_jobs WHERE status='new' ORDER BY id LIMIT 2 FOR UPDATE SKIP LOCKED;
-- B: BEGIN;
-- B: SELECT * FROM demo_jobs WHERE status='new' ORDER BY id LIMIT 2 FOR UPDATE SKIP LOCKED;
--      -> B gets jobs 3 and 4, not blocked and not duplicated. This is how many
--         Postgres-backed job queues work. Then: UPDATE ... SET status='done'; COMMIT;

--------------------------------------------------------
-- LAB 8: Watch locks and blockers (run in a THIRD pane, while A/B are mid-lab)
--------------------------------------------------------
SELECT pid, state, wait_event_type, wait_event,
       pg_blocking_pids(pid) AS blocked_by,
       left(query, 60)       AS query
FROM   pg_stat_activity
WHERE  datname = current_database() AND pid <> pg_backend_pid();

SELECT l.pid, l.locktype, l.mode, l.granted, c.relname
FROM   pg_locks l LEFT JOIN pg_class c ON c.oid = l.relation
WHERE  l.pid <> pg_backend_pid() AND c.relname = 'demo_wallet';

-- Safety nets for production:
-- SET lock_timeout = '2s';                       -- give up waiting for a lock
-- SET idle_in_transaction_session_timeout = '30s'; -- kill forgotten open transactions
-- SELECT pg_cancel_backend(<pid>);  -- cancel a query;  pg_terminate_backend(<pid>) kills the session

--------------------------------------------------------
-- EXERCISES
-- 1. Write a transfer as one transaction that moves 300 from Alice to Bob and
--    fails cleanly if Alice's balance would go negative.
-- 2. Reproduce the lost update in LAB 5, then fix it with each of the 3 methods.
-- 3. Run two SERIALIZABLE transactions that each read the SUM of balances and then
--    insert a row based on it. Which one fails, and with which SQLSTATE (40001)?
-- 4. Use the Parch & Posey data safely: BEGIN; DELETE FROM web_events
--    WHERE channel = 'twitter'; SELECT count(*) ...; ROLLBACK;  - prove nothing was lost.
--------------------------------------------------------

-- CLEANUP
-- DROP TABLE IF EXISTS demo_wallet, demo_jobs;
