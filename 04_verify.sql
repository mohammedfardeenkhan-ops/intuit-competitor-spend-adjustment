-- ============================================================
-- 04_verify.sql
-- Validation queries — run after 03_build_adjusted.sql.
-- Each query returns PASS or FAIL. All must pass.
-- ============================================================

-- Context + parameters (mirrors 00_config.sql so this file runs standalone)
USE WAREHOUSE INIUK_INTUIT_UK;
USE SCHEMA GR_KINESSO.INIUK_INTUIT_UK;
SET M2_PRODUCT     = 'QuickBooks';
SET M2_COUNTRY     = 'UK';
SET M2_INERT_SEEDS = 2;

-- ═══ 1. Stacking conserves UK QuickBooks actual spend ═══════
SELECT
    '1. stacking conserves actual spend' AS CHECK_NAME,
    IFF(ABS(stacked - source) < 1, 'PASS', 'FAIL') AS RESULT,
    ROUND(stacked, 0) AS stacked_total,
    ROUND(source, 0)  AS source_total,
    ROUND(ABS(stacked - source), 2) AS diff
FROM (SELECT SUM(SPEND) AS stacked FROM STG_ACTUALS_STACKED) st,
     (SELECT SUM(COALESCE(TRY_TO_DOUBLE(TO_VARCHAR(MEDIA_SPEND)), 0)) AS source
      FROM INTUIT_DATA_UNION_FY27
      WHERE PRODUCT = $M2_PRODUCT AND COUNTRY = $M2_COUNTRY
        AND COALESCE(TRY_TO_DOUBLE(TO_VARCHAR(MEDIA_SPEND)), 0) <> 0) src;


-- ═══ 2. Output schema matches the 11-column contract ═══════
SELECT
    '2. output schema matches contract' AS CHECK_NAME,
    IFF(cols = 'ADVERTISER,PRODUCT,DATE,CHANNEL,SOURCE,SPEND,ADJUSTED_SPEND,'
             || 'CORRECTED_ADJUSTED_SPEND,ACTUAL_SPENDS,IMPRESSIONS,PUBLISHERS',
        'PASS', 'FAIL') AS RESULT,
    cols
FROM (
    SELECT LISTAGG(COLUMN_NAME, ',') WITHIN GROUP (ORDER BY ORDINAL_POSITION) AS cols
    FROM INFORMATION_SCHEMA.COLUMNS
    WHERE TABLE_NAME   = 'INTUIT_COMPETITOR_DATA_ADJUSTED'
      AND TABLE_SCHEMA = CURRENT_SCHEMA()
);


-- ═══ 3. No negative CORRECTED_ADJUSTED_SPEND ════════════════
SELECT
    '3. no negative CORRECTED_ADJUSTED_SPEND' AS CHECK_NAME,
    IFF(min_val >= -0.000001, 'PASS', 'FAIL') AS RESULT,
    ROUND(min_val, 6) AS min_value
FROM (
    SELECT MIN(COALESCE(CORRECTED_ADJUSTED_SPEND, 0)) AS min_val
    FROM INTUIT_COMPETITOR_DATA_ADJUSTED
);


-- ═══ 4. QB Digital corrected ≈ invoiced actual ══════════════
SELECT
    '4. QB Digital corrected == invoiced' AS CHECK_NAME,
    IFF(ABS(corrected - invoiced) < 1, 'PASS', 'FAIL') AS RESULT,
    ROUND(corrected, 0) AS corrected_total,
    ROUND(invoiced, 0)  AS invoiced_total,
    ROUND(ABS(corrected - invoiced), 2) AS diff
