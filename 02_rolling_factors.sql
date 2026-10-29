-- ============================================================
-- 02_rolling_factors.sql
-- Compute rolling credibility-weighted correction factors.
--
--   blended = Z × last_completed_quarter + (1 − Z) × trailing_4Q
--   Z       = n / (n + K)
--
-- Both components are SUM(actual) / SUM(tracked), summed before
-- dividing (the SUM/SUM estimator, not mean-of-ratios).
--
-- Reads:  STG_ACTUALS_STACKED, INTUIT_COMPETITOR_DATA
-- Writes: STG_ROLLING_FACTORS
-- ============================================================

-- Context + parameters (mirrors 00_config.sql so this file runs standalone)
USE WAREHOUSE INIUK_INTUIT_UK;
USE SCHEMA GR_KINESSO.INIUK_INTUIT_UK;
SET M2_SEED_Z    = 0.80;
SET M2_K_DIGITAL = 589993.77;
SET M2_K_SOCIAL  = 1835627.72;
SET M2_K_VIDEO   = 35842.18;
SET M2_K_DISPLAY = 2826.00;
SET M2_K_DEFAULT = 500000.00;

CREATE OR REPLACE TABLE STG_ROLLING_FACTORS AS
WITH
-- ── Actual spend by quarter × channel (from invoices) ───────
actual_qc AS (
    SELECT Q, CHANNEL, SUM(SPEND) AS actual_spend
    FROM STG_ACTUALS_STACKED
    WHERE CHANNEL != 'Unclassified'
    GROUP BY Q, CHANNEL
),

-- ── Tracked QuickBooks spend by quarter × channel ───────────
-- Digital uses ADJUSTED_SPEND (reported SPEND is $0 in the extract);
-- all other channels use SPEND.
tracked_qc AS (
    SELECT
        YEAR(TRY_TO_DATE(DATE))::VARCHAR || 'Q' || QUARTER(TRY_TO_DATE(DATE))::VARCHAR AS Q,
        CHANNEL,
        SUM(CASE
            WHEN CHANNEL = 'Digital'
            THEN COALESCE(TRY_TO_DOUBLE(TO_VARCHAR(ADJUSTED_SPEND)), 0)
            ELSE COALESCE(TRY_TO_DOUBLE(TO_VARCHAR(SPEND)), 0)
        END) AS tracked_spend
    FROM INTUIT_COMPETITOR_DATA
    WHERE ADVERTISER = 'QuickBooks'
      AND CHANNEL IN ('Digital', 'Social', 'Video', 'Display')
    GROUP BY 1, CHANNEL
),

-- ── Overlap quarters (present in BOTH actual and tracked) ───
overlap_q AS (
    SELECT DISTINCT a.Q
    FROM actual_qc a
    INNER JOIN (SELECT DISTINCT Q FROM tracked_qc) t ON a.Q = t.Q
),

-- ── Spine: every overlap quarter × every calibratable channel
calibratable(CH) AS (
    SELECT 'Digital' UNION ALL SELECT 'Social'
    UNION ALL SELECT 'Video' UNION ALL SELECT 'Display'
),
spine AS (
    SELECT oq.Q, c.CH AS CHANNEL
    FROM overlap_q oq
    CROSS JOIN calibratable c
),

-- ── Per-quarter ratios ──────────────────────────────────────
ratios AS (
    SELECT
        s.Q,
        s.CHANNEL,
        COALESCE(a.actual_spend, 0)  AS actual_spend,
        COALESCE(t.tracked_spend, 0) AS tracked_spend,
        CASE
            WHEN COALESCE(a.actual_spend, 0) > 0
             AND COALESCE(t.tracked_spend, 0) > 0
            THEN a.actual_spend / t.tracked_spend
        END AS ratio
    FROM spine s
    LEFT JOIN actual_qc  a ON s.Q = a.Q AND s.CHANNEL = a.CHANNEL
    LEFT JOIN tracked_qc t ON s.Q = t.Q AND s.CHANNEL = t.CHANNEL
),

-- ── K values per channel ────────────────────────────────────
k_vals(CHANNEL, K) AS (
    SELECT 'Digital', $M2_K_DIGITAL UNION ALL
    SELECT 'Social',  $M2_K_SOCIAL  UNION ALL
    SELECT 'Video',   $M2_K_VIDEO   UNION ALL
    SELECT 'Display', $M2_K_DISPLAY
),

