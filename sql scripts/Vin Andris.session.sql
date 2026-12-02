SELECT
    current_database() AS database_name,
    current_user AS username,
    version() AS postgresql_version,
    NOW() AS connection_time;


-- Sanity check: expected 4 / 50 / 351 / 6912 / 9073
SELECT 'region' AS tbl, count(*) FROM region
UNION ALL SELECT 'sales_reps', count(*) FROM sales_reps
UNION ALL SELECT 'accounts',   count(*) FROM accounts
UNION ALL SELECT 'orders',     count(*) FROM orders
UNION ALL SELECT 'web_events', count(*) FROM web_events;

-- view the tables in the database
SELECT * FROM region;
SELECT * FROM sales_reps;
SELECT * FROM accounts;
SELECT * FROM orders;
SELECT * FROM web_events;

SELECT * FROM accounts LIMIT 5;

SELECT * FROM accounts WHERE name LIKE '%A%';

SELECT count(*) FROM orders WHERE total_amt_usd BETWEEN 1000 AND 5000;
SELECT count(*) FROM orders;

--totals from the per-type columns (to show mismatched orders)
-- should return zero rows if the stored totals are correct
SELECT  id,
        standard_qty + gloss_qty + poster_qty             AS calc_qty,
        total                                             AS stored_qty,
        standard_amt_usd + gloss_amt_usd + poster_amt_usd AS calc_amt_usd,
        total_amt_usd                                     AS stored_amt_usd
FROM    orders
WHERE   total         <> standard_qty + gloss_qty + poster_qty
   OR   total_amt_usd <> standard_amt_usd + gloss_amt_usd + poster_amt_usd;

--total amounts by account
SELECT  a.name,
        COUNT(o.id)          AS order_count,
        SUM(o.total)         AS total_qty,
        SUM(o.total_amt_usd) AS total_amt_usd
FROM    accounts a
JOIN    orders o ON o.account_id = a.id
GROUP BY a.id, a.name
ORDER BY total_amt_usd DESC;

--total amounts by sales rep
SELECT  sr.name,
        COUNT(o.id)          AS order_count,
        SUM(o.total)         AS total_qty,
        SUM(o.total_amt_usd) AS total_amt_usd
FROM    sales_reps sr
JOIN    accounts a ON a.sales_rep_id = sr.id
JOIN    orders o ON o.account_id = a.id
GROUP BY sr.id, sr.name
ORDER BY total_amt_usd DESC;

-- total amounts by region
SELECT  r.name,
        COUNT(o.id)          AS order_count,
        SUM(o.total)         AS total_qty,
        SUM(o.total_amt_usd) AS total_amt_usd
FROM    region r
JOIN    sales_reps sr ON sr.region_id = r.id
JOIN    accounts a ON a.sales_rep_id = sr.id
JOIN    orders o ON o.account_id = a.id
GROUP BY r.id, r.name
ORDER BY total_amt_usd DESC;

-- Classify large and medium accounts by total amount
SELECT  a.name,
        SUM(o.total_amt_usd) AS total_amt_usd,
        CASE
            WHEN SUM(o.total_amt_usd) >= 100000 THEN 'Large'
            WHEN SUM(o.total_amt_usd) >= 50000 THEN 'Medium'
            ELSE 'Small'
        END AS account_size
FROM    accounts a
JOIN    orders o ON o.account_id = a.id
GROUP BY a.id, a.name
ORDER BY total_amt_usd DESC;

--Subqueries
-- a) Subquery used as a derived column
SELECT  a.id,
        a.name,
        (SELECT COUNT(*)
         FROM   orders o
         WHERE  o.account_id = a.id)            AS order_count,
        (SELECT COALESCE(SUM(o.total_amt_usd), 0)
         FROM   orders o
         WHERE  o.account_id = a.id)            AS lifetime_usd,
        (SELECT MAX(o.occurred_at)
         FROM   orders o
         WHERE  o.account_id = a.id)            AS last_order_at
FROM    accounts a
ORDER BY lifetime_usd DESC;

