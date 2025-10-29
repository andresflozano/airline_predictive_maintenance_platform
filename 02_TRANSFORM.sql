-- ==================================================================
-- SCRIPT: 02_TRANSFORM.sql
-- PURPOSE: Creates the main Stored Procedure to transform
--          data from Staging to Curated, including DQ checks.
-- RUN:     Once to create the SP.
-- ==================================================================

USE DATABASE AIRLINE_PROJECT_DB;
USE WAREHOUSE AIRLINE_PROJECT_WH;

CREATE OR REPLACE PROCEDURE CURATED.SP_RUN_AIRLINE_TRANSFORM()
RETURNS STRING
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
DECLARE
    critical_failures INT DEFAULT 0;
BEGIN
    -- Set context
    USE SCHEMA CURATED;

    ----------------------------------------------------------------
    -- STEP 1: DATA QUALITY (DQ) CHECKS
    ----------------------------------------------------------------
    INSERT INTO MONITORING.DATA_QUALITY_LOG (
        TABLE_NAME, CHECK_TYPE, CHECK_RESULT, ROWS_AFFECTED, SEVERITY, ERROR_MESSAGE
    )
    SELECT 
        'STAGING.SCM_PARTS_INVENTORY_RAW' AS table_name,
        'NULL_CHECK_SKU' AS check_type,
        CASE WHEN COUNT(*) > 0 THEN 'FAIL' ELSE 'PASS' END AS check_result,
        COUNT(*) AS rows_affected,
        'CRITICAL' AS severity,
        'PART_SKU cannot be NULL' AS error_message
    FROM STAGING.SCM_PARTS_INVENTORY_RAW
    WHERE PART_SKU IS NULL;

    INSERT INTO MONITORING.DATA_QUALITY_LOG (
        TABLE_NAME, CHECK_TYPE, CHECK_RESULT, ROWS_AFFECTED, SEVERITY, ERROR_MESSAGE
    )
    SELECT 
        'STAGING.MAINTENANCE_LOGS_RAW' AS table_name,
        'DUPLICATE_CHECK_LOG_ID' AS check_type,
        CASE WHEN (COUNT(*) - COUNT(DISTINCT LOG_ID)) > 0 THEN 'FAIL' ELSE 'PASS' END AS check_result,
        (COUNT(*) - COUNT(DISTINCT LOG_ID)) AS rows_affected,
        'CRITICAL' AS severity,
        'Duplicate LOG_IDs found in staging' AS error_message
    FROM STAGING.MAINTENANCE_LOGS_RAW;

    ----------------------------------------------------------------
    -- STEP 2: HALT ON CRITICAL DQ FAILURE
    ----------------------------------------------------------------
    SELECT COUNT(*) 
    INTO :critical_failures
    FROM MONITORING.DATA_QUALITY_LOG
    WHERE SEVERITY = 'CRITICAL'
      AND CHECK_RESULT = 'FAIL'
      AND LOGGED_AT >= DATEADD('hour', -1, CURRENT_TIMESTAMP());

    IF (critical_failures > 0) THEN
        RETURN OBJECT_CONSTRUCT(
            'status', 'FAILED', 
            'message', 'CRITICAL DQ FAILURE - Pipeline Aborted',
            'critical_failures', critical_failures,
            'details', 'Check MONITORING.DATA_QUALITY_LOG'
        )::STRING;
    END IF;

    ----------------------------------------------------------------
    -- STEP 3: POPULATE DIMENSIONS
    ----------------------------------------------------------------
    BEGIN TRANSACTION;

    -- SCD Type 2 for DIM_PARTS
    UPDATE CURATED.DIM_PARTS tgt
    SET 
        VALID_TO = CURRENT_TIMESTAMP(),
        IS_CURRENT = FALSE,
        UPDATED_AT = CURRENT_TIMESTAMP()
    WHERE tgt.IS_CURRENT = TRUE
      AND EXISTS (
        SELECT 1
        FROM STAGING.SCM_PARTS_INVENTORY_RAW src
        WHERE src.PART_SKU = tgt.PART_SKU
          AND (
              src.UNIT_COST_USD != tgt.UNIT_COST_USD OR
              src.LEAD_TIME_DAYS != tgt.LEAD_TIME_DAYS OR
              src.CRITICALITY != tgt.CRITICALITY
          )
    );

    -- Insert new or updated records
    INSERT INTO CURATED.DIM_PARTS (
        PART_SKU, PART_NAME, UNIT_COST_USD, LEAD_TIME_DAYS, CRITICALITY,
        VALID_FROM, VALID_TO, IS_CURRENT
    )
    SELECT 
        src.PART_SKU, src.PART_NAME, src.UNIT_COST_USD, src.LEAD_TIME_DAYS, src.CRITICALITY,
        CURRENT_TIMESTAMP(), NULL, TRUE
    FROM STAGING.SCM_PARTS_INVENTORY_RAW src
    LEFT JOIN CURATED.DIM_PARTS tgt 
        ON src.PART_SKU = tgt.PART_SKU 
        AND tgt.IS_CURRENT = TRUE
    WHERE tgt.PART_KEY IS NULL;

    COMMIT;

    -- DIM_AIRCRAFT (SCD Type 1)
    MERGE INTO CURATED.DIM_AIRCRAFT tgt
    USING (
        SELECT DISTINCT 
            AIRCRAFT_ID,
            SUBSTR(AIRCRAFT_ID, 1, 5) AS AIRCRAFT_MODEL 
        FROM STAGING.MAINTENANCE_LOGS_RAW
        WHERE AIRCRAFT_ID IS NOT NULL
    ) src
    ON tgt.AIRCRAFT_ID = src.AIRCRAFT_ID
    WHEN MATCHED THEN
        UPDATE SET UPDATED_AT = CURRENT_TIMESTAMP()
    WHEN NOT MATCHED THEN
        INSERT (AIRCRAFT_ID, AIRCRAFT_MODEL, IS_ACTIVE)
        VALUES (src.AIRCRAFT_ID, src.AIRCRAFT_MODEL, TRUE);

    -- DIM_TECHNICIAN (SCD Type 1)
    MERGE INTO CURATED.DIM_TECHNICIAN tgt
    USING (
        SELECT DISTINCT TECHNICIAN_ID
        FROM STAGING.MAINTENANCE_LOGS_RAW
        WHERE TECHNICIAN_ID IS NOT NULL
    ) src
    ON tgt.TECHNICIAN_ID = src.TECHNICIAN_ID
    WHEN MATCHED THEN
        UPDATE SET UPDATED_AT = CURRENT_TIMESTAMP()
    WHEN NOT MATCHED THEN
        INSERT (TECHNICIAN_ID, IS_ACTIVE)
        VALUES (src.TECHNICIAN_ID, TRUE);

    -- DIM_DATE: populate for next 4 years
    INSERT INTO CURATED.DIM_DATE (
        DATE_KEY, DATE_VALUE, YEAR, QUARTER, MONTH, MONTH_NAME,
        WEEK_OF_YEAR, DAY_OF_MONTH, DAY_OF_WEEK, DAY_NAME, IS_WEEKEND
    )
    WITH date_spine AS (
      SELECT DATEADD(DAY, SEQ4(), '2024-01-01'::DATE) AS date_value
      FROM TABLE(GENERATOR(ROWCOUNT => 1461))
    )
    SELECT
      TO_NUMBER(TO_CHAR(date_value, 'YYYYMMDD')) AS DATE_KEY,
      date_value,
      YEAR(date_value),
      QUARTER(date_value),
      MONTH(date_value),
      MONTHNAME(date_value),
      WEEKOFYEAR(date_value),
      DAY(date_value),
      DAYOFWEEK(date_value),
      DAYNAME(date_value),
      CASE WHEN DAYOFWEEK(date_value) IN (0, 6) THEN TRUE ELSE FALSE END
    FROM date_spine d
    WHERE NOT EXISTS (
        SELECT 1 FROM CURATED.DIM_DATE e WHERE e.DATE_KEY = TO_NUMBER(TO_CHAR(d.date_value, 'YYYYMMDD'))
    );

    ----------------------------------------------------------------
    -- STEP 4: FACT TABLES
    ----------------------------------------------------------------
    TRUNCATE TABLE CURATED.FACT_INVENTORY_DAILY;

    INSERT INTO CURATED.FACT_INVENTORY_DAILY (
        DATE_KEY, PART_KEY, WAREHOUSE_LOC, STOCK_ON_HAND, REORDER_LEVEL,
        STOCK_VALUE_USD, DAYS_OF_SUPPLY, NEEDS_REORDER
    )
    SELECT
        TO_NUMBER(TO_CHAR(src.LAST_UPDATED, 'YYYYMMDD')) AS DATE_KEY,
        p.PART_KEY,
        src.WAREHOUSE_LOC,
        src.STOCK_ON_HAND,
        src.REORDER_LEVEL,
        src.STOCK_ON_HAND * p.UNIT_COST_USD,
        CURATED.get_days_of_supply(src.STOCK_ON_HAND, src.REORDER_LEVEL),
        src.NEEDS_REORDER
    FROM STAGING.SCM_PARTS_INVENTORY_RAW src
    JOIN CURATED.DIM_PARTS p 
        ON src.PART_SKU = p.PART_SKU 
        AND p.IS_CURRENT = TRUE;

    INSERT INTO CURATED.FACT_MAINTENANCE_EVENTS (
        DATE_KEY, AIRCRAFT_KEY, TECHNICIAN_KEY, PART_KEY, LOG_ID, EVENT_TIMESTAMP,
        ACTION_TAKEN, FAILURE_REPORTED, DOWNTIME_HOURS, ESTIMATED_COST_USD
    )
    SELECT
        TO_NUMBER(TO_CHAR(src.EVENT_TIMESTAMP, 'YYYYMMDD')),
        a.AIRCRAFT_KEY,
        t.TECHNICIAN_KEY,
        p.PART_KEY,
        src.LOG_ID,
        src.EVENT_TIMESTAMP,
        src.ACTION_TAKEN,
        src.FAILURE_REPORTED,
        src.DOWNTIME_HOURS,
        COALESCE(p.UNIT_COST_USD, 0) + (src.DOWNTIME_HOURS * 500)
    FROM STAGING.MAINTENANCE_LOGS_RAW src
    LEFT JOIN CURATED.DIM_AIRCRAFT a ON src.AIRCRAFT_ID = a.AIRCRAFT_ID
    LEFT JOIN CURATED.DIM_TECHNICIAN t ON src.TECHNICIAN_ID = t.TECHNICIAN_ID
    LEFT JOIN CURATED.DIM_PARTS p 
        ON src.COMPONENT_REPLACED_SKU = p.PART_SKU
        AND src.EVENT_TIMESTAMP BETWEEN p.VALID_FROM AND COALESCE(p.VALID_TO, '9999-12-31')
    WHERE NOT EXISTS (
        SELECT 1 FROM CURATED.FACT_MAINTENANCE_EVENTS f WHERE f.LOG_ID = src.LOG_ID
    );

    INSERT INTO CURATED.FACT_SENSOR_TELEMETRY (
        AIRCRAFT_KEY, SENSOR_TIMESTAMP, MAINTENANCE_KEY, COMPONENT_NAME,
        SENSOR_TEMP_C, SENSOR_PRESSURE_PSI, SENSOR_VIBRATION_G,
        TEMP_ROLLING_AVG_5MIN, PRESSURE_ROLLING_AVG_5MIN, VIBRATION_ROLLING_AVG_5MIN,
        ANOMALY_SCORE
    )
    WITH sensor_features AS (
        SELECT
            a.AIRCRAFT_KEY,
            src.SENSOR_TIMESTAMP,
            m.MAINTENANCE_KEY,
            src.COMPONENT_NAME,
            src.SENSOR_TEMP_C,
            src.SENSOR_PRESSURE_PSI,
            src.SENSOR_VIBRATION_G,
            AVG(src.SENSOR_TEMP_C) OVER (
                PARTITION BY a.AIRCRAFT_KEY, src.COMPONENT_NAME
                ORDER BY src.SENSOR_TIMESTAMP
                ROWS BETWEEN 4 PRECEDING AND CURRENT ROW
            ) AS TEMP_ROLLING_AVG_5MIN,
            AVG(src.SENSOR_PRESSURE_PSI) OVER (
                PARTITION BY a.AIRCRAFT_KEY, src.COMPONENT_NAME
                ORDER BY src.SENSOR_TIMESTAMP
                ROWS BETWEEN 4 PRECEDING AND CURRENT ROW
            ) AS PRESSURE_ROLLING_AVG_5MIN,
            AVG(src.SENSOR_VIBRATION_G) OVER (
                PARTITION BY a.AIRCRAFT_KEY, src.COMPONENT_NAME
                ORDER BY src.SENSOR_TIMESTAMP
                ROWS BETWEEN 4 PRECEDING AND CURRENT ROW
            ) AS VIBRATION_ROLLING_AVG_5MIN,
            (
                ABS(src.SENSOR_TEMP_C - 80) / 80 +
                ABS(src.SENSOR_PRESSURE_PSI - 3000) / 3000 +
                ABS(src.SENSOR_VIBRATION_G - 0.5) / 0.5
            ) / 3.0 AS ANOMALY_SCORE
        FROM STAGING.SENSOR_DATA_RAW src
        JOIN CURATED.DIM_AIRCRAFT a ON src.AIRCRAFT_ID = a.AIRCRAFT_ID
        LEFT JOIN CURATED.FACT_MAINTENANCE_EVENTS m ON src.LOG_ID = m.LOG_ID
    )
    SELECT * FROM sensor_features s
    WHERE NOT EXISTS (
        SELECT 1 FROM CURATED.FACT_SENSOR_TELEMETRY f
        WHERE f.AIRCRAFT_KEY = s.AIRCRAFT_KEY
          AND f.SENSOR_TIMESTAMP = s.SENSOR_TIMESTAMP
    );

    ----------------------------------------------------------------
    -- STEP 5: LOG SUCCESS
    ----------------------------------------------------------------
    INSERT INTO MONITORING.DATA_QUALITY_LOG (
        TABLE_NAME, CHECK_TYPE, CHECK_RESULT, ROWS_AFFECTED, SEVERITY, ERROR_MESSAGE
    )
    VALUES ('CURATED.SP_RUN_AIRLINE_TRANSFORM', 'PIPELINE_RUN', 'PASS', 1, 'LOW', 'ETL transform completed successfully');

    RETURN 'ETL transform completed successfully';

EXCEPTION
    WHEN OTHER THEN
        -- Log the error
        INSERT INTO MONITORING.DATA_QUALITY_LOG (
            TABLE_NAME, CHECK_TYPE, CHECK_RESULT, ROWS_AFFECTED, SEVERITY, ERROR_MESSAGE
        )
        VALUES (
            'CURATED.SP_RUN_AIRLINE_TRANSFORM', 
            'PIPELINE_ERROR', 
            'FAIL', 
            0, 
            'CRITICAL', 
            SQLERRM
        );
        
        RETURN OBJECT_CONSTRUCT(
            'status', 'Failed', 
            'message', SQLERRM, 
            'code', SQLCODE,
            'timestamp', CURRENT_TIMESTAMP()
        )::STRING;
END;
$$;