-- ============================================================
-- 00_config.sql — Session configuration
-- Run this FIRST before any other script in this folder.
-- Update the three USE statements and review the config knobs.
-- ============================================================

-- ── Connection context ──────────────────────────────────────
USE DATABASE GR_KINESSO;                -- ← change to your database
USE SCHEMA   INIUK_INTUIT_UK;           -- ← change to your schema
USE WAREHOUSE INIUK_INTUIT_UK;              -- ← change to your warehouse

-- ── Pipeline config ─────────────────────────────────────────
SET M2_PRODUCT             = 'QuickBooks';
SET M2_COUNTRY             = 'UK';
SET M2_SEED_Z              = 0.80;
SET M2_INERT_SEEDS         = 2;          -- seed quarters to exclude from output
SET M2_SCALE_COMPETITORS   = 1;          -- 1 = scale competitors with QB-proxy factor, 0 = leave at tracked

-- Credibility K by channel (higher K → more weight on trailing average)
SET M2_K_DIGITAL = 589993.77;
SET M2_K_SOCIAL  = 1835627.72;
SET M2_K_VIDEO   = 35842.18;
SET M2_K_DISPLAY = 2826.00;
SET M2_K_DEFAULT = 500000.00;

-- Window overrides (leave empty to auto-derive from competitor dates)
SET M2_WINDOW_START = '';                -- e.g. '2025-07-01'
SET M2_WINDOW_STOP  = '';                -- e.g. '2026-09-30'