-- b) Subquery used as a derived table
SELECT  a.id AS account_idy,
        a.name AS account_name,
        o.order_count,
        o.lifetime_usd,
        ROUND(o.lifetime_usd / NULLIF(o.order_count, 0), 2) AS avg_lifetime_order_usd,
        o.last_order_at AS last_order_date
FROM    accounts a
JOIN    (
    SELECT  account_id,
            COUNT(*) AS order_count,
            COALESCE(SUM(total_amt_usd), 0) AS lifetime_usd,
            MAX(occurred_at) AS last_order_at
    FROM    orders
    GROUP BY account_id
) o ON o.account_id = a.id
ORDER BY o.lifetime_usd DESC;

-- c) Subquery used as a filtering condition
SELECT  a.id,
        a.name
FROM    accounts a
WHERE   a.id IN (
    SELECT  account_id
    FROM    orders
    GROUP BY account_id
    HAVING  SUM(total_amt_usd) >= 100000
)
ORDER BY a.name;

-- get the difference between each order's total and the average order total
SELECT  id,
        total_amt_usd,
        (SELECT ROUND(AVG(total_amt_usd), 2) FROM orders)                 AS avg_order_usd,
        total_amt_usd - (SELECT ROUND(AVG(total_amt_usd), 2) FROM orders) AS diff_from_avg
FROM    orders;

-- correlated subqueries
SELECT  o.id,
        o.account_id,
        o.total_amt_usd
FROM    orders o
WHERE   o.total_amt_usd > (
            SELECT AVG(o2.total_amt_usd)
            FROM   orders o2
            WHERE  o2.account_id = o.account_id   -- correlation
        )
ORDER BY o.account_id, o.total_amt_usd DESC;

--ranking orders by amount per account, with running totals 
SELECT  account_id,
        id AS order_id,
        occurred_at,
        total_amt_usd,
        SUM(total_amt_usd) OVER (
            PARTITION BY account_id
            ORDER BY occurred_at, id
        ) AS running_total,
        RANK() OVER (
            PARTITION BY account_id
            ORDER BY total_amt_usd DESC
        ) AS amount_rank
FROM    orders
ORDER BY account_id, occurred_at, id;

--------------------------------------------------------
-- WINDOW FUNCTIONS
--------------------------------------------------------

