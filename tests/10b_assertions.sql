-- Synthetic scenarios; executed in a transaction and rolled back by the runner.
TRUNCATE foodyum_10a.input RESTART IDENTITY;
INSERT INTO foodyum_10a.input
 (product_id, product_type, brand, weight, price, average_units_sold, year_added, stock_location)
VALUES
 ('1','Produce','Fixture','602.61 GRAMS','2','1','2022',' a '),
 ('2','Produce','Fixture','0.5 kg','100','1','2022',NULL),
 ('3','Produce','Fixture','0 gram','10','1','2022','Z'),
 ('4','Produce','Fixture','10 oz','10','1','2022',''),
 ('5','Produce','Fixture','-5','-2','1','2022','B');
DO $$ BEGIN
 ASSERT (SELECT weight_g=602.61 AND normalized_location='A' FROM reporting WHERE id='1'), 'case and whitespace normalization';
 ASSERT (SELECT normalized_location='Unknown' AND stock_location IS NULL
   AND transformation_reasons->>'stock_location'='missing_to_unknown'
   AND rejection_reasons @> ARRAY['unresolved_warehouse'] FROM rejected WHERE id='2'), 'missing warehouse retains fallback and review';
 ASSERT (SELECT normalized_location IS NULL AND stock_location='Z'
   AND rejection_reasons @> ARRAY['invalid_warehouse','unresolved_weight'] FROM rejected WHERE id='3'), 'invalid warehouse and zero weight';
 ASSERT (SELECT transformation_reasons->>'weight'='malformed_or_unsupported_unit'
   AND rejection_reasons @> ARRAY['unresolved_warehouse','unresolved_weight'] FROM rejected WHERE id='4'), 'unsupported unit with blank warehouse';
 ASSERT (SELECT rejection_reasons @> ARRAY['unresolved_weight','unresolved_price']
   FROM rejected WHERE id='5'), 'negative observations never imputed';
 ASSERT (SELECT missing_rows=2 AND defaulted_rows=2 FROM field_metrics WHERE field='stock_location'), 'warehouse missing counts';
 ASSERT (SELECT raw_rows=5 AND reporting_rows=1 AND rejected_rows=4 AND blocked_by_id_rows=0
   FROM quality_summary), 'multi-reason conservation';
END $$;

-- Category with no observations uses the explicit global donor scope, not a
-- fabricated category median. Contrast the all-missing global case in 10A.
TRUNCATE input RESTART IDENTITY;
INSERT INTO input (product_id,product_type,brand,weight,price,average_units_sold,year_added,stock_location)
VALUES ('1','Meat','Fixture','200','50','1','2022','A'),
       ('2','Dairy','Fixture',NULL,NULL,'1',NULL,'B');
DO $$ BEGIN
 ASSERT (SELECT weight_g=200 AND price_usd=50 AND weight_imputed AND price_imputed
   AND transformation_reasons->>'weight'='imputed_global_median' FROM reporting WHERE id='2'), 'all-missing category uses labeled global donors';
 ASSERT (SELECT weight_donors=1 AND price_donors=1 FROM median_scope), 'defaults not median donors';
 ASSERT NOT EXISTS (SELECT 1 FROM category_comparison WHERE category='Dairy' AND cohort='observed_only'), 'absent observed category has no invented rank';
END $$;

-- Sensitivity case: global price imputation really can reverse category ranks.
TRUNCATE input RESTART IDENTITY;
INSERT INTO input (product_id,product_type,brand,weight,price,average_units_sold,year_added,stock_location)
VALUES ('1','Produce','Fixture','100','10','1','2022','A'),
 ('2','Produce','Fixture','100',NULL,'1','2022','A'),
 ('3','Produce','Fixture','100',NULL,'1','2022','A'),
 ('4','Dairy','Fixture','100','20','1','2022','A'),
 ('5','Meat','Fixture','100','100','1','2022','A'),
 ('6','Meat','Fixture','100','100','1','2022','A'),
 ('7','Meat','Fixture','100','100','1','2022','A');
DO $$ BEGIN
 ASSERT (SELECT price_median=100 AND price_donors=5 FROM median_scope), 'sensitivity donor scope';
 ASSERT (SELECT price_rank=3 AND median_price=10 FROM category_comparison
   WHERE category='Produce' AND cohort='observed_only'), 'observed category rank';
 ASSERT (SELECT price_rank=1 AND median_price=100 FROM category_comparison
   WHERE category='Produce' AND cohort='with_imputation'), 'imputation changes rank';
 ASSERT (SELECT price_rank=2 FROM category_comparison WHERE category='Dairy' AND cohort='with_imputation'), 'dense tie rank';
 ASSERT (SELECT raw_rows=reporting_rows+rejected_rows+blocked_by_id_rows AND raw_rows=7
   FROM quality_summary), 'sensitivity conservation';
END $$;

-- Fixed point of normalized business values. This deliberately does not claim
-- that reingesting a cleaned export retains original provenance or flags.
CREATE TEMP TABLE canonical_10b AS SELECT id, normalized_type, normalized_brand,
 weight_g, price_usd, units_sold, reporting_year, normalized_location FROM reporting;
TRUNCATE input RESTART IDENTITY;
INSERT INTO input (product_id,product_type,brand,weight,price,average_units_sold,year_added,stock_location)
SELECT id,normalized_type,normalized_brand,weight_g::text,price_usd::text,
 units_sold::text,reporting_year::text,normalized_location FROM canonical_10b ORDER BY id;
DO $$ BEGIN
 ASSERT NOT EXISTS (
  (SELECT id,normalized_type,normalized_brand,weight_g,price_usd,units_sold,reporting_year,normalized_location FROM reporting
   EXCEPT ALL SELECT * FROM canonical_10b)
  UNION ALL
  (SELECT * FROM canonical_10b EXCEPT ALL
   SELECT id,normalized_type,normalized_brand,weight_g,price_usd,units_sold,reporting_year,normalized_location FROM reporting)
 ), 'normalized business values fixed point';
 ASSERT (SELECT raw_rows=7 AND reporting_rows=7 FROM quality_summary), 'replacement reload does not append';
END $$;
