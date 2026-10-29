-- ============================================================
-- 05_cleanup.sql (OPTIONAL)
-- Drop staging tables after the pipeline completes.
-- Only run this after 04_verify.sql passes all checks.
-- ============================================================

USE SCHEMA GR_KINESSO.INIUK_INTUIT_UK;

DROP TABLE IF EXISTS GR_KINESSO.INIUK_INTUIT_UK.STG_ACTUALS_STACKED;
DROP TABLE IF EXISTS GR_KINESSO.INIUK_INTUIT_UK.STG_ROLLING_FACTORS;
