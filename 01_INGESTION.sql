-- ==================================================================
-- SCRIPT: 01_INGESTION.sql
-- PURPOSE: Create ingestion objects (Stage, Format) and
--          run COPY INTO commands to load data from Stage to Staging.
-- RUN:     Run CREATEs once. Run COPY INTO commands daily.
-- ==================================================================
USE DATABASE AIRLINE_PROJECT_DB;
USE SCHEMA STAGING;
USE WAREHOUSE AIRLINE_PROJECT_WH;

-- ---
-- 1. CREATE INGESTION OBJECTS (Run Once)
-- ---

-- Create a File Format for Parquet
CREATE OR REPLACE FILE FORMAT PARQUET_FORMAT
  TYPE = 'PARQUET'
  COMPRESSION = 'SNAPPY';

-- Create a Stage that uses the Parquet format
-- This is where the Python script will PUT files
CREATE OR REPLACE STAGE AIRLINE_DATA_STAGE
  FILE_FORMAT = PARQUET_FORMAT;

-- ---
-- 2. RUN INGESTION (Run Daily)
-- ---

-- Load Parts Inventory
COPY INTO STAGING.SCM_PARTS_INVENTORY_RAW
  FROM @AIRLINE_DATA_STAGE/scm_parts_inventory_raw.parquet
  MATCH_BY_COLUMN_NAME = TRUE
  ON_ERROR = 'ABORT_STATEMENT';

-- Load Maintenance Logs
COPY INTO STAGING.MAINTENANCE_LOGS_RAW
  FROM @AIRLINE_DATA_STAGE/maintenance_logs_raw.parquet
  MATCH_BY_COLUMN_NAME = TRUE
  ON_ERROR = 'ABORT_STATEMENT';

-- Load Sensor Data
COPY INTO STAGING.SENSOR_DATA_RAW
  FROM @AIRLINE_DATA_STAGE/sensor_data_raw.parquet
  MATCH_BY_COLUMN_NAME = TRUE
  ON_ERROR = 'ABORT_STATEMENT';
  
-- (Optional) Clear the stage after successful load
-- REMOVE @AIRLINE_DATA_STAGE;