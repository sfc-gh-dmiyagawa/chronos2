-- ============================================================
-- Model Registry からの推論 — SQL ワークシート
-- ============================================================
-- Notebook のPart 4・5と同じ推論を、SQL ワークシートから実行します。
-- Container Runtime や Python 環境は不要です。
--
-- 前提: Notebook の Step 10〜13（モデル学習・Registry登録）が完了していること
-- ============================================================

USE DATABASE CHRONOS2_MANUFACTURING_HANDSON;
USE SCHEMA ANALYTICS;
USE WAREHOUSE CHRONOS2_WH;

-- ============================================================
-- 1. Registry に登録されたモデルの確認
-- ============================================================

SHOW MODELS IN SCHEMA CHRONOS2_MANUFACTURING_HANDSON.ML;

SHOW VERSIONS IN MODEL CHRONOS2_MANUFACTURING_HANDSON.ML.SENSOR_ISOLATION_FOREST;
SHOW VERSIONS IN MODEL CHRONOS2_MANUFACTURING_HANDSON.ML.PRODUCTION_XGBOOST;

-- ============================================================
-- 2. IsolationForest: 直近30日の異常検知
-- ============================================================
-- 特徴量カラム:
--   AVG_TEMPERATURE, MAX_TEMPERATURE,
--   AVG_VIBRATION, MAX_VIBRATION,
--   AVG_PRESSURE, AVG_POWER, OPERATING_RATE
--
-- predict の出力:
--   output_feature_0 = 1（正常）または -1（異常）

WITH recent_sensor AS (
    SELECT
        MEASURE_DATE,
        EQUIPMENT_ID,
        AVG_TEMPERATURE,
        MAX_TEMPERATURE,
        AVG_VIBRATION,
        MAX_VIBRATION,
        AVG_PRESSURE,
        AVG_POWER,
        OPERATING_RATE
    FROM CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.DAILY_SENSOR_STATUS
    WHERE MEASURE_DATE >= DATEADD('day', -30,
        (SELECT MAX(MEASURE_DATE) FROM CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.DAILY_SENSOR_STATUS))
)
SELECT
    MEASURE_DATE,
    EQUIPMENT_ID,
    AVG_TEMPERATURE,
    MAX_VIBRATION,
    AVG_PRESSURE,
    PREDICTION,
    CASE WHEN PREDICTION = -1 THEN '異常' ELSE '正常' END AS ANOMALY_LABEL
FROM (
    SELECT
        rs.*,
        CHRONOS2_MANUFACTURING_HANDSON.ML.SENSOR_ISOLATION_FOREST!PREDICT(
            rs.AVG_TEMPERATURE,
            rs.MAX_TEMPERATURE,
            rs.AVG_VIBRATION,
            rs.MAX_VIBRATION,
            rs.AVG_PRESSURE,
            rs.AVG_POWER,
            rs.OPERATING_RATE
        ):output_feature_0::INT AS PREDICTION
    FROM recent_sensor rs
)
ORDER BY MEASURE_DATE DESC;

-- ============================================================
-- 3. XGBRegressor: 直近30日の生産量予測
-- ============================================================
-- 特徴量カラム:
--   AVG_TEMPERATURE, AVG_VIBRATION, AVG_PRESSURE, AVG_POWER,
--   OPERATING_RATE,
--   PROD_LAG_1, PROD_LAG_3, PROD_LAG_7, PROD_MA_7,
--   TEMP_MA_7, VIB_MA_7,
--   DAY_OF_WEEK, MONTH
--
-- predict の出力:
--   output_feature_0 = 予測生産量（units）

WITH recent_features AS (
    SELECT *
    FROM CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.SENSOR_FEATURES
    WHERE PROD_LAG_7 IS NOT NULL
      AND MEASURE_DATE >= DATEADD('day', -30,
        (SELECT MAX(MEASURE_DATE) FROM CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.SENSOR_FEATURES))
)
SELECT
    MEASURE_DATE,
    EQUIPMENT_ID,
    PRODUCTION_UNITS AS ACTUAL_UNITS,
    ROUND(PREDICTED_UNITS, 0) AS PREDICTED_UNITS,
    ABS(PRODUCTION_UNITS - ROUND(PREDICTED_UNITS, 0)) AS ERROR_UNITS
