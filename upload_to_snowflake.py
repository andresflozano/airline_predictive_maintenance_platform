"""
Snowflake File Uploader
Connects to Snowflake and uploads all Parquet files from a
local directory to a specified internal stage.
Credentials are read securely from an external 'snowflake.ini' file.
"""
import snowflake.connector
import configparser
import os
import logging
from pathlib import Path

# Configure logging
logging.basicConfig(level=logging.INFO, format='%(asctime)s - %(levelname)s - %(message)s')
logger = logging.getLogger(__name__)

# --- CONFIGURATION ---
LOCAL_DATA_DIR = Path("data")
CONFIG_FILE = "snowflake.ini"
SNOWFLAKE_STAGE = "AIRLINE_DATA_STAGE"
SNOWFLAKE_DB = "AIRLINE_PROJECT_DB"
SNOWFLAKE_SCHEMA = "STAGING"

def connect_to_snowflake(config_path):
    """
    Reads credentials from the config file and creates a Snowflake connection.
    """
    try:
        config = configparser.ConfigParser()
        if not os.path.exists(config_path):
            logger.error(f"Config file not found: {config_path}")
            logger.error("Please create 'snowflake.ini' in the same directory.")
            return None
            
        config.read(config_path)
        creds = config['snowflake']
        
        logger.info(f"Connecting to Snowflake account: {creds['account']}...")
        conn = snowflake.connector.connect(
            user=creds['user'],
            password=creds['password'],
            account=creds['account'],
            warehouse=creds.get('warehouse'),
            database=creds.get('database'),
            schema=creds.get('schema'),
            role=creds.get('role')
        )
        
        version = conn.cursor().execute("SELECT current_version()").fetchone()[0]
        logger.info(f"Snowflake connection successful! Version: {version}")
        return conn
        
    except configparser.NoSectionError:
        logger.error(f"Config file '{config_path}' must have a [snowflake] section.")
        return None
    except Exception as e:
        logger.error(f"Failed to connect to Snowflake: {e}")
        return None

def upload_files_to_stage(conn, local_dir, stage_name):
    """
    Uploads all .parquet files from a local directory to a Snowflake stage
    using cursor.execute() and correct Windows path formatting.
    """
    logger.info(f"Starting file upload to stage: @{stage_name}...")
    
    if not local_dir.exists():
        logger.error(f"Local data directory not found: {local_dir}")
        logger.error("Please run the 'generate_airline_scm_data.py' script first.")
        raise FileNotFoundError(f"Local directory not found: {local_dir}")

    files_to_upload = list(local_dir.glob("*.parquet"))
    
    if not files_to_upload:
        logger.warning(f"No .parquet files found in {local_dir}. Nothing to upload.")
        return
        
    cursor = conn.cursor()
    
    try:
        cursor.execute(f"USE DATABASE {SNOWFLAKE_DB}")
        cursor.execute(f"USE SCHEMA {SNOWFLAKE_SCHEMA}")
        
        for file_path in files_to_upload:
            file_name = file_path.name
            stage_path = f"@{stage_name}/{file_name}"
            
            # ==========================================================
            # AQUI ESTA LA SOLUCIÓN (Formateo manual de la ruta)
            # ==========================================================
            
            # 1. Obtener la ruta absoluta, ej: C:\Users\aloza\...\file.parquet
            local_path_str = str(file_path.resolve())
            
            # 2. Reemplazar '\' por '/', ej: C:/Users/aloza/.../file.parquet
            formatted_path = local_path_str.replace('\\', '/')
            
            # 3. Construir el comando PUT con 'file://' y comillas simples
            put_command = f"PUT 'file://{formatted_path}' {stage_path} AUTO_COMPRESS=TRUE OVERWRITE=TRUE"

            logger.info(f"Executing command: {put_command}")
            
            cursor.execute(put_command)
            
            logger.info(f"✓ Successfully uploaded {file_name}.")
            
    except Exception as e:
        logger.error(f"Error during file upload: {e}")
        raise e 
    finally:
        cursor.close()

def main():
    """Main execution function"""
    conn = None
    try:
        conn = connect_to_snowflake(CONFIG_FILE)
        
        if conn:
            upload_files_to_stage(conn, LOCAL_DATA_DIR, SNOWFLAKE_STAGE)
            logger.info("All files uploaded successfully.")
            
    except Exception as e:
        logger.error(f"Pipeline failed. See error above.")
    finally:
        if conn:
            conn.close()
            logger.info("Snowflake connection closed.")

if __name__ == "__main__":
    main()