# Exploratory Analysis

This folder is for ad-hoc exploration, data inspection, and one-off scripts.

## Purpose

- **Schema inspection** — List columns, data types, unique values in converted Parquet files
- **Data quality checks** — Missing values, distributions, outliers
- **Registry comparisons** — See how ID variables match across registries
- **Quick prototyping** — Test variable creation logic before adding to `R/variables/`

## Files here are NOT committed

Use this folder for scripts that:
- You don't want in version control
- Are temporary and exploratory in nature
- Will be deleted or heavily revised

## How to use

```r
# Load libraries and config
library(arrow)
library(duckdb)
library(here)

cfg <- yaml::read_yaml(here("config.yaml"))

# Inspect a parquet file
ds <- arrow::open_dataset(file.path(cfg$paths$parquet, "rikshia"))
print(ds$schema)
head(ds, n = 100)

# Or use DuckDB for SQL queries
con <- DBI::dbConnect(duckdb::duckdb())
result <- DBI::dbGetQuery(con, 
  "SELECT COUNT(*) as n FROM read_parquet('/path/to/*.parquet')")
```

If you develop something worth keeping (e.g. a reusable diagnostic function), move it to `R/utils/` and add tests.
