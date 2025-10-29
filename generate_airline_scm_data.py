"""
Airline SCM Data Generator
Generates synthetic spare parts inventory, maintenance logs, and sensor data
with proper timezone handling, metadata columns, and Parquet export.
"""
import pandas as pd
import numpy as np
from datetime import datetime, timedelta, timezone
from pathlib import Path
import logging

# Configure logging
logging.basicConfig(level=logging.INFO, format='%(asctime)s - %(levelname)s - %(message)s')
logger = logging.getLogger(__name__)

# Set random seed for reproducibility
np.random.seed(42)

# ===========================
# CONFIGURATION
# ===========================
class Config:
    """Central configuration for data generation"""
    # Data volumes
    N_PARTS = 500
    N_MAINT_LOGS = 2000
    N_SENSOR_READINGS_PER_LOG = 1000
    N_FAILURE_LOGS_FOR_SENSOR = 10
    
    # Master data
    PART_NAMES = ['Brake-Assembly-A380', 'Turbine-Blade-B777', 
                  'Avionics-Compute-A350', 'Hydraulic-Pump-A380',
                  'Landing-Gear-B787', 'APU-Unit-A350']
    WAREHOUSE_LOCS = ['DXB-Hangar-1', 'DXB-Hangar-5', 'LHR-Storage', 'JFK-Warehouse-A']
    AIRCRAFTS = [f'A6-E{letter}' for letter in 'ABCDEFGHIJKLMNOPQRSTUVWXYZ']
    TECHNICIANS = ['T101', 'T102', 'T205', 'T310', 'T415']
    
    # Business rules
    FAILURE_RATE = 0.2
    SCHEDULED_REPLACEMENT_RATE = 0.1
    
    # Output settings
    OUTPUT_FORMAT = 'parquet'  # 'parquet' or 'csv'
    DATA_DIR = Path("data")


# ===========================
# DATA GENERATION FUNCTIONS
# ===========================
def generate_parts_inventory(n=None):
    """
    Generate synthetic SCM spare parts inventory with realistic timestamps
    and business-critical fields.
    """
    n = n or Config.N_PARTS
    logger.info(f"Generating {n} parts inventory records...")
    
    # Generate staggered timestamps over past 30 days
    base_time = datetime.now(timezone.utc) - timedelta(days=30)
    timestamps = [base_time + timedelta(hours=np.random.randint(0, 720)) for _ in range(n)]
    
    df = pd.DataFrame({
        'part_sku': [f'SKU-{10000+i}' for i in range(n)],
        'part_name': np.random.choice(Config.PART_NAMES, n),
        'stock_on_hand': np.random.randint(0, 50, n),
        'reorder_level': np.random.randint(5, 15, n),
        'warehouse_loc': np.random.choice(Config.WAREHOUSE_LOCS, n),
        'unit_cost_usd': np.round(np.random.uniform(500, 50000, n), 2),
        'lead_time_days': np.random.randint(1, 45, n),
        'criticality': np.random.choice(['HIGH', 'MEDIUM', 'LOW'], n, p=[0.2, 0.5, 0.3]),
        'last_updated': timestamps
    })
    
    # Add derived column for reorder status
    df['needs_reorder'] = df['stock_on_hand'] <= df['reorder_level']
    
    return df


