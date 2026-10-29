# Intuit Competitor Spend — Snowflake SQL Transform

Produces `INTUIT_COMPETITOR_DATA_ADJUSTED` from two input tables entirely
inside Snowflake. No Python or local environment required.

## Input / Output

| Role        | Table                              |
|-------------|------------------------------------|
| Input       | `INTUIT_DATA_UNION_FY27`           |
| Input       | `INTUIT_COMPETITOR_DATA`           |
| **Output**  | `INTUIT_COMPETITOR_DATA_ADJUSTED`  |

## How to Run

Open a **single** Snowflake worksheet and run these in order:

```
1.  00_config.sql            ← edit DATABASE / SCHEMA / WAREHOUSE first
2.  01_stack_actuals.sql     ← creates STG_ACTUALS_STACKED
3.  02_rolling_factors.sql   ← creates STG_ROLLING_FACTORS
4.  03_build_adjusted.sql    ← creates INTUIT_COMPETITOR_DATA_ADJUSTED
5.  04_verify.sql            ← all 6 checks must return PASS
6.  05_cleanup.sql           ← optional: drops staging tables
```

**Important:** Session variables from `00_config.sql` only persist within one
worksheet session. If you open a new worksheet, re-run `00_config.sql` first.

## Before First Run

1. Confirm your Snowflake role has `SELECT` on both input tables and
   `CREATE TABLE` on the target schema.
2. Open `00_config.sql` and set the correct `USE DATABASE`, `USE SCHEMA`,
   and `USE WAREHOUSE` values.
3. Verify input tables exist and have data.

## Refresh

Re-run all scripts (00 → 04) whenever the input tables are updated.
The output is a full replace, not incremental.

## Required Privileges

| Privilege      | On                          |
|----------------|-----------------------------|
| `SELECT`       | `INTUIT_DATA_UNION_FY27`    |
| `SELECT`       | `INTUIT_COMPETITOR_DATA`    |
| `CREATE TABLE` | Target schema               |
| `USAGE`        | Warehouse                   |