FROM (
    SELECT
        rf.MEASURE_DATE,
        rf.EQUIPMENT_ID,
        rf.PRODUCTION_UNITS,
        CHRONOS2_MANUFACTURING_HANDSON.ML.PRODUCTION_XGBOOST!PREDICT(
            rf.AVG_TEMPERATURE,
            rf.AVG_VIBRATION,
            rf.AVG_PRESSURE,
            rf.AVG_POWER,
            rf.OPERATING_RATE,
            rf.PROD_LAG_1,
            rf.PROD_LAG_3,
            rf.PROD_LAG_7,
            rf.PROD_MA_7,
            rf.TEMP_MA_7,
            rf.VIB_MA_7,
            rf.DAY_OF_WEEK,
            rf.MONTH
        ):output_feature_0::FLOAT AS PREDICTED_UNITS
    FROM recent_features rf
)
ORDER BY MEASURE_DATE DESC
LIMIT 50;

-- ============================================================
-- 4. 異常検知 + 生産予測の統合ダッシュボード用ビュー
-- ============================================================
-- 異常検知と生産量予測を1つのビューに統合し、
-- ダッシュボードやBI ツールから簡単にアクセスできるようにします。

CREATE OR REPLACE VIEW CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.V_EQUIPMENT_HEALTH_DASHBOARD AS
WITH sensor_status AS (
    SELECT
        MEASURE_DATE,
        EQUIPMENT_ID,
        AVG_TEMPERATURE,
        MAX_TEMPERATURE,
        AVG_VIBRATION,
        MAX_VIBRATION,
        AVG_PRESSURE,
        AVG_POWER,
        OPERATING_RATE,
        CHRONOS2_MANUFACTURING_HANDSON.ML.SENSOR_ISOLATION_FOREST!PREDICT(
            AVG_TEMPERATURE,
            MAX_TEMPERATURE,
            AVG_VIBRATION,
            MAX_VIBRATION,
            AVG_PRESSURE,
            AVG_POWER,
            OPERATING_RATE
        ):output_feature_0::INT AS ANOMALY_PREDICTION
    FROM CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.DAILY_SENSOR_STATUS
),
production_pred AS (
    SELECT
        MEASURE_DATE,
        EQUIPMENT_ID,
        PRODUCTION_UNITS AS ACTUAL_PRODUCTION,
        CHRONOS2_MANUFACTURING_HANDSON.ML.PRODUCTION_XGBOOST!PREDICT(
            AVG_TEMPERATURE,
            AVG_VIBRATION,
            AVG_PRESSURE,
            AVG_POWER,
            OPERATING_RATE,
            PROD_LAG_1,
            PROD_LAG_3,
            PROD_LAG_7,
            PROD_MA_7,
            TEMP_MA_7,
            VIB_MA_7,
            DAY_OF_WEEK,
            MONTH
        ):output_feature_0::FLOAT AS PREDICTED_PRODUCTION
    FROM CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.SENSOR_FEATURES
    WHERE PROD_LAG_7 IS NOT NULL
)
SELECT
    s.MEASURE_DATE,
    s.EQUIPMENT_ID,
    e.EQUIPMENT_NAME,
    e.PRODUCT_TYPE,
    e.LOCATION,
    -- センサー値
    s.AVG_TEMPERATURE,
    s.MAX_VIBRATION,
    s.AVG_PRESSURE,
    s.AVG_POWER,
    s.OPERATING_RATE,
    -- 異常検知
    s.ANOMALY_PREDICTION,
    CASE WHEN s.ANOMALY_PREDICTION = -1 THEN '異常' ELSE '正常' END AS ANOMALY_LABEL,
    -- 生産量予測
    p.ACTUAL_PRODUCTION,
    ROUND(p.PREDICTED_PRODUCTION, 0) AS PREDICTED_PRODUCTION,
    ABS(p.ACTUAL_PRODUCTION - ROUND(p.PREDICTED_PRODUCTION, 0)) AS PREDICTION_ERROR
FROM sensor_status s
LEFT JOIN production_pred p
    ON s.MEASURE_DATE = p.MEASURE_DATE
    AND s.EQUIPMENT_ID = p.EQUIPMENT_ID
LEFT JOIN CHRONOS2_MANUFACTURING_HANDSON.RAW.EQUIPMENT_MASTER e
    ON s.EQUIPMENT_ID = e.EQUIPMENT_ID
ORDER BY s.MEASURE_DATE DESC, s.EQUIPMENT_ID;

-- ============================================================
-- 5. ダッシュボードビューの動作確認
-- ============================================================
SELECT *
FROM CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.V_EQUIPMENT_HEALTH_DASHBOARD
WHERE MEASURE_DATE >= DATEADD('day', -7,
    (SELECT MAX(MEASURE_DATE) FROM CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.V_EQUIPMENT_HEALTH_DASHBOARD))
ORDER BY MEASURE_DATE DESC, EQUIPMENT_ID
LIMIT 35;

-- ============================================================
-- 推論スクリプト完了！
-- このビューを Streamlit や BI ツールから参照することで、
-- リアルタイムの設備健全性ダッシュボードを構築できます。
-- ============================================================