def generate_maintenance_logs(n=None, parts_df=None, start_date='2024-01-01'):
    """
    Generate synthetic aircraft maintenance logs with logical consistency
    between failures, actions, and replaced components.
    
    Args:
        n (int): Number of logs to generate.
        parts_df (pd.DataFrame): The parts inventory DataFrame. This is
            REQUIRED to map component names to SKUs.
        start_date (str): The starting date for the log timestamps.
    """
    if parts_df is None:
        logger.error("generate_maintenance_logs requires the 'parts_df' DataFrame.")
        raise ValueError("Missing parts_df argument.")

    n = n or Config.N_MAINT_LOGS
    logger.info(f"Generating {n} maintenance logs...")
    
    # --- Create SKU and Name lookup from the parts DataFrame ---
    # This is the key change to ensure referential integrity.
    part_skus = parts_df['part_sku'].tolist()
    sku_to_name_map = parts_df.set_index('part_sku')['part_name'].to_dict()
    # ---
    
    # Create date range
    rng = pd.date_range(start=start_date, periods=n, freq='18H')
    # Convert to timezone-aware
    rng = rng.tz_localize(timezone.utc)
    
    # Base DataFrame
    df = pd.DataFrame({
        'log_id': [f'LOG-{9000+i}' for i in range(n)],
        'event_timestamp': rng,
        'aircraft_id': np.random.choice(Config.AIRCRAFTS, n),
        'action_taken': np.random.choice(['Inspected', 'Checked', 'Scheduled'], n),
        'component_replaced': None,       # This will hold the part NAME
        'component_replaced_sku': None, # This will hold the part SKU
        'technician_id': np.random.choice(Config.TECHNICIANS, n),
        'failure_reported': np.random.choice([True, False], n, p=[Config.FAILURE_RATE, 1-Config.FAILURE_RATE]),
        'downtime_hours': 0.0
    })
    
    # Handle FAILED events
    failure_mask = df['failure_reported'] == True
    failure_count = failure_mask.sum()
    
    df.loc[failure_mask, 'action_taken'] = np.random.choice(
        ['Replaced', 'Repaired'], 
        failure_count
    )
    # Assign SKUs and Names for failed parts
    chosen_skus_fail = np.random.choice(part_skus, failure_count)
    df.loc[failure_mask, 'component_replaced_sku'] = chosen_skus_fail
    df.loc[failure_mask, 'component_replaced'] = [sku_to_name_map[sku] for sku in chosen_skus_fail]
    
    df.loc[failure_mask, 'downtime_hours'] = np.round(
        np.random.uniform(2, 48, failure_count), 1
    )
    
    # Handle scheduled replacements
    non_failure_mask = df['failure_reported'] == False
    non_failure_indices = df[non_failure_mask].index
    n_scheduled = int(len(non_failure_indices) * Config.SCHEDULED_REPLACEMENT_RATE)
    scheduled_indices = np.random.choice(non_failure_indices, size=n_scheduled, replace=False)
    
    df.loc[scheduled_indices, 'action_taken'] = 'Replaced'
    
    # Assign SKUs and Names for scheduled replacements
    chosen_skus_sched = np.random.choice(part_skus, len(scheduled_indices))
    df.loc[scheduled_indices, 'component_replaced_sku'] = chosen_skus_sched
    df.loc[scheduled_indices, 'component_replaced'] = [sku_to_name_map[sku] for sku in chosen_skus_sched]

    df.loc[scheduled_indices, 'downtime_hours'] = np.round(
        np.random.uniform(1, 4, len(scheduled_indices)), 1
    )
    
    return df


def generate_sensor_data(maintenance_logs, n_per_log=None):
    """
    Generate high-frequency sensor data linked to maintenance logs.
    
    NOTE: This function does NOT need to be changed. It reads the
    'component_replaced' (name) column, which is now correctly
    populated by the updated 'generate_maintenance_logs' function.
    """
    n_per_log = n_per_log or Config.N_SENSOR_READINGS_PER_LOG
    logger.info(f"Generating sensor data for {len(maintenance_logs)} logs ({n_per_log} readings each)...")
    
    data = []
    
    for _, row in maintenance_logs.iterrows():
        # Generate normal baseline
        if not row['failure_reported']:
            temp = np.random.normal(loc=80, scale=5, size=n_per_log)
            pressure = np.random.normal(loc=3000, scale=50, size=n_per_log)
            vibration = np.random.normal(loc=0.5, scale=0.1, size=n_per_log)
        else:
            # Normal readings for most of the period
            normal_size = n_per_log - 100
            normal_temp = np.random.normal(loc=80, scale=5, size=normal_size)
            normal_pressure = np.random.normal(loc=3000, scale=50, size=normal_size)
            normal_vibration = np.random.normal(loc=0.5, scale=0.1, size=normal_size)
            
            # Anomalous readings before failure
            anomaly_temp = np.random.normal(loc=150, scale=20, size=100)
            anomaly_pressure = np.random.normal(loc=2500, scale=150, size=100)
            anomaly_vibration = np.random.normal(loc=2.5, scale=0.5, size=100)
            
            # Concatenate
            temp = np.concatenate([normal_temp, anomaly_temp])
            pressure = np.concatenate([normal_pressure, anomaly_pressure])
            vibration = np.concatenate([normal_vibration, anomaly_vibration])
        
        # Create DataFrame for this log
        df_sensor = pd.DataFrame({
            'log_id': row['log_id'],
            'aircraft_id': row['aircraft_id'],
            'sensor_timestamp': pd.date_range(
                end=row['event_timestamp'], 
                periods=n_per_log, 
                freq='1min'
            ),
            'sensor_temp_c': np.round(temp, 2),
            'sensor_pressure_psi': np.round(pressure, 1),
            'sensor_vibration_g': np.round(vibration, 3),
            # This 'component_name' column uses the NAME, which is correct
            # for the sensor data table. The 'failure_logs' passed to this
            # function are guaranteed to have this field populated.
            'component_name': row['component_replaced']
        })
        data.append(df_sensor)
    
    return pd.concat(data, ignore_index=True)


