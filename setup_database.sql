-- ============================================================
-- CHRONOS2_MANUFACTURING_HANDSON セットアップスクリプト
-- 製造業センサーデータ × Chronos-2 時系列予測 MLOps ハンズオン
-- ============================================================
-- このスクリプトを Snowsight の SQL Worksheet で実行してください。
-- データベース・ウェアハウス・スキーマの作成、
-- GitHubからCSV/Notebookを取得し、3テーブルを作成します。
-- ============================================================

USE ROLE ACCOUNTADMIN;

-- ============================================================
-- STEP 1: クロスリージョン推論を有効化（Cortex AI関数用）
-- ============================================================
ALTER ACCOUNT SET CORTEX_ENABLED_CROSS_REGION = 'ANY_REGION';

-- ============================================================
-- STEP 2: ウェアハウスの作成
-- ============================================================
CREATE WAREHOUSE IF NOT EXISTS CHRONOS2_WH
    WAREHOUSE_SIZE = 'SMALL'
    WAREHOUSE_TYPE = 'STANDARD'
    AUTO_SUSPEND = 60
    AUTO_RESUME = TRUE
    INITIALLY_SUSPENDED = TRUE
    COMMENT = 'Warehouse for Chronos-2 Manufacturing Handson';

-- ============================================================
-- STEP 3: Container Runtime 用コンピュートプールの作成
--   Notebook を Container Runtime で実行するために必要です。
--   Chronos-2 はCPU推論が可能なため、CPU_X64_S で十分です。
-- ============================================================
CREATE COMPUTE POOL IF NOT EXISTS CHRONOS2_ML_POOL
    MIN_NODES = 1
    MAX_NODES = 1
    INSTANCE_FAMILY = CPU_X64_S
    AUTO_SUSPEND_SECS = 300
    COMMENT = 'Compute pool for Chronos-2 Manufacturing ML Handson (Container Runtime)';

-- ============================================================
-- STEP 4: データベースの作成
-- ============================================================
CREATE DATABASE IF NOT EXISTS CHRONOS2_MANUFACTURING_HANDSON;
USE DATABASE CHRONOS2_MANUFACTURING_HANDSON;

-- ============================================================
-- STEP 5: スキーマの作成
-- ============================================================
CREATE SCHEMA IF NOT EXISTS RAW
    COMMENT = '生データ格納用スキーマ';
CREATE SCHEMA IF NOT EXISTS ANALYTICS
    COMMENT = '分析・特徴量・AI処理結果格納用スキーマ';
CREATE SCHEMA IF NOT EXISTS ML
    COMMENT = 'モデル登録・実験管理用スキーマ';

SHOW SCHEMAS IN DATABASE CHRONOS2_MANUFACTURING_HANDSON;

-- ============================================================
-- STEP 6: ステージの作成
-- ============================================================
USE SCHEMA CHRONOS2_MANUFACTURING_HANDSON.RAW;

CREATE OR REPLACE STAGE CHRONOS2_MANUFACTURING_HANDSON.RAW.HANDSON_RESOURCES
    DIRECTORY = (ENABLE = TRUE)
    ENCRYPTION = (TYPE = 'SNOWFLAKE_SSE')
    COMMENT = 'Stage for Chronos-2 Manufacturing Handson resources';

-- ============================================================
-- STEP 7: GitHub連携 — Git Integrationの作成
-- ============================================================
CREATE OR REPLACE API INTEGRATION chronos2_handson_git_api_integration
    API_PROVIDER = git_https_api
    API_ALLOWED_PREFIXES = ('https://github.com/')
    ENABLED = TRUE;

CREATE OR REPLACE GIT REPOSITORY CHRONOS2_MANUFACTURING_HANDSON.RAW.GIT_CHRONOS2_HANDSON
    API_INTEGRATION = chronos2_handson_git_api_integration
    ORIGIN = 'https://github.com/sfc-gh-dmiyagawa/chronos2.git';

-- ============================================================
-- STEP 7b: GitリポジトリからNotebookを作成
--   GitHubリポジトリ上の CHRONOS2_MANUFACTURING_HANDSON.ipynb を
--   Snowflake Notebook として取り込みます。
--   取り込み後、Snowsight の「Notebooks」からアクセスできます。
-- ============================================================
CREATE OR REPLACE NOTEBOOK CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.CHRONOS2_MANUFACTURING_HANDSON
    FROM @CHRONOS2_MANUFACTURING_HANDSON.RAW.GIT_CHRONOS2_HANDSON/branches/main/
    MAIN_FILE = 'CHRONOS2_MANUFACTURING_HANDSON.ipynb'
    QUERY_WAREHOUSE = CHRONOS2_WH
    COMPUTE_POOL = CHRONOS2_ML_POOL
    RUNTIME_NAME = 'SYSTEM$BASIC_RUNTIME';

-- リポジトリの内容確認
LIST @CHRONOS2_MANUFACTURING_HANDSON.RAW.GIT_CHRONOS2_HANDSON/branches/main;

-- ============================================================
-- STEP 8: GitHubからCSVをステージにコピー
-- ============================================================
COPY FILES INTO @CHRONOS2_MANUFACTURING_HANDSON.RAW.HANDSON_RESOURCES/csv/
    FROM @CHRONOS2_MANUFACTURING_HANDSON.RAW.GIT_CHRONOS2_HANDSON/branches/main/csv/
    PATTERN = '.*\.csv$';

-- コピーされたファイルの確認
LIST @CHRONOS2_MANUFACTURING_HANDSON.RAW.HANDSON_RESOURCES/csv/;