-- ── Window functions for rolling blend ──────────────────────
windowed AS (
    SELECT
        r.Q, r.CHANNEL, r.actual_spend, r.tracked_spend, r.ratio,
        ROW_NUMBER() OVER (PARTITION BY r.CHANNEL ORDER BY r.Q)            AS rn,
        LAG(r.ratio, 1)         OVER (PARTITION BY r.CHANNEL ORDER BY r.Q) AS prev_ratio,
        LAG(r.tracked_spend, 1) OVER (PARTITION BY r.CHANNEL ORDER BY r.Q) AS prev_tracked,
        SUM(r.actual_spend) OVER (
            PARTITION BY r.CHANNEL ORDER BY r.Q
            ROWS BETWEEN 4 PRECEDING AND 1 PRECEDING)                     AS trail_actual,
        SUM(r.tracked_spend) OVER (
            PARTITION BY r.CHANNEL ORDER BY r.Q
            ROWS BETWEEN 4 PRECEDING AND 1 PRECEDING)                     AS trail_tracked,
        COALESCE(kv.K, $M2_K_DEFAULT)                                      AS K
    FROM ratios r
    LEFT JOIN k_vals kv ON r.CHANNEL = kv.CHANNEL
),

-- ── Blended factor (seed or rolling) ────────────────────────
blended AS (
    SELECT
        Q, CHANNEL, rn, K,

        CASE WHEN rn = 1 THEN ratio ELSE prev_ratio END
            AS last_quarter_factor,

        CASE
            WHEN rn = 1 THEN ratio
            WHEN COALESCE(trail_actual, 0) > 0 AND COALESCE(trail_tracked, 0) > 0
            THEN trail_actual / trail_tracked
        END AS trailing4_factor,

        CASE
            WHEN rn = 1 THEN $M2_SEED_Z
            WHEN (COALESCE(prev_tracked, 0) + K) > 0
            THEN COALESCE(prev_tracked, 0) / (COALESCE(prev_tracked, 0) + K)
            ELSE 0
        END AS credibility_Z,

        CASE
            WHEN rn = 1 THEN ratio
            ELSE
                (COALESCE(prev_tracked, 0) / (COALESCE(prev_tracked, 0) + K))
                  * prev_ratio
              + (1.0 - COALESCE(prev_tracked, 0) / (COALESCE(prev_tracked, 0) + K))
                  * (CASE
                        WHEN COALESCE(trail_actual, 0) > 0
                         AND COALESCE(trail_tracked, 0) > 0
                        THEN trail_actual / trail_tracked
                     END)
        END AS blended_factor,

        CASE
            WHEN rn = 1
            THEN 'seed (in-sample) - no prior quarter exists'
            ELSE 'rolling | Z from $'
                 || TRIM(TO_CHAR(COALESCE(prev_tracked, 0), '999,999,999'))
                 || ' tracked, K=$'
                 || TRIM(TO_CHAR(K, '999,999,999'))
        END AS basis

    FROM windowed
),

-- ── Cap Display / Video at Digital's factor ─────────────────
digital_cap AS (
    SELECT Q, blended_factor AS cap
    FROM blended WHERE CHANNEL = 'Digital'
),

capped AS (
    SELECT
        b.Q,
        b.CHANNEL,
        b.last_quarter_factor,
        b.trailing4_factor,
        b.credibility_Z,

        b.blended_factor AS uncapped_factor,

        CASE
            WHEN b.CHANNEL IN ('Display', 'Video')
                 AND d.cap IS NOT NULL
                 AND b.blended_factor IS NOT NULL
                 AND b.blended_factor > d.cap
            THEN d.cap
            ELSE b.blended_factor
        END AS blended_factor,

        CASE
            WHEN b.CHANNEL IN ('Display', 'Video')
                 AND d.cap IS NOT NULL
                 AND b.blended_factor IS NOT NULL
                 AND b.blended_factor > d.cap
            THEN TRUE ELSE FALSE
        END AS capped,

        CASE
            WHEN b.CHANNEL IN ('Display', 'Video')
                 AND d.cap IS NOT NULL
                 AND b.blended_factor IS NOT NULL
                 AND b.blended_factor > d.cap
            THEN b.basis || ' | capped@Search ' || ROUND(d.cap, 2)::VARCHAR || 'x'
            ELSE b.basis
        END AS basis

    FROM blended b
    LEFT JOIN digital_cap d ON b.Q = d.Q
)

SELECT * FROM capped ORDER BY Q, CHANNEL;

-- ── Quick QA ────────────────────────────────────────────────
SELECT Q, CHANNEL,
       ROUND(blended_factor, 4) AS factor,
       ROUND(credibility_Z, 4)  AS Z,
       capped
FROM STG_ROLLING_FACTORS
ORDER BY Q, CHANNEL;