def add_metadata_columns(df, source_name):
    """Add Snowflake audit/lineage columns"""
    df['_loaded_at'] = datetime.now(timezone.utc)
    df['_source_file'] = source_name
    return df


# ===========================
# EXPORT FUNCTIONS
# ===========================
def export_dataframe(df, filename, output_format='parquet'):
    """Export DataFrame to Parquet or CSV with proper settings"""
    filepath = Config.DATA_DIR / filename
    
    if output_format == 'parquet':
        # pyarrow is the default engine and generally the best
        df.to_parquet(filepath, index=False, engine='pyarrow', compression='snappy')
        logger.info(f"✓ Saved {len(df):,} rows to {filepath} (Parquet)")
    else:
        # CSV with explicit settings for Snowflake
        df.to_csv(
            filepath,
            index=False,
            encoding='utf-8',
            date_format='%Y-%m-%d %H:%M:%S%z' # ISO 8601 format
        )
        logger.info(f"✓ Saved {len(df):,} rows to {filepath} (CSV)")


# ===========================
# MAIN EXECUTION
# ===========================
if __name__ == "__main__":
    try:
        logger.info("=" * 60)
        logger.info("AIRLINE SCM DATA GENERATOR - SNOWFLAKE OPTIMIZED")
        logger.info("=" * 60)
        
        # Create output directory
        Config.DATA_DIR.mkdir(exist_ok=True)
        logger.info(f"Output directory: {Config.DATA_DIR.resolve()}")
        
        # --- Generate datasets (NEW ORDER) ---
        
        # 1. Generate parts inventory FIRST
        parts = generate_parts_inventory()
        parts = add_metadata_columns(parts, 'parts_inventory')
        
        # 2. Pass the parts DataFrame to generate maintenance logs
        maint_logs = generate_maintenance_logs(parts_df=parts)
        maint_logs = add_metadata_columns(maint_logs, 'maintenance_logs')
        
        # 3. Generate sensor data for failure subset
        failure_logs = maint_logs[maint_logs['failure_reported'] == True].head(
            Config.N_FAILURE_LOGS_FOR_SENSOR
        )
        sensor_data = generate_sensor_data(failure_logs)
        sensor_data = add_metadata_columns(sensor_data, 'sensor_data')
        
        # Export files
        logger.info(f"\nExporting files as {Config.OUTPUT_FORMAT.upper()}...")
        file_ext = 'parquet' if Config.OUTPUT_FORMAT == 'parquet' else 'csv'
        
        export_dataframe(parts, f'scm_parts_inventory_raw.{file_ext}', Config.OUTPUT_FORMAT)
        export_dataframe(maint_logs, f'maintenance_logs_raw.{file_ext}', Config.OUTPUT_FORMAT)
        export_dataframe(sensor_data, f'sensor_data_raw.{file_ext}', Config.OUTPUT_FORMAT)
        
        # Summary statistics
        logger.info("\n" + "=" * 60)
        logger.info("GENERATION SUMMARY")
        logger.info("=" * 60)
        logger.info(f"Parts Inventory:    {len(parts):,} records")
        logger.info(f"Maintenance Logs:   {len(maint_logs):,} records ({failure_logs.shape[0]} failures)")
        logger.info(f"Sensor Data:        {len(sensor_data):,} readings")
        logger.info(f"\nParts needing reorder: {parts['needs_reorder'].sum()}")
        logger.info(f"Total downtime hours:  {maint_logs['downtime_hours'].sum():.1f}")
        logger.info("=" * 60)
        logger.info("✓ Generation complete!")
        
    except Exception as e:
        logger.error(f"Error during data generation: {e}", exc_info=True)
        raise