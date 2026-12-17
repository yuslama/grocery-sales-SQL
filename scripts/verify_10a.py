"""Run real PostgreSQL checks without printing source records or connection details.

Dependencies: pgserver==0.1.4, psycopg[binary]==3.3.10 (Python 3.12).
No persistent database or raw export is created in the checkout.
"""
import csv
import hashlib
import json
from pathlib import Path
import tempfile

import pgserver
import psycopg
from psycopg.rows import dict_row

ROOT = Path(__file__).resolve().parents[1]
FIELDS = ['product_id', 'product_type', 'brand', 'weight', 'price',
          'average_units_sold', 'year_added', 'stock_location']


def check(condition, label):
    if not condition:
        raise AssertionError(label)


def run(conn):
    conn.execute((ROOT / 'sql/10a_quality.sql').read_text())
    with (ROOT / 'products.csv').open(newline='') as source:
        reader = csv.DictReader(source)
        check(reader.fieldnames == FIELDS, 'source schema mismatch')
        with conn.cursor().copy('COPY foodyum_10a.input (' + ','.join(FIELDS) + ') FROM STDIN') as copy:
            for row in reader:
                copy.write_row([row[key] for key in FIELDS])
    counts = conn.execute('''SELECT (SELECT count(*) FROM raw) AS raw,
        (SELECT count(*) FROM typed) AS typed, (SELECT count(*) FROM rejected) AS rejected,
        (SELECT count(*) FROM reporting) AS reporting,
        (SELECT count(*) FROM typed WHERE id IS NULL OR id_occurrences>1) AS invalid_ids,
        (SELECT count(*) FROM normalized WHERE year_imputed) AS missing_years,
        (SELECT count(*) FROM typed WHERE reasons->>'brand'='missing_to_unknown') AS brand_anomalies''').fetchone()
    check(counts == dict(raw=1700, typed=1700, rejected=0, reporting=1700,
                        invalid_ids=0, missing_years=170, brand_anomalies=25), 'reference counts')
    ordered = conn.execute('SELECT to_jsonb(r) AS row FROM reporting r ORDER BY source_row').fetchall()
    digest = hashlib.sha256(json.dumps(ordered, default=str, sort_keys=True).encode()).hexdigest()
    check(conn.execute('SELECT sum(row_count) AS n FROM field_counts').fetchone()['n'] == 1700*8, 'field accounting')
    medians = conn.execute('SELECT * FROM median_scope').fetchone()
    categories = conn.execute('SELECT * FROM category_comparison ORDER BY cohort, category').fetchall()
    field_counts = conn.execute('SELECT * FROM field_counts ORDER BY field, reason').fetchall()
    field_metrics = conn.execute('SELECT * FROM field_metrics ORDER BY field').fetchall()
    quality = conn.execute('SELECT * FROM quality_summary').fetchone()
    # Historical source query executed in PostgreSQL against its expected typed table.
    conn.execute('''CREATE TEMP VIEW products AS SELECT product_id, product_type, brand, weight,
        NULLIF(price,'')::numeric AS price, NULLIF(average_units_sold,'')::numeric::integer AS average_units_sold,
        NULLIF(year_added,'')::numeric::integer AS year_added, stock_location FROM raw''')
    historical = (ROOT / 'grocery.sql').read_text().split('-- Task 2: Data Cleaning\n')[1].split('-- Task 3:')[0]
    historical_rows = conn.execute(historical).fetchall()
    check(len(historical_rows) == 1700, 'historical query row count')
    baseline = conn.execute('''SELECT count(*) AS suffix_donors,
        percentile_cont(0.5) WITHIN GROUP (ORDER BY replace(weight,' grams','')::numeric) AS weight_median
        FROM products WHERE weight LIKE '% grams' ''').fetchone()
    conn.commit()
    # Fixture assertions are isolated and rolled back, retaining the reference input.
    conn.execute((ROOT / 'tests/10a_assertions.sql').read_text())
    conn.rollback()
    # Reproduce the original query's failure on a synthetic unsupported unit.
    conn.execute("UPDATE input SET weight='2 lb' WHERE source_row=1")
    try:
        conn.execute(historical).fetchall()
    except psycopg.errors.InvalidTextRepresentation:
        historical_failure = 'expected InvalidTextRepresentation reproduced'
        conn.rollback()
    else:
        conn.rollback()
        raise AssertionError('historical unsupported unit should fail')
    return {'counts': counts, 'quality': quality, 'medians': medians, 'historical_suffix_median': baseline,
            'categories': categories, 'field_counts': field_counts,
            'field_metrics': field_metrics,
            'historical_failure': historical_failure, 'digest': digest}


def main():
    with tempfile.TemporaryDirectory(prefix='foodyum-10a-') as directory:
        server = pgserver.get_server(Path(directory) / 'pgdata', cleanup_mode='delete')
        try:
            with psycopg.connect(server.get_uri(), row_factory=dict_row) as conn:
                version = conn.execute('SHOW server_version').fetchone()['server_version']
                first = run(conn)
                conn.execute('DROP VIEW products')
                conn.execute('DROP SCHEMA foodyum_10a CASCADE')
                conn.commit()
                second = run(conn)
                check(first == second, 'repeatability: rebuilt ordered output and aggregates')
                print(json.dumps({'postgresql': version, 'status': 'PASS',
                    'fixture': str((ROOT / 'tests/10a_assertions.sql').read_text().count('ASSERT ')) + ' SQL assertions passed; duplicate blocking and unsupported-unit failure tested',
                    'repeatability': 'two independent schema builds identical', **first}, default=str, indent=2))
        finally:
            server.cleanup()


if __name__ == '__main__':
    main()
