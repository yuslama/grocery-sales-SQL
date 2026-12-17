-- PostgreSQL only. Run in a disposable database; originals are never modified.
CREATE SCHEMA foodyum_10a;
SET search_path = foodyum_10a, public;

CREATE TABLE input (
    source_row bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id text, product_type text, brand text, weight text, price text,
    average_units_sold text, year_added text, stock_location text
);
CREATE VIEW raw AS SELECT * FROM input;

-- Bounded lexical parsing avoids exceptions, infinity and pathological numerics.
CREATE FUNCTION number(value text) RETURNS numeric LANGUAGE sql IMMUTABLE AS $$
 SELECT CASE WHEN length(btrim(value)) <= 30
 AND btrim(value) ~ '^[+-]?[0-9]+([.][0-9]+)?$'
 THEN btrim(value)::numeric END
$$;

CREATE VIEW parsed AS
SELECT r.*,
 count(*) OVER (PARTITION BY btrim(product_id)) AS id_occurrences,
 CASE WHEN btrim(product_id) ~ '^[0-9]+$' THEN btrim(product_id) END AS id,
 number(regexp_replace(lower(btrim(weight)), '[[:space:]]*(grams|gram|kg|g)$', ''))
   * CASE WHEN lower(btrim(weight)) ~ 'kg$' THEN 1000 ELSE 1 END AS grams,
 number(price) AS price_number,
 number(average_units_sold) AS units_number,
 number(year_added) AS year_number
FROM raw r;

CREATE VIEW typed AS
SELECT p.*,
 CASE WHEN grams > 0 THEN grams END AS observed_weight,
 CASE WHEN price_number > 0 THEN price_number END AS observed_price,
 CASE WHEN units_number >= 0 AND trunc(units_number) = units_number
   THEN units_number END AS observed_units,
 CASE WHEN year_number BETWEEN 1900 AND 2022 AND trunc(year_number) = year_number
   THEN year_number::integer END AS observed_year,
 coalesce(nullif(btrim(product_type), ''), 'Unknown') AS normalized_type,
 coalesce(nullif(nullif(btrim(brand), ''), '-'), 'Unknown') AS normalized_brand,
 CASE WHEN nullif(btrim(stock_location), '') IS NULL THEN 'Unknown'
   WHEN upper(btrim(stock_location)) IN ('A','B','C','D')
   THEN upper(btrim(stock_location)) END AS normalized_location,
 jsonb_build_object(
 'product_id', CASE WHEN id IS NULL THEN 'invalid_id' WHEN id_occurrences > 1 THEN 'duplicate_id' ELSE 'observed' END,
 'product_type', CASE WHEN nullif(btrim(product_type), '') IS NULL THEN 'missing_to_unknown'
   WHEN btrim(product_type) NOT IN ('Produce','Meat','Dairy','Bakery','Snacks') THEN 'invalid_category' ELSE 'observed' END,
 'brand', CASE WHEN nullif(btrim(brand), '') IS NULL OR btrim(brand) = '-' THEN 'missing_to_unknown' ELSE 'observed' END,
 'weight', CASE WHEN nullif(btrim(weight), '') IS NULL THEN 'missing'
   WHEN grams IS NULL THEN 'malformed_or_unsupported_unit' WHEN grams <= 0 THEN 'nonpositive'
   WHEN lower(btrim(weight)) ~ 'kg$' THEN 'converted_kg_to_g'
   WHEN lower(btrim(weight)) ~ '(grams|gram|g)$' THEN 'parsed_grams' ELSE 'observed_numeric_grams' END,
 'price', CASE WHEN nullif(btrim(price), '') IS NULL THEN 'missing'
   WHEN price_number IS NULL THEN 'malformed' WHEN price_number <= 0 THEN 'nonpositive' ELSE 'observed' END,
 'average_units_sold', CASE WHEN nullif(btrim(average_units_sold), '') IS NULL THEN 'missing_to_zero'
   WHEN units_number IS NULL OR units_number < 0 OR trunc(units_number) <> units_number THEN 'invalid_nonnegative_integer' ELSE 'observed' END,
 'year_added', CASE WHEN nullif(btrim(year_added), '') IS NULL THEN 'missing_to_2022_assumption'
   WHEN year_number IS NULL OR year_number NOT BETWEEN 1900 AND 2022 OR trunc(year_number) <> year_number THEN 'invalid_snapshot_year' ELSE 'observed' END,
 'stock_location', CASE WHEN nullif(btrim(stock_location), '') IS NULL THEN 'missing_to_unknown'
   WHEN upper(btrim(stock_location)) IN ('A','B','C','D') THEN 'validated_uppercase' ELSE 'invalid_warehouse' END
 ) AS reasons
FROM parsed p;

-- Global, field-specific donors: positive observed values with unique valid IDs.
-- No category median and no imputed value can become a donor.
CREATE VIEW median_scope AS
SELECT 'global_valid_observed_unique_ids'::text AS scope,
 count(observed_weight) AS weight_donors, count(observed_price) AS price_donors,
 round((percentile_cont(0.5) WITHIN GROUP (ORDER BY observed_weight))::numeric, 2) AS weight_median,
 round((percentile_cont(0.5) WITHIN GROUP (ORDER BY observed_price))::numeric, 2) AS price_median
FROM typed WHERE id IS NOT NULL AND id_occurrences = 1;

