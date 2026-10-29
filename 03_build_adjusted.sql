-- ============================================================
-- 03_build_adjusted.sql
-- Apply rolling factors and produce the final output table.
--
-- Steps:
--   1. Fill missing ADJUSTED_SPEND with offline multipliers
--   2. Apply rolling factors  →  CORRECTED_ADJUSTED_SPEND
--   3. Override QB Digital with invoiced actuals
--   4. Append orphan invoice months and Unclassified spend
--   5. Join ACTUAL_SPENDS from invoices
--   6. Drop inert seed quarters
--
-- Reads:  INTUIT_COMPETITOR_DATA, STG_ACTUALS_STACKED,
--         STG_ROLLING_FACTORS
-- Writes: INTUIT_COMPETITOR_DATA_ADJUSTED
-- ============================================================

-- Context + parameters (mirrors 00_config.sql so this file runs standalone)
USE WAREHOUSE INIUK_INTUIT_UK;
USE SCHEMA GR_KINESSO.INIUK_INTUIT_UK;
SET M2_PRODUCT           = 'QuickBooks';
SET M2_INERT_SEEDS       = 2;
SET M2_SCALE_COMPETITORS = 1;
SET M2_WINDOW_START      = '';
SET M2_WINDOW_STOP       = '';

CREATE OR REPLACE TABLE INTUIT_COMPETITOR_DATA_ADJUSTED AS
WITH
-- ── Window bounds (auto-derived or overridden) ──────────────
window_bounds AS (
    SELECT
        CASE WHEN $M2_WINDOW_START != ''
             THEN TRY_TO_DATE($M2_WINDOW_START)
             ELSE MIN(TRY_TO_DATE(DATE))
        END AS w_start,
        CASE WHEN $M2_WINDOW_STOP != ''
             THEN TRY_TO_DATE($M2_WINDOW_STOP)
             ELSE LAST_DAY(MAX(TRY_TO_DATE(DATE)))
        END AS w_stop
    FROM INTUIT_COMPETITOR_DATA
    WHERE TRY_TO_DATE(DATE) IS NOT NULL
),

-- ── Rolling start quarter (skip first INERT_SEED_QUARTERS) ─
overlap_ranked AS (
    SELECT Q, ROW_NUMBER() OVER (ORDER BY Q) AS rn
    FROM (SELECT DISTINCT Q FROM STG_ROLLING_FACTORS)
),
rolling_start AS (
    SELECT COALESCE(
        (SELECT Q FROM overlap_ranked WHERE rn = $M2_INERT_SEEDS + 1),
        (SELECT MIN(Q) FROM overlap_ranked)
    ) AS start_q
),

-- ── Prepare competitor data ─────────────────────────────────
competitor AS (
    SELECT
        ADVERTISER,
        PRODUCT,
        TRY_TO_DATE(DATE) AS DATE,
        YEAR(TRY_TO_DATE(DATE))::VARCHAR || 'Q' || QUARTER(TRY_TO_DATE(DATE))::VARCHAR AS Q,
        CHANNEL,
        SOURCE,
        COALESCE(TRY_TO_DOUBLE(TO_VARCHAR(SPEND)), 0) AS SPEND,
        COALESCE(
            TRY_TO_DOUBLE(TO_VARCHAR(ADJUSTED_SPEND)),
            COALESCE(TRY_TO_DOUBLE(TO_VARCHAR(SPEND)), 0)
              * CASE CHANNEL
                    WHEN 'TV'          THEN 0.8164
                    WHEN 'Radio'       THEN 0.6963
                    WHEN 'Outdoor'     THEN 0.8000
                    WHEN 'Press'       THEN 1.4000
                    WHEN 'Direct Mail' THEN 1.0000
                    ELSE 1.0
                END
        ) AS ADJUSTED_SPEND,
        TRY_TO_DOUBLE(TO_VARCHAR(IMPRESSIONS)) AS IMPRESSIONS,
        TRY_TO_DOUBLE(TO_VARCHAR(PUBLISHERS))  AS PUBLISHERS
    FROM INTUIT_COMPETITOR_DATA
),

