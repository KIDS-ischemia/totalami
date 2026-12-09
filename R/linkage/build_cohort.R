# build_cohort.R
#
# Builds the cohort_base table from SwedehHeart.
# One row per SwedehHeart entry, keyed by lopnr + index_date.
# Writes the result to the derived/ directory as Parquet.
#
# Usage:
#   source("R/linkage/build_cohort.R")

library(arrow)
library(dplyr)
library(duckdb)
library(here)

source(here("R/utils/db_connect.R"))

build_cohort <- function(cfg) {
  parquet_path <- file.path(cfg$paths$parquet, "swedeheart")
  derived_path <- cfg$paths$derived

  dir.create(derived_path, recursive = TRUE, showWarnings = FALSE)

  # Read SwedehHeart parquet
  ds <- arrow::open_dataset(parquet_path)

  # TODO: Select and rename key columns from SwedeHeart

  # TODO: Define index_date variable
  # TODO: Add demographics and procedure variables

  cohort_base <- ds |>
    collect()

  # Write to derived/
  arrow::write_parquet(cohort_base,
                       file.path(derived_path, "cohort_base.parquet"))

  message("cohort_base written to: ", derived_path)
  invisible(cohort_base)
}