-- ============================================================
-- STEP 9: CSVファイルフォーマットの作成
-- ============================================================
USE WAREHOUSE CHRONOS2_WH;

CREATE OR REPLACE FILE FORMAT CHRONOS2_MANUFACTURING_HANDSON.RAW.CSV_FORMAT
    TYPE = 'CSV'
    FIELD_DELIMITER = ','
    SKIP_HEADER = 1
    FIELD_OPTIONALLY_ENCLOSED_BY = '"'
    NULL_IF = ('', 'NULL')
    ENCODING = 'UTF8';

-- ============================================================
-- STEP 10: 設備マスタテーブルの作成とロード
-- ============================================================
CREATE OR REPLACE TABLE CHRONOS2_MANUFACTURING_HANDSON.RAW.EQUIPMENT_MASTER (
    EQUIPMENT_ID        VARCHAR(20)  NOT NULL,
    EQUIPMENT_NAME      VARCHAR(200) NOT NULL,
    PRODUCT_TYPE        VARCHAR(100),
    INSTALL_DATE        DATE,
    MAX_CAPACITY_UNITS  NUMBER(10,0),
    LOCATION            VARCHAR(200)
);

COPY INTO CHRONOS2_MANUFACTURING_HANDSON.RAW.EQUIPMENT_MASTER
    (EQUIPMENT_ID, EQUIPMENT_NAME, PRODUCT_TYPE, INSTALL_DATE, MAX_CAPACITY_UNITS, LOCATION)
FROM @CHRONOS2_MANUFACTURING_HANDSON.RAW.HANDSON_RESOURCES/csv/equipment_master.csv
FILE_FORMAT = (FORMAT_NAME = 'CHRONOS2_MANUFACTURING_HANDSON.RAW.CSV_FORMAT')
ON_ERROR = 'CONTINUE';

SELECT COUNT(*) AS TOTAL_RECORDS FROM CHRONOS2_MANUFACTURING_HANDSON.RAW.EQUIPMENT_MASTER;
SELECT * FROM CHRONOS2_MANUFACTURING_HANDSON.RAW.EQUIPMENT_MASTER;

-- ============================================================
-- STEP 11: センサーデータテーブルの作成とロード
-- ============================================================
CREATE OR REPLACE TABLE CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.SENSOR_READINGS (
    TIMESTAMP               TIMESTAMP_NTZ NOT NULL,
    EQUIPMENT_ID            VARCHAR(20)   NOT NULL,
    TEMPERATURE_C           NUMBER(5,1),
    VIBRATION_MM_S          NUMBER(6,2),
    PRESSURE_MPA            NUMBER(5,2),
    POWER_CONSUMPTION_KW    NUMBER(6,1),
    IS_OPERATING            NUMBER(1,0)
);

COPY INTO CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.SENSOR_READINGS
    (TIMESTAMP, EQUIPMENT_ID, TEMPERATURE_C, VIBRATION_MM_S, PRESSURE_MPA, POWER_CONSUMPTION_KW, IS_OPERATING)
FROM @CHRONOS2_MANUFACTURING_HANDSON.RAW.HANDSON_RESOURCES/csv/sensor_readings.csv
FILE_FORMAT = (FORMAT_NAME = 'CHRONOS2_MANUFACTURING_HANDSON.RAW.CSV_FORMAT')
ON_ERROR = 'CONTINUE';

SELECT COUNT(*) AS TOTAL_RECORDS FROM CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.SENSOR_READINGS;
SELECT * FROM CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.SENSOR_READINGS LIMIT 10;

-- ============================================================
-- STEP 12: 生産量データテーブルの作成とロード
-- ============================================================
CREATE OR REPLACE TABLE CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.PRODUCTION_OUTPUT (
    PRODUCTION_DATE     DATE          NOT NULL,
    EQUIPMENT_ID        VARCHAR(20)   NOT NULL,
    PRODUCTION_UNITS    NUMBER(10,0),
    DEFECT_RATE         NUMBER(6,4),
    DOWNTIME_HOURS      NUMBER(4,1)
);

COPY INTO CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.PRODUCTION_OUTPUT
    (PRODUCTION_DATE, EQUIPMENT_ID, PRODUCTION_UNITS, DEFECT_RATE, DOWNTIME_HOURS)
FROM @CHRONOS2_MANUFACTURING_HANDSON.RAW.HANDSON_RESOURCES/csv/production_output.csv
FILE_FORMAT = (FORMAT_NAME = 'CHRONOS2_MANUFACTURING_HANDSON.RAW.CSV_FORMAT')
ON_ERROR = 'CONTINUE';

SELECT COUNT(*) AS TOTAL_RECORDS FROM CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.PRODUCTION_OUTPUT;
SELECT * FROM CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.PRODUCTION_OUTPUT LIMIT 10;

-- ============================================================
-- STEP 13: データ確認サマリ
-- ============================================================
SELECT 'EQUIPMENT_MASTER'  AS TABLE_NAME, COUNT(*) AS ROW_COUNT FROM CHRONOS2_MANUFACTURING_HANDSON.RAW.EQUIPMENT_MASTER
UNION ALL
SELECT 'SENSOR_READINGS',               COUNT(*)              FROM CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.SENSOR_READINGS
UNION ALL
SELECT 'PRODUCTION_OUTPUT',             COUNT(*)              FROM CHRONOS2_MANUFACTURING_HANDSON.ANALYTICS.PRODUCTION_OUTPUT
ORDER BY TABLE_NAME;

-- ============================================================
-- セットアップ完了！
-- Snowsight の「Notebooks」から
-- CHRONOS2_MANUFACTURING_HANDSON を開いてハンズオンを開始してください。
-- ============================================================
