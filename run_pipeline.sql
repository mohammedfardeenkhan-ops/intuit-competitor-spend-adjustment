-- ============================================================
-- Intuit Competitor Spend Adjustment
-- Main pipeline orchestrator
-- ============================================================

EXECUTE IMMEDIATE FROM
@GR_KINESSO.INIUK_INTUIT_UK.INTUIT_COMPETITOR_SQL_STAGE/00_config.sql;

EXECUTE IMMEDIATE FROM
@GR_KINESSO.INIUK_INTUIT_UK.INTUIT_COMPETITOR_SQL_STAGE/01_stack_actuals.sql;

EXECUTE IMMEDIATE FROM
@GR_KINESSO.INIUK_INTUIT_UK.INTUIT_COMPETITOR_SQL_STAGE/02_rolling_factors.sql;

EXECUTE IMMEDIATE FROM
@GR_KINESSO.INIUK_INTUIT_UK.INTUIT_COMPETITOR_SQL_STAGE/03_build_adjusted.sql;

EXECUTE IMMEDIATE FROM
@GR_KINESSO.INIUK_INTUIT_UK.INTUIT_COMPETITOR_SQL_STAGE/04_verify.sql;