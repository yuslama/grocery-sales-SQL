# FoodYum Grocery Product Catalog — PostgreSQL Normalization & Provenance Audit

![PostgreSQL](https://img.shields.io/badge/Database-PostgreSQL_16-4169E1?logo=postgresql&logoColor=white)
![Python](https://img.shields.io/badge/Verification-Python_3.12_%2B_psycopg-3776AB?logo=python&logoColor=white)
![BI](https://img.shields.io/badge/BI-Metabase_SQL_Dashboard-509EE3?logo=metabase&logoColor=white)
![Assertions](https://img.shields.io/badge/SQL_Assertions-24_Checks_Passing-2E7D32)

Staged PostgreSQL data-quality pipeline and audit suite for the **FoodYum** grocery catalog (`products.csv`: `1,700` product SKUs across 5 categories). Preserves the historical cleaning query (`grocery.sql`) and notebook (`notebook.ipynb`) untouched while adding an inspectable multi-stage PostgreSQL schema (`sql/10a_quality.sql`), explicit provenance flags separating `170` assumed-`2022` missing years from observed dates, deterministic unit parsing (`g` / `grams` / `kg`), quarantine gates, and automated disposable-Postgres verification scripts (`scripts/verify_10a.py`, `scripts/verify_10b.py`).

---

## Executive Audit Findings

| Audit Check | Observed Count (`products.csv`) | Provenance & Reconciliation Rule |
|---|---:|---|
| **Retained Product Rows** | **`1,700`** | `0` duplicate IDs; nominal digit-string IDs checked strictly without numeric coercion |
| **Missing `year_added` Fallback** | **`170` (`10.0%`)** | Mapped to `2022` per historical assignment bug context, explicitly flagged as `year_imputed` / `missing_to_2022_assumption` rather than a verified listing date |
| **Placeholder Brands (`-`)** | **`25` (`1.47%`)** | Mapped to `"Unknown"` while preserving raw source text beside normalized columns |
| **Weight & Price Imputation** | **`0` rows imputed** | No missing weights or prices exist in this snapshot; historical weight-median donor logic only sampled suffix-bearing rows (`' grams'`) |
| **Automated SQL Assertions** | **`24` checks (`10a` + `10b`)** | Verified locally on disposable PostgreSQL `16.2` across source snapshot and synthetic edge-case fixtures |

---

## Companion BI Visualization (Metabase SQL)

[![FoodYum Grocery Inventory Metabase Dashboard](https://raw.githubusercontent.com/yuslama/bi-analytics-dashboards/main/screenshots/foodyum-metabase.png)](https://github.com/yuslama/bi-analytics-dashboards)

*Metabase SQL audit dashboard ([bi-analytics-dashboards](https://github.com/yuslama/bi-analytics-dashboards)) keeping `170` assumed-`2022` fallback rows visually distinct from observed listing years across all five grocery categories.*

---

## Staged PostgreSQL Pipeline (`sql/10a_quality.sql`)

```mermaid
flowchart LR
  CSV["products.csv<br/>(1,700 rows)"] --> INP["foodyum_10a.input<br/>(Exact Raw Strings)"]
  INP --> PARSE["raw → parsed → typed<br/>(Strict Unit & Decimal Parsing)"]
  PARSE --> MED["median_scope → normalized<br/>(Global Valid Donors + Fallbacks)"]
  MED --> ASS["assessed<br/>(Row-Level JSON Reason Map)"]
  ASS --> REJ["rejected<br/>(Quarantined Invalid Rows)"]
  ASS --> REP["reporting<br/>(Clean Analytical Output + Provenance)"]
```

Key data-quality controls enforced in `sql/10a_quality.sql`:
- **No silent row loss:** `quality_summary` reconciles `raw = rejected + reporting + blocked` with per-row JSON rejection reason arrays.
- **Explicit unit normalization:** Recognizes numeric grams and case-insensitive `g`, `gram`, `grams`, and `kg` (`× 1,000`), rejecting scientific notation, commas, `NaN`, or non-positive values.
- **Warehouse governance:** Preserves `"Unknown"` fallback in `normalized_location` for missing warehouses while separately flagging `unresolved_warehouse` vs. `invalid_warehouse` codes.

---

## Repository Structure

```text
grocery-sales-SQL/
├── products.csv                 # Reference 1,700-row FoodYum catalog snapshot
├── grocery.sql                  # Original historical SQL queries (preserved unchanged)
├── notebook.ipynb               # Original exploratory notebook (preserved unchanged)
├── sql/
│   └── 10a_quality.sql          # Isolated foodyum_10a staged PostgreSQL schema & views
├── scripts/
│   ├── verify_10a.py            # Disposable PostgreSQL runner for 10A assertions & parity
│   └── verify_10b.py            # Full 10B runner: source parity + 4 legacy queries + synthetic fixtures
├── tests/
│   ├── 10a_assertions.sql       # Source-snapshot & gate invariants
│   └── 10b_assertions.sql       # Synthetic failure-mode, warehouse & imputation sensitivity tests
└── docs/
    ├── 10a.md                   # Stage definitions, parsing grammar & quality gates
    └── 10b.md                   # Recovered assignment rules & refresh verification guide
```

---

## Quickstart & Reproducibility

Runs against an ephemeral local PostgreSQL server via `uv` and `pgserver`—**no Docker daemon or database credentials required**:

```bash
# Run 10A source schema & parity verification
uv run --python 3.12 --with pgserver==0.1.4 --with 'psycopg[binary]==3.3.10' python scripts/verify_10a.py

# Run full 10B verification (source snapshot, legacy query checks & synthetic edge-case fixtures)
uv run --python 3.12 --with pgserver==0.1.4 --with 'psycopg[binary]==3.3.10' python scripts/verify_10b.py
```

Both scripts spin up a temporary PostgreSQL database outside the Git checkout, load `products.csv` via `COPY`, run all `24` assertions, verify deterministic rebuild repeatability, print aggregate results only, and clean up temporary database files automatically.

---

## Scope & Limitations

- **Historical assignment assumption:** Mapping `170` missing `year_added` values to `2022` reflects the original exercise’s system-bug prompt—not verified item launch dates.
- **Local verification only:** Disposable PostgreSQL tests and synthetic fixtures verify SQL cleaning determinism and failure handling, not production deployment, warehouse routing, or transaction-level sales velocity.
- **Unresolved vocabulary boundaries:** `1900–2022` valid year bounds and leading-zero ID equivalence remain documented assumptions rather than upstream business specifications (see [docs/10b.md](docs/10b.md)).
