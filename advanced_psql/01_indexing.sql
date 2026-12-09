--------------------------------------------------------
-- MODULE 1: INDEXING & QUERY OPTIMIZATION
-- Database: "parch_&_posey_db"   (note the quotes: the name contains &)
-- Run one block at a time in VS Code (select it, then run the selection).
-- In psql:  \c "parch_&_posey_db"      and      \timing on
--------------------------------------------------------

--------------------------------------------------------
-- STEP 0: Know your data (always do this before tuning)
--------------------------------------------------------
SELECT relname AS table_name, n_live_tup AS approx_rows,
       pg_size_pretty(pg_total_relation_size(relid)) AS total_size
FROM   pg_stat_user_tables
ORDER  BY n_live_tup DESC;

-- IMPORTANT: Parch & Posey is small (orders ~7k rows, accounts ~350).
-- On tiny tables PostgreSQL often PREFERS a Seq Scan even when an index exists,
-- because reading ~60 pages sequentially is cheaper than hopping through an index.
-- That is the planner being right, not broken. Step 8 scales the data up so you
-- can see the dramatic differences. Steps 1-7 teach the mechanics.

--------------------------------------------------------
-- HOW TO READ EXPLAIN (cheat sheet)
--   Seq Scan          reads the whole table
--   Index Scan        walks the index, then fetches matching rows from the table
--   Bitmap Index/Heap Scan  index collects row locations, table is read in page order
--                     (typical when many rows match)
--   Index Only Scan   answered from the index alone (needs a "covering" index)
--   cost=a..b         planner's estimate (a = startup, b = total); unitless
--   rows=             estimated rows; compare to "actual ... rows=" -> big gaps = stale stats
--   Buffers: shared hit/read   pages from cache vs disk
-- Prefer:  EXPLAIN (ANALYZE, BUFFERS)
-- WARNING: ANALYZE really EXECUTES the query. For INSERT/UPDATE/DELETE wrap in
--          BEGIN; ... ROLLBACK;
--------------------------------------------------------

--------------------------------------------------------
-- STEP 1 (a): See the indexes that already exist
--------------------------------------------------------
SELECT indexname, indexdef
FROM   pg_indexes
WHERE  tablename IN ('orders', 'accounts', 'web_events');
-- Expect: the *_pkey indexes (primary keys create a unique B-tree automatically).
-- Foreign keys (orders.account_id etc.) do NOT get an index automatically.

--------------------------------------------------------
-- STEP 2 (b): BEFORE - no index on orders.account_id
--------------------------------------------------------
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, occurred_at, total_amt_usd
FROM   orders
WHERE  account_id = 1001;
-- Look for: Seq Scan on orders, "Rows Removed by Filter" (rows read then thrown away),
-- Execution Time. Write the numbers down.

--------------------------------------------------------
-- STEP 3 (c): Create a B-tree index on the foreign key
--------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_orders_account_id ON orders (account_id);
ANALYZE orders;   -- refresh planner statistics

--------------------------------------------------------
-- STEP 3 (d): AFTER - same query
--------------------------------------------------------
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, occurred_at, total_amt_usd
FROM   orders
WHERE  account_id = 1001;
-- Expect: Index Scan or Bitmap Index Scan + lower cost / fewer buffers.
-- Still Seq Scan? The table is tiny. Force the comparison:
SET enable_seqscan = off;      -- session-only; for learning, never in production
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, occurred_at, total_amt_usd FROM orders WHERE account_id = 1001;
RESET enable_seqscan;
-- Compare cost and actual time of the forced-index plan vs the planner's own choice.

--------------------------------------------------------
-- STEP 4 (e): Composite index - equality column first, then range/sort column
--------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_orders_account_occurred
    ON orders (account_id, occurred_at DESC);
ANALYZE orders;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id, occurred_at, total_amt_usd
FROM   orders
WHERE  account_id = 1001
ORDER  BY occurred_at DESC
LIMIT  5;
-- The index already returns rows sorted -> no "Sort" node, and LIMIT can stop early.
--
-- Column-order rule: equality columns first, then the range/ORDER BY column.
-- (account_id, occurred_at) serves:  WHERE account_id = ?            (leftmost prefix)
--                                    WHERE account_id = ? AND occurred_at > ?
-- It does NOT serve:                 WHERE occurred_at > ?           (alone)
--
-- Redundancy check: this composite index also covers plain "account_id = ?" lookups,
-- so idx_orders_account_id is now largely redundant. Extra indexes slow every
-- INSERT/UPDATE and waste space. Proof it's redundant -> compare sizes in Step 8 (i).

--------------------------------------------------------
-- STEP 5 (f): Partial index - only index rows you actually query
--------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_orders_large
    ON orders (total_amt_usd)
    WHERE total_amt_usd >= 5000;
