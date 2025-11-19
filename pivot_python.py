import csv
import yaml
from dataclasses import dataclass
from datetime import date
from enum import StrEnum, auto
from typing import Any, Dict, List
from pathlib import Path

from ftfcu_appworx import Apwx, JobTime
from oracledb import Connection as DbConnection

__version__ = 1.00


class AppWorxEnum(StrEnum):
    TNS_SERVICE_NAME = auto()
    CONFIG_FILE_PATH = auto()
    OUTPUT_FILE_PATH = auto()

    def __str__(self):
        return self.name


@dataclass
class ScriptData:
    apwx: Apwx
    dbh: DbConnection
    config: Any


def run(apwx: Apwx) -> bool:
    """Main entry point for the Stock Pivot Report script"""
    script_data = initialize(apwx)
    print("Fetching symbol list...")

    symbols = get_symbol_list(script_data)
    print(f"Found {len(symbols)} symbols to process.")

    if not symbols:
        print("No symbols found — exiting.")
        write_csv_output(script_data, [])
        script_data.dbh.close()
        return True

    print("Fetching pivot data for each symbol...")
    all_rows = get_stock_pivot_data(script_data, symbols)

    if not all_rows:
        print("No data returned from pivot query.")
        write_csv_output(script_data, [])
    else:
        write_csv_output(script_data, all_rows)

    script_data.dbh.close()
    return True


def initialize(apwx: Apwx) -> ScriptData:
    """Initialize database and load configuration"""
    dbh = apwx.db_connect(autocommit=False)
    config = get_config(apwx)
    return ScriptData(apwx=apwx, dbh=dbh, config=config)


def get_symbol_list(script_data: ScriptData) -> List[Dict[str, Any]]:
    """Fetch symbol list from database using query in config.yaml"""
    sql = script_data.config.get("get_symbol_list")
    rows = execute_sql(script_data.dbh, sql, "SELECT")
    return rows


def get_stock_pivot_data(script_data: ScriptData, symbols: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    cusips = [s.get("SYMBOL") for s in symbols if s.get("SYMBOL")]
    symbol_list = ",".join(f"'{c}'" for c in cusips)
    sql_template = script_data.config.get("get_stock_pivot_data")
    sql = sql_template.replace("{symbol_list}", symbol_list)
    print("SQL:", sql)
    print("Executing PIVOT SQL with symbols:", symbol_list)
    rows = execute_sql(script_data.dbh, sql, "SELECT")
    if not rows:
        print("No rows found")
        return []
    return rows


def write_csv_output(script_data: ScriptData, records: List[Dict[str, Any]]) -> None:
    """Write CSV file with pivot report results"""
    current_date = date.today().strftime("%m-%d-%Y")
    out_dir = Path(script_data.apwx.args.OUTPUT_FILE_PATH)
    output_file_path = out_dir / f'stock_pivot_report_{current_date}.csv'

    if not records:
        with open(output_file_path, "w", newline="", encoding="utf-8") as csvfile:
            writer = csv.writer(csvfile)
            writer.writerow(["No data found"])
        print(f"Empty CSV file generated: {output_file_path}")
        return

    headers = list(records[0].keys())

    with open(output_file_path, "w", newline="", encoding="utf-8") as csvfile:
        writer = csv.DictWriter(csvfile, fieldnames=headers)
        writer.writeheader()
        writer.writerows(records)

    print(f"Report generated with {len(records)} records.")
    print(f"Output file saved at: {output_file_path}")


def execute_sql(conn: DbConnection, sql_statement: str, action: str) -> list[dict] | bool:
    """Executes provided SQL and returns data or success flag"""
    try:
        with conn.cursor() as cursor:
            if action.upper() == "SELECT":
                cursor.execute(sql_statement)

                column_names = [col[0] for col in cursor.description]
                cursor.rowfactory = lambda *args: dict(zip(column_names, args))
                return cursor.fetchall()

            else:
                raise ValueError(f"Unsupported SQL action: {action}")

    except Exception as e:
        print(f"SQL execution error: {e}")
        return [] if action.upper() == "SELECT" else False


def get_config(apwx: Apwx) -> Any:
    """Load configuration (YAML)"""
    with open(apwx.args.CONFIG_FILE_PATH, "r") as f:
        return yaml.safe_load(f)


def get_apwx() -> Apwx:
    """Get AppWorx instance"""
    return Apwx(["OSIUPDATE", "OSIUPDATE_PW"])


def parse_args(apwx: Apwx) -> Apwx:
    """Parse AppWorx arguments"""
    parser = apwx.parser
    parser.add_arg(AppWorxEnum.TNS_SERVICE_NAME, type=str, required=True)
    parser.add_arg(AppWorxEnum.CONFIG_FILE_PATH, type=r"(.yml|.yaml)$", required=True)
    parser.add_arg(AppWorxEnum.OUTPUT_FILE_PATH, type=str, required=True)
    apwx.parse_args()
    return apwx


if __name__ == "__main__":
    JobTime().print_start()
    run(parse_args(get_apwx()))
    JobTime().print_end()