FROM (
    SELECT SUM(CORRECTED_ADJUSTED_SPEND) AS corrected
    FROM INTUIT_COMPETITOR_DATA_ADJUSTED
    WHERE ADVERTISER = 'QuickBooks' AND CHANNEL = 'Digital'
) corr,
(
    SELECT SUM(s.SPEND) AS invoiced
    FROM STG_ACTUALS_STACKED s
    WHERE s.CHANNEL = 'Digital'
      AND s.Q >= (
          SELECT COALESCE(
              (SELECT Q FROM (
                  SELECT Q, ROW_NUMBER() OVER (ORDER BY Q) AS rn
                  FROM (SELECT DISTINCT Q FROM STG_ROLLING_FACTORS)
              ) WHERE rn = $M2_INERT_SEEDS + 1),
              (SELECT MIN(Q) FROM STG_ROLLING_FACTORS)
          )
      )
      AND s.DATE >= (SELECT MIN(TRY_TO_DATE(DATE)) FROM INTUIT_COMPETITOR_DATA)
      AND s.DATE <= (SELECT LAST_DAY(MAX(TRY_TO_DATE(DATE))) FROM INTUIT_COMPETITOR_DATA)
) inv;


-- ═══ 5. Capped channels never exceed Digital factor ═════════
SELECT
    '5. capped channels <= Digital factor' AS CHECK_NAME,
    IFF(violations = 0, 'PASS', 'FAIL') AS RESULT,
    violations
FROM (
    SELECT COUNT(*) AS violations
    FROM STG_ROLLING_FACTORS f
    JOIN (SELECT Q, blended_factor AS digital_f
          FROM STG_ROLLING_FACTORS WHERE CHANNEL = 'Digital') d
        ON f.Q = d.Q
    WHERE f.CHANNEL IN ('Display', 'Video')
      AND f.capped = TRUE
      AND f.blended_factor > d.digital_f + 0.000000001
);


-- ═══ 6. Seed quarters excluded from output ══════════════════
SELECT
    '6. seed quarters excluded' AS CHECK_NAME,
    IFF(cnt = 0, 'PASS', 'FAIL') AS RESULT,
    cnt AS rows_before_start
FROM (
    SELECT COUNT(*) AS cnt
    FROM INTUIT_COMPETITOR_DATA_ADJUSTED
    WHERE YEAR(DATE)::VARCHAR || 'Q' || QUARTER(DATE)::VARCHAR < (
        SELECT COALESCE(
            (SELECT Q FROM (
                SELECT Q, ROW_NUMBER() OVER (ORDER BY Q) AS rn
                FROM (SELECT DISTINCT Q FROM STG_ROLLING_FACTORS)
            ) WHERE rn = $M2_INERT_SEEDS + 1),
            (SELECT MIN(Q) FROM STG_ROLLING_FACTORS)
        )
    )
);


-- ═══ 7. Summary ═════════════════════════════════════════════
SELECT '── TOTALS BY ADVERTISER ($m) ──' AS SECTION;

SELECT
    ADVERTISER,
    ROUND(SUM(ACTUAL_SPENDS) / 1e6, 2)            AS ACTUAL_M,
    ROUND(SUM(SPEND) / 1e6, 2)                     AS SPEND_M,
    ROUND(SUM(ADJUSTED_SPEND) / 1e6, 2)            AS ADJ_SPEND_M,
    ROUND(SUM(CORRECTED_ADJUSTED_SPEND) / 1e6, 2)  AS CORRECTED_M
FROM INTUIT_COMPETITOR_DATA_ADJUSTED
GROUP BY ADVERTISER
ORDER BY CORRECTED_M DESC;

SELECT '── QB BY CHANNEL ($m) ──' AS SECTION;

SELECT
    CHANNEL,
    ROUND(SUM(ACTUAL_SPENDS) / 1e6, 3)            AS ACTUAL_M,
    ROUND(SUM(SPEND) / 1e6, 3)                     AS SPEND_M,
    ROUND(SUM(ADJUSTED_SPEND) / 1e6, 3)            AS ADJ_SPEND_M,
    ROUND(SUM(CORRECTED_ADJUSTED_SPEND) / 1e6, 3)  AS CORRECTED_M
FROM INTUIT_COMPETITOR_DATA_ADJUSTED
WHERE ADVERTISER = 'QuickBooks'
GROUP BY CHANNEL
ORDER BY CORRECTED_M DESC;