ANALYZE orders;

EXPLAIN (ANALYZE, BUFFERS)
SELECT id, total_amt_usd FROM orders WHERE total_amt_usd >= 5000;
-- Still a Seq Scan? A partial index only wins when the predicate is SELECTIVE.
-- Check what fraction of rows qualifies, then try a rarer threshold (e.g. 15000):
SELECT count(*) FILTER (WHERE total_amt_usd >= 5000)  AS rows_ge_5000,
       count(*) FILTER (WHERE total_amt_usd >= 15000) AS rows_ge_15000,
       count(*)                                       AS all_rows
FROM   orders;
-- If a big share of the table matches, the planner (rightly) scans the table instead.
-- A good partial-index target is a small, frequently-queried slice. Rule of thumb:
-- below ~5-10% of rows is where indexes start to pay off.
-- The query predicate must also imply the index predicate. Try >= 3000: the partial
-- index cannot be used, because it doesn't contain those rows.
EXPLAIN SELECT id, total_amt_usd FROM orders WHERE total_amt_usd >= 3000;

--------------------------------------------------------
-- STEP 6 (g): Expression index - makes case-insensitive search indexable
--------------------------------------------------------
-- First see the problem: a plain index on name is useless for LOWER(name) = ...
EXPLAIN SELECT * FROM accounts WHERE LOWER(name) = 'walmart';

CREATE INDEX IF NOT EXISTS idx_accounts_lower_name ON accounts (LOWER(name));
ANALYZE accounts;

SET enable_seqscan = off;     -- accounts is tiny; force the planner to show the option
EXPLAIN ANALYZE SELECT * FROM accounts WHERE LOWER(name) = 'walmart';
RESET enable_seqscan;
-- Rule: the query must use the SAME expression as the index definition.

--------------------------------------------------------
-- STEP 7 (h): Leading wildcard defeats a B-tree
--------------------------------------------------------
EXPLAIN ANALYZE SELECT * FROM accounts WHERE name LIKE '%A%';
-- Seq Scan, always: a B-tree is sorted from the left, so '%x' has no starting point.
-- 'Wal%' (trailing wildcard) CAN use a B-tree if it was built with text_pattern_ops
-- or the DB uses the C collation:
CREATE INDEX IF NOT EXISTS idx_accounts_name_prefix ON accounts (name text_pattern_ops);
SET enable_seqscan = off;
EXPLAIN SELECT * FROM accounts WHERE name LIKE 'Wal%';
RESET enable_seqscan;