CREATE VIEW normalized AS
SELECT t.*,
 CASE WHEN reasons->>'weight' = 'missing' THEN m.weight_median ELSE round(observed_weight,2) END AS weight_g,
 CASE WHEN reasons->>'price' = 'missing' THEN m.price_median ELSE round(observed_price,2) END AS price_usd,
 CASE WHEN reasons->>'average_units_sold' = 'missing_to_zero' THEN 0 ELSE observed_units END AS units_sold,
 CASE WHEN reasons->>'year_added' = 'missing_to_2022_assumption' THEN 2022 ELSE observed_year END AS reporting_year,
 reasons || jsonb_build_object(
 'weight', CASE WHEN reasons->>'weight' = 'missing' THEN
   CASE WHEN m.weight_median IS NULL THEN 'missing_no_valid_median' ELSE 'imputed_global_median' END ELSE reasons->>'weight' END,
 'price', CASE WHEN reasons->>'price' = 'missing' THEN
   CASE WHEN m.price_median IS NULL THEN 'missing_no_valid_median' ELSE 'imputed_global_median' END ELSE reasons->>'price' END
 ) AS transformation_reasons,
 reasons->>'weight' = 'missing' AND m.weight_median IS NOT NULL AS weight_imputed,
 reasons->>'price' = 'missing' AND m.price_median IS NOT NULL AS price_imputed,
 reasons->>'year_added' = 'missing_to_2022_assumption' AS year_imputed,
 reasons->>'average_units_sold' = 'missing_to_zero' AS units_imputed
FROM typed t CROSS JOIN median_scope m;

CREATE VIEW assessed AS
SELECT n.*, array_remove(ARRAY[
 CASE WHEN id IS NULL THEN 'invalid_id' END,
 CASE WHEN id_occurrences > 1 THEN 'duplicate_id' END,
 CASE WHEN reasons->>'product_type' = 'invalid_category' THEN 'invalid_category' END,
 CASE WHEN weight_g IS NULL OR weight_g <= 0 THEN 'unresolved_weight' END,
 CASE WHEN price_usd IS NULL OR price_usd <= 0 THEN 'unresolved_price' END,
 CASE WHEN units_sold IS NULL THEN 'unresolved_units' END,
 CASE WHEN reporting_year IS NULL THEN 'unresolved_year' END,
 CASE WHEN normalized_location IS NULL THEN 'invalid_warehouse'
   WHEN normalized_location='Unknown' THEN 'unresolved_warehouse' END
 ], NULL) AS rejection_reasons
FROM normalized n;
CREATE VIEW rejected AS SELECT * FROM assessed WHERE cardinality(rejection_reasons) > 0;
-- A duplicate or invalid ID blocks the entire reporting output before any join.
CREATE VIEW reporting AS SELECT * FROM assessed
WHERE cardinality(rejection_reasons) = 0
AND NOT EXISTS (SELECT 1 FROM typed WHERE id IS NULL OR id_occurrences > 1);
CREATE VIEW quality_summary AS
SELECT (SELECT count(*) FROM raw) AS raw_rows,
 (SELECT count(*) FROM rejected) AS rejected_rows,
 (SELECT count(*) FROM reporting) AS reporting_rows,
 CASE WHEN EXISTS (SELECT 1 FROM typed WHERE id IS NULL OR id_occurrences > 1)
   THEN (SELECT count(*) FROM assessed WHERE cardinality(rejection_reasons)=0)
   ELSE 0 END AS blocked_by_id_rows,
 CASE WHEN EXISTS (SELECT 1 FROM typed WHERE id IS NULL OR id_occurrences > 1)
   THEN 'BLOCKED_INVALID_OR_DUPLICATE_ID' ELSE 'IDS_VALID' END AS id_status;
CREATE VIEW field_counts AS
SELECT key AS field, value AS reason, count(*) AS row_count
FROM normalized CROSS JOIN LATERAL jsonb_each_text(transformation_reasons)
GROUP BY key, value;
CREATE VIEW field_metrics AS
SELECT field, sum(row_count) AS total_rows,
 coalesce(sum(row_count) FILTER (WHERE reason LIKE 'missing%' OR reason='imputed_global_median'),0) AS missing_rows,
 coalesce(sum(row_count) FILTER (WHERE reason='imputed_global_median' OR reason LIKE 'missing_to_%'),0) AS defaulted_rows,
 coalesce(sum(row_count) FILTER (WHERE reason='imputed_global_median' OR reason LIKE 'missing_to_%'),0)
   / nullif(sum(row_count),0)::numeric AS defaulted_share
FROM field_counts GROUP BY field;
CREATE VIEW category_comparison AS
WITH cohorts AS (
 SELECT normalized_type AS category, 'with_imputation'::text AS cohort, price_usd
 FROM reporting
 UNION ALL
 SELECT normalized_type, 'observed_only', price_usd FROM reporting
 WHERE NOT (weight_imputed OR price_imputed OR year_imputed OR units_imputed)
), summaries AS (
 SELECT category, cohort, count(*) AS rows,
 percentile_cont(0.5) WITHIN GROUP (ORDER BY price_usd) AS median_price
 FROM cohorts GROUP BY category, cohort
)
SELECT *, dense_rank() OVER (PARTITION BY cohort ORDER BY median_price DESC) AS price_rank
FROM summaries;