-- ── Apply factors ───────────────────────────────────────────
factored AS (
    SELECT
        c.ADVERTISER, c.PRODUCT, c.DATE, c.Q, c.CHANNEL, c.SOURCE,
        c.SPEND, c.ADJUSTED_SPEND, c.IMPRESSIONS, c.PUBLISHERS,

        CASE
            WHEN c.CHANNEL IN ('TV','Radio','Outdoor','Press','Direct Mail')
                THEN 1.0
            WHEN f.blended_factor IS NULL THEN NULL
            WHEN c.ADVERTISER != 'QuickBooks' AND $M2_SCALE_COMPETITORS = 0
                THEN NULL
            ELSE f.blended_factor
        END AS CORRECTION_FACTOR,

        CASE
            WHEN c.CHANNEL IN ('TV','Radio','Outdoor','Press','Direct Mail')
                THEN c.ADJUSTED_SPEND
            WHEN f.blended_factor IS NULL
                THEN c.ADJUSTED_SPEND
            WHEN c.ADVERTISER != 'QuickBooks' AND $M2_SCALE_COMPETITORS = 0
                THEN c.ADJUSTED_SPEND
            ELSE c.ADJUSTED_SPEND * f.blended_factor
        END AS CORRECTED_ADJUSTED_SPEND,

        CASE
            WHEN c.CHANNEL IN ('TV','Radio','Outdoor','Press','Direct Mail')
                THEN 'above-the-line | rate-card already in ADJUSTED_SPEND'
            WHEN f.blended_factor IS NULL
                THEN 'no factor estimable for this channel-quarter'
            WHEN c.ADVERTISER != 'QuickBooks' AND $M2_SCALE_COMPETITORS = 0
                THEN 'competitor | NOT scaled'
            ELSE IFF(c.ADVERTISER = 'QuickBooks', 'QB ground-truth', 'QB-proxy')
                 || ' | ' || COALESCE(f.basis, '')
        END AS FACTOR_BASIS,

        CASE
            WHEN c.CHANNEL IN ('TV','Radio','Outdoor','Press','Direct Mail')
                THEN 'medium (Nielsen tracks above-the-line well)'
            WHEN f.blended_factor IS NULL
                THEN 'none'
            WHEN c.ADVERTISER != 'QuickBooks' AND $M2_SCALE_COMPETITORS = 0
                THEN 'floor (tracked spend, uncorrected)'
            WHEN f.capped
                THEN 'low (capped - no credible Display/Video volume)'
            WHEN c.ADVERTISER = 'QuickBooks' THEN 'high'
            ELSE 'low (factor borrowed from QuickBooks)'
        END AS FACTOR_CONFIDENCE

    FROM competitor c
    LEFT JOIN STG_ROLLING_FACTORS f ON c.Q = f.Q AND c.CHANNEL = f.CHANNEL
),

-- ── Invoiced Digital spend by month (window-filtered) ───────
invoiced_digital AS (
    SELECT s.DATE, SUM(s.SPEND) AS invoiced_spend
    FROM STG_ACTUALS_STACKED s
    CROSS JOIN window_bounds wb
    WHERE s.CHANNEL = 'Digital'
      AND s.DATE >= wb.w_start AND s.DATE <= wb.w_stop
    GROUP BY s.DATE
),

-- ── Override QB Digital with invoiced actuals ────────────────
digital_replaced AS (
    SELECT
        f.ADVERTISER, f.PRODUCT, f.DATE, f.Q, f.CHANNEL, f.SOURCE,
        f.SPEND, f.ADJUSTED_SPEND, f.IMPRESSIONS, f.PUBLISHERS,
        CASE
            WHEN f.ADVERTISER = 'QuickBooks' AND f.CHANNEL = 'Digital'
                 AND id.invoiced_spend IS NOT NULL
            THEN NULL ELSE f.CORRECTION_FACTOR
        END AS CORRECTION_FACTOR,
        CASE
            WHEN f.ADVERTISER = 'QuickBooks' AND f.CHANNEL = 'Digital'
                 AND id.invoiced_spend IS NOT NULL
            THEN id.invoiced_spend ELSE f.CORRECTED_ADJUSTED_SPEND
        END AS CORRECTED_ADJUSTED_SPEND,
        CASE
            WHEN f.ADVERTISER = 'QuickBooks' AND f.CHANNEL = 'Digital'
                 AND id.invoiced_spend IS NOT NULL
            THEN 'QB invoiced | invoiced actual replaces the modelled search estimate'
            ELSE f.FACTOR_BASIS
        END AS FACTOR_BASIS,
        CASE
            WHEN f.ADVERTISER = 'QuickBooks' AND f.CHANNEL = 'Digital'
                 AND id.invoiced_spend IS NOT NULL
            THEN 'invoiced' ELSE f.FACTOR_CONFIDENCE
        END AS FACTOR_CONFIDENCE
    FROM factored f
    LEFT JOIN invoiced_digital id ON f.DATE = id.DATE
                                 AND f.ADVERTISER = 'QuickBooks'
                                 AND f.CHANNEL    = 'Digital'
),

-- ── Orphan invoice months (invoiced Digital with no competitor row) ─
orphan_digital AS (
    SELECT
        'QuickBooks'     AS ADVERTISER,
        $M2_PRODUCT      AS PRODUCT,
        inv.DATE,
        YEAR(inv.DATE)::VARCHAR || 'Q' || QUARTER(inv.DATE)::VARCHAR AS Q,
        'Digital'        AS CHANNEL,
        'Intuit Actuals' AS SOURCE,
        0.0              AS SPEND,
        0.0              AS ADJUSTED_SPEND,
        NULL::FLOAT      AS IMPRESSIONS,
        NULL::FLOAT      AS PUBLISHERS,
        NULL::FLOAT      AS CORRECTION_FACTOR,
        inv.invoiced_spend AS CORRECTED_ADJUSTED_SPEND,
        'QB invoiced | invoiced actual - no tracker row exists for this month' AS FACTOR_BASIS,
        'invoiced'       AS FACTOR_CONFIDENCE
    FROM invoiced_digital inv
    WHERE NOT EXISTS (
        SELECT 1 FROM competitor c
        WHERE c.ADVERTISER = 'QuickBooks'
          AND c.CHANNEL    = 'Digital'
          AND c.DATE       = inv.DATE
    )
),

