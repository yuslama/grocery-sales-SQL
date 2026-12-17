"""10B PostgreSQL verification. Prints aggregates only, never exception values."""
import hashlib
import json
from pathlib import Path
import re
import sys
import tempfile

import pgserver
import psycopg
from psycopg.rows import dict_row

from verify_10a import ROOT, check, run


def extras(conn):
    queries = re.split(r'-- Task [1-4]:[^\n]*\n', (ROOT / 'grocery.sql').read_text())[1:]
    check(len(queries) == 4, 'historical query extraction')
    missing = conn.execute(queries[0]).fetchone()['missing_year']
    check(missing == 170, 'historical missing year query')
    ranges = conn.execute(queries[2]).fetchall()
    current_ranges = conn.execute('''SELECT normalized_type AS product_type,
        min(price_usd) AS min_price, max(price_usd) AS max_price
        FROM reporting GROUP BY normalized_type''').fetchall()
    order = lambda values: sorted(values, key=lambda row: row['product_type'])
    check(order(ranges) == order(current_ranges), 'historical versus reporting category ranges')
    detail = conn.execute(queries[3]).fetchall()
    check(len(detail) == 698, 'historical meat dairy selection')
    check(conn.execute('''SELECT count(*) AS n FROM reporting
        WHERE normalized_type IN ('Meat','Dairy') AND units_sold>10''').fetchone()['n'] == len(detail),
        'historical versus reporting detail count')
    # Compare normalized values privately; no source IDs or names are printed.
    historical = conn.execute(queries[1]).fetchall()
    current = conn.execute('''SELECT id AS product_id, normalized_type AS product_type,
        normalized_brand AS brand, weight_g AS weight, price_usd AS price,
        units_sold AS average_units_sold, reporting_year AS year_added,
        normalized_location AS stock_location FROM reporting''').fetchall()
    by_id = lambda values: sorted(values, key=lambda row: row['product_id'])
    check(by_id(historical) == by_id(current), 'source normalized values match historical CTE')
    sensitivity = conn.execute('''SELECT a.category, a.median_price AS all_median,
        o.median_price AS observed_median, a.rows AS all_rows, o.rows AS observed_rows,
        a.price_rank AS all_rank, o.price_rank AS observed_rank
        FROM category_comparison a LEFT JOIN category_comparison o
          ON a.category=o.category AND o.cohort='observed_only'
        WHERE a.cohort='with_imputation' ORDER BY a.category''').fetchall()
    # Source has every category in both cohorts; tests separately cover absence.
    check(len(sensitivity) == 5 and all(r['all_rank'] == r['observed_rank'] for r in sensitivity),
          'source ranking comparison')
    before = conn.execute('SELECT to_jsonb(r) AS row FROM assessed r ORDER BY source_row').fetchall()
    again = conn.execute('SELECT to_jsonb(r) AS row FROM assessed r ORDER BY source_row').fetchall()
    check(before == again, 'nonmutating repeated transformation')
    conn.commit()
    conn.execute((ROOT / 'tests/10b_assertions.sql').read_text())
    conn.rollback()
    restored = conn.execute('SELECT to_jsonb(r) AS row FROM assessed r ORDER BY source_row').fetchall()
    check(before == restored, 'fixture rollback restores source and provenance')
    conn.rollback()
    # Verify that the assertion harness really fails, not just a successful SELECT.
    try:
        conn.execute("DO $$ BEGIN ASSERT false, 'synthetic expected failure'; END $$")
    except psycopg.errors.AssertFailure:
        conn.rollback()
    else:
        raise AssertionError('expected assertion failure was not raised')
    check(conn.execute('SELECT to_jsonb(r) AS row FROM assessed r ORDER BY source_row').fetchall() == before,
          'failed transaction rollback retains previous source')
    conn.rollback()
    return {'historical_task_1_missing_years': missing,
            'historical_task_3_categories': len(ranges),
            'historical_task_4_selected_rows': len(detail),
            'historical_cte_value_equivalence': 'PASS on reference snapshot',
            'source_rank_changes': 0, 'category_comparison': sensitivity,
            'repeated_transformation': 'identical original values, normalized values and reasons',
            'fixture_rollback': 'exact source/provenance restoration',
            'negative_control': 'expected PostgreSQL AssertFailure caught'}


def main():
    with tempfile.TemporaryDirectory(prefix='foodyum-10b-') as directory:
        server = pgserver.get_server(Path(directory) / 'pgdata', cleanup_mode='delete')
        try:
            with psycopg.connect(server.get_uri(), row_factory=dict_row) as conn:
                version = conn.execute('SHOW server_version').fetchone()['server_version']
                first = run(conn)
                first_extra = extras(conn)
                conn.execute('DROP VIEW products')
                conn.execute('DROP SCHEMA foodyum_10a CASCADE')
                conn.commit()
                second = run(conn)
                second_extra = extras(conn)
                check(first == second and first_extra == second_extra, 'independent rebuild comparison')
                print(json.dumps({'status': 'PASS', 'postgresql': version,
                    'source_sha256': hashlib.sha256((ROOT / 'products.csv').read_bytes()).hexdigest(),
                    'sql_assertions_per_build': sum((ROOT / path).read_text().count('ASSERT ')
                        for path in ['tests/10a_assertions.sql','tests/10b_assertions.sql']),
                    'independent_builds': 2, 'reference': first, '10b': first_extra}, default=str, indent=2))
        finally:
            server.cleanup()


if __name__ == '__main__':
    try:
        main()
    except Exception as error:
        # Database exceptions can contain private input values or connection data.
        print('10B FAILED: ' + type(error).__name__ + '; details suppressed to protect source data.', file=sys.stderr)
        raise SystemExit(1) from None
