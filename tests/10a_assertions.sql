-- Synthetic records only. Runner rolls back this entire fixture transaction.
TRUNCATE foodyum_10a.input RESTART IDENTITY;
INSERT INTO foodyum_10a.input
 (product_id, product_type, brand, weight, price, average_units_sold, year_added, stock_location)
VALUES
 ('1','Produce','-','602.61 grams','10','1','2022','a'),
 ('2','Produce','','0.5 kg','20','2',NULL,'B'),
 ('3','Meat','Fixture','100 g','30','3','2021','C'),
 ('4','Meat','Fixture','200','40','4','2020','D'),
 ('5','Dairy','Fixture',NULL,NULL,NULL,NULL,'A'),
 ('6','Snacks','Fixture','2 lb','5','1','2022','A'),
 ('7','Bakery','Fixture','-1 grams','0','1','2022','Z'),
 ('8','Bakery','Fixture','bad','NaN','1.5','2023','A');
DO $$ BEGIN
 ASSERT (SELECT weight_g = 602.61 FROM foodyum_10a.reporting WHERE id='1'), 'gram suffix';
 ASSERT (SELECT weight_g = 500 FROM foodyum_10a.reporting WHERE id='2'), 'kg conversion';
 ASSERT (SELECT weight_g = 100 FROM foodyum_10a.reporting WHERE id='3'), 'g suffix';
 ASSERT (SELECT weight_g = 200 FROM foodyum_10a.reporting WHERE id='4'), 'numeric grams';
 ASSERT (SELECT weight_median = 350 AND weight_donors=4 FROM foodyum_10a.median_scope), 'global valid donors';
 ASSERT (SELECT price_median = 20 AND price_donors=5 FROM foodyum_10a.median_scope), 'field-specific price donors';
 ASSERT (SELECT weight_g=350 AND price_usd=20 AND units_sold=0 AND year_imputed
   AND transformation_reasons->>'weight'='imputed_global_median'
   FROM foodyum_10a.reporting WHERE id='5'), 'traceable defaults';
 ASSERT (SELECT NOT year_imputed AND reporting_year=2022 AND year_added='2022'
   FROM foodyum_10a.reporting WHERE id='1'), 'genuine 2022';
 ASSERT (SELECT year_imputed AND reporting_year=2022 AND year_added IS NULL
   FROM foodyum_10a.reporting WHERE id='2'), 'assumed 2022';
 ASSERT (SELECT count(*)=3 FROM foodyum_10a.rejected), 'rejected counted once';
 ASSERT (SELECT count(*)=5 FROM foodyum_10a.reporting), 'eligible count';
 ASSERT (SELECT count(*) FROM foodyum_10a.raw) =
   (SELECT count(*) FROM foodyum_10a.rejected)+(SELECT count(*) FROM foodyum_10a.reporting), 'conservation';
 ASSERT (SELECT transformation_reasons->>'weight'='malformed_or_unsupported_unit'
   FROM foodyum_10a.rejected WHERE id='6'), 'unsupported unit';
 ASSERT NOT EXISTS (SELECT 1 FROM foodyum_10a.reporting WHERE weight_g <= 0 OR price_usd <= 0
   OR weight_g IS NULL OR price_usd IS NULL OR normalized_location IS NULL), 'reporting domains';
END $$;

-- Failure path: a duplicate blocks every reporting row, not just the duplicate.
INSERT INTO foodyum_10a.input (product_id) VALUES ('1');
DO $$ BEGIN
 ASSERT (SELECT count(*)=2 FROM foodyum_10a.rejected WHERE rejection_reasons @> ARRAY['duplicate_id']), 'duplicate diagnostic';
 ASSERT (SELECT count(*)=0 FROM foodyum_10a.reporting), 'duplicate blocks reporting';
 ASSERT (SELECT raw_rows = rejected_rows + reporting_rows + blocked_by_id_rows
   AND blocked_by_id_rows=4 AND id_status='BLOCKED_INVALID_OR_DUPLICATE_ID'
   FROM foodyum_10a.quality_summary), 'blocked rows reconciled';
END $$;

TRUNCATE foodyum_10a.input RESTART IDENTITY;
INSERT INTO foodyum_10a.input
 (product_id, product_type, brand, weight, price, average_units_sold, year_added, stock_location)
VALUES ('1','Dairy','Fixture',NULL,NULL,NULL,NULL,'A');
DO $$ BEGIN
 ASSERT (SELECT weight_median IS NULL AND price_median IS NULL AND weight_donors=0
   FROM foodyum_10a.median_scope), 'empty donor scope';
 ASSERT (SELECT transformation_reasons->>'weight'='missing_no_valid_median'
   AND transformation_reasons->>'price'='missing_no_valid_median' FROM foodyum_10a.rejected), 'unresolved medians';
 ASSERT (SELECT count(*)=0 FROM foodyum_10a.reporting), 'no fabricated median';
 ASSERT (SELECT defaulted_share=1 AND defaulted_rows=1 FROM foodyum_10a.field_metrics
   WHERE field='year_added'), 'per-field default share';
END $$;

-- Rounding must not allow tiny positive observations to enter as zero.
UPDATE foodyum_10a.input SET weight='0.001', price='0.001';
DO $$ BEGIN
 ASSERT (SELECT count(*)=1 FROM foodyum_10a.rejected), 'rounded nonpositive rejection';
END $$;

-- Missing IDs and malformed years also block or quarantine, without cast errors.
UPDATE foodyum_10a.input SET product_id=NULL, weight='10', price='10', year_added='999999999999999999999';
DO $$ BEGIN
 ASSERT (SELECT count(*)=0 FROM foodyum_10a.reporting), 'missing ID gate';
 ASSERT (SELECT rejection_reasons @> ARRAY['invalid_id','unresolved_year'] FROM foodyum_10a.rejected), 'invalid year safe parsing';
END $$;