-- The real fix for '%mart%' searches: a trigram GIN index (pg_trgm extension).
-- (needs CREATE privilege; pg_trgm ships with PostgreSQL's contrib modules)
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE INDEX IF NOT EXISTS idx_accounts_name_trgm ON accounts USING gin (name gin_trgm_ops);
SET enable_seqscan = off;
EXPLAIN SELECT * FROM accounts WHERE name ILIKE '%mart%';
RESET enable_seqscan;

--------------------------------------------------------
-- STEP 8 (i): Index size, usage, and cleanup candidates
--------------------------------------------------------
SELECT indexrelname,
       pg_size_pretty(pg_relation_size(indexrelid)) AS size,
       idx_scan                                     AS times_used
FROM   pg_stat_user_indexes
WHERE  relname = 'orders';
-- idx_scan = 0 after a long time in production => candidate to DROP.

-- Foreign-key columns with no supporting index (empty if your DB declares no FKs):
SELECT c.conrelid::regclass AS table_name, a.attname AS fk_column, c.conname
FROM   pg_constraint c
JOIN   pg_attribute  a ON a.attrelid = c.conrelid AND a.attnum = ANY (c.conkey)
WHERE  c.contype = 'f'
  AND  NOT EXISTS (SELECT 1 FROM pg_index i
                   WHERE i.indrelid = c.conrelid AND i.indkey[0] = a.attnum);

--------------------------------------------------------
-- STEP 9: SEE THE REAL EFFECT - scale the data to ~2 million rows
-- (a scratch copy; your real tables are untouched)
--------------------------------------------------------
DROP TABLE IF EXISTS orders_big;
CREATE TABLE orders_big AS
SELECT row_number() OVER ()::bigint                 AS id,
       o.account_id,
       o.occurred_at + (g % 3650) * interval '1 hour' AS occurred_at,
       o.total_amt_usd
FROM   orders o
CROSS  JOIN generate_series(1, 300) g;
ANALYZE orders_big;
SELECT count(*), pg_size_pretty(pg_relation_size('orders_big')) FROM orders_big;

-- BEFORE
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, occurred_at, total_amt_usd FROM orders_big WHERE account_id = 1001;

CREATE INDEX idx_big_account_occurred ON orders_big (account_id, occurred_at DESC);
ANALYZE orders_big;

-- AFTER
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, occurred_at, total_amt_usd FROM orders_big WHERE account_id = 1001;

-- Top-N per account: sorted straight from the index
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, occurred_at, total_amt_usd
FROM   orders_big WHERE account_id = 1001
ORDER  BY occurred_at DESC LIMIT 5;

-- Covering index: INCLUDE lets PostgreSQL answer from the index alone
CREATE INDEX idx_big_cover ON orders_big (account_id) INCLUDE (total_amt_usd);
VACUUM ANALYZE orders_big;   -- sets the visibility map that Index Only Scan relies on
EXPLAIN (ANALYZE, BUFFERS)
SELECT account_id, SUM(total_amt_usd) FROM orders_big WHERE account_id = 1001 GROUP BY account_id;
-- Look for "Index Only Scan" and "Heap Fetches: 0".

-- The write cost of indexes: time a bulk update with and without indexes.
-- (UPDATE touches every index that contains a changed column. This rewrites 2M rows,
-- so expect it to take several seconds. Then drop idx_big_* and run it again.)
BEGIN;
EXPLAIN ANALYZE UPDATE orders_big SET total_amt_usd = total_amt_usd * 1.01;
ROLLBACK;

--------------------------------------------------------
-- STEP 10: QUERY OPTIMIZATION PATTERNS
--------------------------------------------------------

-- (1) Make predicates "sargable": don't wrap the indexed column in a function.
CREATE INDEX IF NOT EXISTS idx_big_occurred ON orders_big (occurred_at);
ANALYZE orders_big;
-- BAD: function on the column -> index unusable (full scan, evaluates the function per row)
EXPLAIN ANALYZE SELECT count(*) FROM orders_big
WHERE  date_trunc('month', occurred_at) = '2016-12-01';
-- GOOD: range on the raw column -> Index/Bitmap scan on idx_big_occurred
EXPLAIN ANALYZE SELECT count(*) FROM orders_big
WHERE  occurred_at >= '2016-12-01' AND occurred_at < '2017-01-01';
-- (If the planner still scans: the month matches too many rows. Pick a single week.)

-- (2) Select only the columns you need (enables Index Only Scans, less I/O).
-- Avoid SELECT * in application code.

-- (3) Join path: revenue by region (accounts -> sales_reps -> region)
EXPLAIN (ANALYZE, BUFFERS)
SELECT r.name AS region, SUM(o.total_amt_usd) AS revenue
FROM   orders o
JOIN   accounts   a ON a.id = o.account_id
JOIN   sales_reps s ON s.id = a.sales_rep_id
JOIN   region     r ON r.id = s.region_id
GROUP  BY r.name
ORDER  BY revenue DESC;
-- Read bottom-up. Which join method (Hash Join / Nested Loop / Merge Join)? Why?

-- (4) Filter early: aggregate first, join after, when the aggregate is selective.
EXPLAIN (ANALYZE, BUFFERS)
SELECT a.name, t.revenue
FROM   (SELECT account_id, SUM(total_amt_usd) AS revenue
        FROM orders GROUP BY account_id) t
JOIN   accounts a ON a.id = t.account_id
ORDER  BY t.revenue DESC LIMIT 10;

-- (5) Stale statistics: compare estimated vs actual rows after a big change.
SELECT relname, last_analyze, last_autoanalyze, n_mod_since_analyze
FROM   pg_stat_user_tables WHERE relname IN ('orders','orders_big');

--------------------------------------------------------
-- EXERCISES (try before looking anything up)
-- 1. web_events has account_id, occurred_at, channel. Write the query "latest 10
--    events for account 1001 on channel 'facebook'" and design the best index.
--    Does (account_id, channel, occurred_at DESC) beat (account_id, occurred_at DESC)?
-- 2. Create a partial index for only channel = 'direct'. When is it used?
-- 3. Find an index in this DB with idx_scan = 0. Should it be dropped?
-- 4. Rewrite:  WHERE id IN (SELECT account_id FROM orders WHERE total_amt_usd > 5000)
--    using EXISTS and compare plans.
-- 5. Why does a 2-column index (a, b) not help "WHERE b = ?"? Prove it with EXPLAIN.
--------------------------------------------------------

--------------------------------------------------------
-- CLEANUP
--------------------------------------------------------
-- DROP TABLE IF EXISTS orders_big;
-- DROP INDEX IF EXISTS idx_orders_account_id, idx_orders_account_occurred,
--                      idx_orders_large, idx_accounts_lower_name,
--                      idx_accounts_name_prefix, idx_accounts_name_trgm;