-- ── Unclassified spend (no tracker channel equivalent) ──────
unclassified AS (
    SELECT
        'QuickBooks'     AS ADVERTISER,
        $M2_PRODUCT      AS PRODUCT,
        s.DATE,
        s.Q,
        s.CHANNEL,
        'Intuit Actuals' AS SOURCE,
        s.SPEND,
        s.SPEND          AS ADJUSTED_SPEND,
        NULL::FLOAT      AS IMPRESSIONS,
        NULL::FLOAT      AS PUBLISHERS,
        NULL::FLOAT      AS CORRECTION_FACTOR,
        s.SPEND          AS CORRECTED_ADJUSTED_SPEND,
        'Intuit invoiced actual | no tracker channel exists for this spend' AS FACTOR_BASIS,
        'invoiced'       AS FACTOR_CONFIDENCE
    FROM (
        SELECT DATE, Q, CHANNEL, SUM(SPEND) AS SPEND
        FROM STG_ACTUALS_STACKED
        WHERE CHANNEL = 'Unclassified'
        GROUP BY DATE, Q, CHANNEL
    ) s
    CROSS JOIN window_bounds wb
    WHERE s.DATE >= wb.w_start AND s.DATE <= wb.w_stop
),

-- ── Combine all rows ────────────────────────────────────────
combined AS (
    SELECT * FROM digital_replaced
    UNION ALL SELECT * FROM orphan_digital
    UNION ALL SELECT * FROM unclassified
),

-- ── Actual spends (for the ACTUAL_SPENDS column) ────────────
actual_spends AS (
    SELECT ADVERTISER, PRODUCT, DATE, CHANNEL,
           SUM(SPEND) AS ACTUAL_SPENDS
    FROM STG_ACTUALS_STACKED s
    CROSS JOIN window_bounds wb
    WHERE s.DATE >= wb.w_start AND s.DATE <= wb.w_stop
    GROUP BY ADVERTISER, PRODUCT, DATE, CHANNEL
),

-- ── Consolidate + filter to output window ───────────────────
consolidated AS (
    SELECT
        c.ADVERTISER,
        c.PRODUCT,
        c.DATE,
        c.CHANNEL,
        COALESCE(c.SOURCE, 'Intuit Actuals')                         AS SOURCE,
        COALESCE(c.SPEND, 0)                                         AS SPEND,
        COALESCE(c.ADJUSTED_SPEND, 0)                                AS ADJUSTED_SPEND,
        COALESCE(c.CORRECTED_ADJUSTED_SPEND, c.ADJUSTED_SPEND, 0)   AS CORRECTED_ADJUSTED_SPEND,
        COALESCE(a.ACTUAL_SPENDS, 0)                                 AS ACTUAL_SPENDS,
        c.IMPRESSIONS,
        c.PUBLISHERS
    FROM combined c
    LEFT JOIN actual_spends a
        ON  c.ADVERTISER = a.ADVERTISER
        AND c.PRODUCT    = a.PRODUCT
        AND c.DATE       = a.DATE
        AND c.CHANNEL    = a.CHANNEL
    CROSS JOIN rolling_start rs
    WHERE c.Q >= rs.start_q
)

SELECT
    ADVERTISER, PRODUCT, DATE, CHANNEL, SOURCE,
    SPEND, ADJUSTED_SPEND, CORRECTED_ADJUSTED_SPEND,
    ACTUAL_SPENDS, IMPRESSIONS, PUBLISHERS
FROM consolidated
ORDER BY ADVERTISER, CHANNEL, DATE;

-- ── Quick QA ────────────────────────────────────────────────
SELECT
    ADVERTISER,
    COUNT(*)                                              AS ROW_COUNT,
    ROUND(SUM(SPEND) / 1e6, 2)                           AS SPEND_M,
    ROUND(SUM(ADJUSTED_SPEND) / 1e6, 2)                  AS ADJ_SPEND_M,
    ROUND(SUM(CORRECTED_ADJUSTED_SPEND) / 1e6, 2)        AS CORRECTED_M,
    ROUND(SUM(ACTUAL_SPENDS) / 1e6, 2)                   AS ACTUAL_M
FROM INTUIT_COMPETITOR_DATA_ADJUSTED
GROUP BY ADVERTISER
ORDER BY CORRECTED_M DESC;
