-- Parch & Posey schema for PostgreSQL
-- This script creates the database schema for the Parch & Posey database, including tables, relationships, and constraints.

DROP TABLE IF EXISTS web_events, orders, accounts, sales_reps, region CASCADE;


CREATE TABLE region (
    id    INTEGER      PRIMARY KEY,
    name  VARCHAR(50)  NOT NULL UNIQUE
);

CREATE TABLE sales_reps (
    id         INTEGER      PRIMARY KEY,
    name       VARCHAR(100) NOT NULL,
    region_id  INTEGER      NOT NULL REFERENCES region (id)
);

CREATE TABLE accounts (
    id            INTEGER          PRIMARY KEY,
    name          VARCHAR(150)     NOT NULL,
    website       VARCHAR(200),
    lat           DOUBLE PRECISION,
    long          DOUBLE PRECISION,
    primary_poc   VARCHAR(100),
    sales_rep_id  INTEGER          NOT NULL REFERENCES sales_reps (id)
);

CREATE TABLE orders (
    id                INTEGER        PRIMARY KEY,
    account_id        INTEGER        NOT NULL REFERENCES accounts (id),
    occurred_at       TIMESTAMP      NOT NULL,
    standard_qty      INTEGER        NOT NULL DEFAULT 0,
    gloss_qty         INTEGER        NOT NULL DEFAULT 0,
    poster_qty        INTEGER        NOT NULL DEFAULT 0,
    total             INTEGER        NOT NULL DEFAULT 0,
    standard_amt_usd  NUMERIC(12,2)  NOT NULL DEFAULT 0,
    gloss_amt_usd     NUMERIC(12,2)  NOT NULL DEFAULT 0,
    poster_amt_usd    NUMERIC(12,2)  NOT NULL DEFAULT 0,
    total_amt_usd     NUMERIC(12,2)  NOT NULL DEFAULT 0
);

CREATE TABLE web_events (
    id           INTEGER      PRIMARY KEY,
    account_id   INTEGER      NOT NULL REFERENCES accounts (id),
    occurred_at  TIMESTAMP    NOT NULL,
    channel      VARCHAR(20)  NOT NULL
);

-- Indexes on foreign keys (Postgres doesn't create these automatically)
CREATE INDEX idx_sales_reps_region   ON sales_reps (region_id);
CREATE INDEX idx_accounts_sales_rep  ON accounts (sales_rep_id);
CREATE INDEX idx_orders_account      ON orders (account_id);
CREATE INDEX idx_orders_occurred_at  ON orders (occurred_at);
CREATE INDEX idx_web_events_account  ON web_events (account_id);