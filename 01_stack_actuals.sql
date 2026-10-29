-- ============================================================
-- 01_stack_actuals.sql
-- Stack UK QuickBooks invoiced actuals into the tracker channel
-- schema: one row per month × tracker channel.
--
-- Reads:  INTUIT_DATA_UNION_FY27
-- Writes: STG_ACTUALS_STACKED
-- ============================================================

USE WAREHOUSE INIUK_INTUIT_UK;
USE SCHEMA GR_KINESSO.INIUK_INTUIT_UK;
SET M2_PRODUCT = 'QuickBooks';
SET M2_COUNTRY = 'UK';

CREATE OR REPLACE TABLE STG_ACTUALS_STACKED AS
WITH raw_filtered AS (
    SELECT
        PRODUCT,
        COUNTRY,
        TRY_TO_DATE(DATE)    AS RAW_DATE,
        TRY_TO_DATE(MONTH)   AS RAW_MONTH,
        SOURCE,
        TRIM(CHANNEL)        AS CHANNEL,
        TRIM(PLATFORM)       AS PLATFORM,
        COALESCE(TRY_TO_DOUBLE(TO_VARCHAR(MEDIA_SPEND)), 0) AS MEDIA_SPEND,
        TRY_TO_DOUBLE(TO_VARCHAR(IMPRESSIONS)) AS IMPRESSIONS,
        PUBLISHER
    FROM INTUIT_DATA_UNION_FY27
    WHERE PRODUCT = $M2_PRODUCT
      AND COUNTRY = $M2_COUNTRY
      AND COALESCE(TRY_TO_DOUBLE(TO_VARCHAR(MEDIA_SPEND)), 0) <> 0
),

channel_mapped AS (
    SELECT
        *,
        CASE
            WHEN CHANNEL IN ('Paid Search', 'In App')                THEN 'Digital'
            WHEN CHANNEL = 'Paid Social'                             THEN 'Social'
            WHEN CHANNEL IN ('Programmatic', 'Content Syndication')  THEN 'Display'
            WHEN CHANNEL = 'BVOD'                                    THEN 'Video'
            WHEN CHANNEL = 'Radio'                                   THEN 'Radio'
            ELSE 'Unclassified'
        END AS TRACKER_CHANNEL,
        COALESCE(
            DATE_TRUNC('MONTH', RAW_MONTH),
            DATE_TRUNC('MONTH', RAW_DATE)
        ) AS MONTH_DATE
    FROM raw_filtered
)

SELECT
    MONTH_DATE                                                          AS DATE,
    YEAR(MONTH_DATE)::VARCHAR || 'Q' || QUARTER(MONTH_DATE)::VARCHAR    AS Q,
    TRACKER_CHANNEL                                                     AS CHANNEL,
    'QuickBooks'                                                        AS ADVERTISER,
    $M2_PRODUCT                                                         AS PRODUCT,
    'Intuit Actuals'                                                    AS SOURCE,
    SUM(MEDIA_SPEND)                                                    AS SPEND,
    SUM(IMPRESSIONS)                                                    AS IMPRESSIONS,
    COUNT(DISTINCT PUBLISHER)                                           AS PUBLISHERS
FROM channel_mapped
WHERE MONTH_DATE IS NOT NULL
  AND MEDIA_SPEND <> 0
GROUP BY MONTH_DATE, TRACKER_CHANNEL
ORDER BY MONTH_DATE, TRACKER_CHANNEL;

-- ── Quick QA ────────────────────────────────────────────────
SELECT CHANNEL,
       COUNT(*)      AS MONTHS,
       ROUND(SUM(SPEND), 0) AS TOTAL_SPEND
FROM STG_ACTUALS_STACKED
GROUP BY CHANNEL
ORDER BY TOTAL_SPEND DESC;