-- (a) Aggregates as window functions: SUM() OVER() and AVG() OVER()
SELECT  account_id,
        id,
        occurred_at,
        total_amt_usd,
        SUM(total_amt_usd) OVER ()                                   AS grand_total,       -- whole table
        SUM(total_amt_usd) OVER (PARTITION BY account_id)            AS account_total,     -- per account
        SUM(total_amt_usd) OVER (PARTITION BY account_id
                                 ORDER BY occurred_at, id)           AS running_total,     -- cumulative
        ROUND(AVG(total_amt_usd) OVER (PARTITION BY account_id), 2)  AS account_avg,
        ROUND(AVG(total_amt_usd) OVER (PARTITION BY account_id
                                       ORDER BY occurred_at, id
                                       ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 2) AS moving_avg_3
FROM    orders;

--(b) Numbering & Ranking functions: RANK() OVER() and DENSE_RANK() OVER()
SELECT  account_id,
        id,
        total_amt_usd,
        ROW_NUMBER() OVER w AS row_num,     -- 1,2,3,4  always unique
        RANK()       OVER w AS rnk,         -- 1,2,2,4  ties share rank, then gap
        DENSE_RANK() OVER w AS dense_rnk    -- 1,2,2,3  ties share rank, no gap
FROM    orders
WINDOW  w AS (PARTITION BY account_id ORDER BY total_amt_usd DESC);

-- (C) Value functions: LEAD() OVER() and LAG() OVER()
SELECT  account_id,
        occurred_at,
        total_amt_usd,
        LAG(total_amt_usd)      OVER w AS prev_amt,
        LEAD(total_amt_usd)     OVER w AS next_amt,
        LAG(total_amt_usd, 2, 0) OVER w AS two_back_default0,   -- offset 2, default 0 instead of NULL
        total_amt_usd - LAG(total_amt_usd) OVER w AS change_vs_prev,
        LEAD(occurred_at) OVER w - occurred_at    AS time_to_next_order
FROM    orders
WINDOW  w AS (PARTITION BY account_id ORDER BY occurred_at, id);

--(d) Picking the edges of a window: FIRST_VALUE() OVER() and LAST_VALUE() OVER()
SELECT  account_id,
        occurred_at,
        total_amt_usd,
        FIRST_VALUE(total_amt_usd) OVER w AS first_order_amt,
        LAST_VALUE(total_amt_usd)  OVER (
            PARTITION BY account_id
            ORDER BY occurred_at, id
            ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING
        ) AS latest_order_amt
FROM    orders
WINDOW  w AS (PARTITION BY account_id ORDER BY occurred_at, id);

--(e) Cumulative distribution functions: CUME_DIST() OVER() and PERCENT_RANK() OVER()
SELECT  id,
        account_id,
        total_amt_usd,
        RANK() OVER w                             AS rnk,
        ROUND((PERCENT_RANK() OVER w)::numeric, 4) AS pct_rank,
        ROUND((CUME_DIST()    OVER w)::numeric, 4) AS cume_dist
FROM    orders
WINDOW  w AS (ORDER BY total_amt_usd)
ORDER BY total_amt_usd;


--------------------------------------------------------
-- INDEXING
--------------------------------------------------------

-- (a) See the indexes that already exist (primary keys create one automatically)
SELECT indexname, indexdef
FROM   pg_indexes
WHERE  tablename IN ('orders', 'accounts', 'web_events');

-- (b) BEFORE: no index on orders.account_id -> expect "Seq Scan" on orders
EXPLAIN ANALYZE
SELECT id, occurred_at, total_amt_usd
FROM   orders
WHERE  account_id = 1001;

-- (c) Create a B-tree index on the foreign key used in filters and JOINs
CREATE INDEX IF NOT EXISTS idx_orders_account_id ON orders (account_id);
ANALYZE orders;   -- refresh planner statistics

-- (d) AFTER: same query -> expect "Index Scan" / "Bitmap Index Scan" and a lower cost
EXPLAIN ANALYZE
SELECT id, occurred_at, total_amt_usd
FROM   orders
WHERE  account_id = 1001;

-- (e) Composite index: equality column first, then the range/sort column
CREATE INDEX IF NOT EXISTS idx_orders_account_occurred
    ON orders (account_id, occurred_at DESC);

EXPLAIN ANALYZE
SELECT id, occurred_at, total_amt_usd
FROM   orders
WHERE  account_id = 1001
ORDER BY occurred_at DESC
LIMIT 5;                      -- the index returns rows already sorted, no Sort step

-- (f) Partial index: only index the rows you actually query (smaller + faster)
CREATE INDEX IF NOT EXISTS idx_orders_large
    ON orders (total_amt_usd)
    WHERE total_amt_usd >= 5000;

EXPLAIN ANALYZE
SELECT id, total_amt_usd FROM orders WHERE total_amt_usd >= 5000;

-- (g) Expression index: makes case-insensitive searches indexable
CREATE INDEX IF NOT EXISTS idx_accounts_lower_name ON accounts (LOWER(name));

EXPLAIN ANALYZE
SELECT * FROM accounts WHERE LOWER(name) = 'walmart';

-- (h) A leading wildcard (LIKE '%A%') can NOT use a B-tree index -> still a Seq Scan
EXPLAIN ANALYZE
SELECT * FROM accounts WHERE name LIKE '%A%';

-- (i) Index size, and cleanup
SELECT indexrelname, pg_size_pretty(pg_relation_size(indexrelid)) AS size
FROM   pg_stat_user_indexes
WHERE  relname = 'orders';

-- DROP INDEX IF EXISTS idx_orders_account_id, idx_orders_account_occurred,
--                      idx_orders_large, idx_accounts_lower_name;
