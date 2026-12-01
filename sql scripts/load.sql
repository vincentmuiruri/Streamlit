-- Load CSVs into parch_and_posey_db (client-side \copy, run from psql).
-- Run in a terminal with psql (not a VS Code SQL extension):
--   psql -U postgres -d parch_and_posey_db -f "sql scripts/load.sql"
-- Edit the CSV paths below if the files move (\copy does not expand variables).
-- Order matters: parents before children (foreign keys).

-- \copy region     FROM 'C:/Users/Vincent/Downloads/parch_and_posey/region.csv'     WITH (FORMAT csv, HEADER true)
-- \copy sales_reps FROM 'C:/Users/Vincent/Downloads/parch_and_posey/sales_reps.csv' WITH (FORMAT csv, HEADER true)
-- \copy accounts   FROM 'C:/Users/Vincent/Downloads/parch_and_posey/accounts.csv'   WITH (FORMAT csv, HEADER true)
-- \copy orders     FROM 'C:/Users/Vincent/Downloads/parch_and_posey/orders.csv'     WITH (FORMAT csv, HEADER true)
-- \copy web_events FROM 'C:/Users/Vincent/Downloads/parch_and_posey/web_events.csv' WITH (FORMAT csv, HEADER true)

-- Sanity check: expected 4 / 50 / 351 / 6912 / 9073
SELECT 'region' AS tbl, count(*) FROM region
UNION ALL SELECT 'sales_reps', count(*) FROM sales_reps
UNION ALL SELECT 'accounts',   count(*) FROM accounts
UNION ALL SELECT 'orders',     count(*) FROM orders
UNION ALL SELECT 'web_events', count(*) FROM web_events;