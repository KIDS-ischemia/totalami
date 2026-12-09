# check_parquet_columns.R
#
# Checks that every Parquet table and column the pipelines read exists, and
# reports each column's type. Reads schemas only, no data rows. Run it after
# ingesting a new delivery and before running any subproject.
#
# The required columns are listed in resources/required_parquet_columns.csv
# (registry, table, column). A column entry like "OP|OP1" passes when at least
# one of the alternatives exists. Names are compared without regard to case,
# as DuckDB does; the report shows the name as it is in the file. An empty
# table means the registry's whole directory of yearly files (RTB, LISA).
#
# Usage:
#   Rscript R/ingest/check_parquet_columns.R
#   source("R/ingest/check_parquet_columns.R")
#   result <- check_parquet_columns()
#
# Writes resources/metadata/parquet_column_check.csv (Git-ignored) with one
# row per requirement: status ok / missing / table_missing, the matching
# column name(s) and their Parquet types.

library(DBI)
library(duckdb)
library(here)

source(here::here("R/utils/db_connect.R"))

parquet_table_columns <- function(con, path) {
  source_glob <- if (grepl("\\.parquet$", path)) path else file.path(path, "*.parquet")
  DBI::dbGetQuery(con, sprintf(
    "DESCRIBE SELECT * FROM read_parquet('%s', union_by_name = true)", source_glob
  ))[, c("column_name", "column_type")]
}

check_parquet_columns <- function(
  cfg = yaml::read_yaml(here::here("config.yaml")),
  requirements_path = here::here("resources/required_parquet_columns.csv"),
  output_path = here::here("resources/metadata/parquet_column_check.csv")
) {
  requirements <- utils::read.csv(requirements_path,
    stringsAsFactors = FALSE, na.strings = character()
  )

  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  requirements$path <- NA_character_
  requirements$status <- NA_character_
  requirements$found_columns <- ""
  requirements$column_types <- ""

  tables <- unique(requirements[, c("registry", "table")])
  for (i in seq_len(nrow(tables))) {
    registry <- tables$registry[i]
    table <- tables$table[i]
    rows <- requirements$registry == registry & requirements$table == table

    if (table == "") {
      path <- registry_dir(cfg$paths$parquet, registry)
      has_files <- dir.exists(path) &&
        length(list.files(path, pattern = "\\.parquet$")) > 0
      if (!has_files) path <- NA_character_
    } else {
      path <- registry_table_path(cfg$paths$parquet, registry, table, must_exist = FALSE)
    }
    requirements$path[rows] <- path

    if (is.na(path)) {
      requirements$status[rows] <- "table_missing"
      next
    }

    schema <- parquet_table_columns(con, path)
    for (r in which(rows)) {
      alternatives <- strsplit(requirements$column[r], "|", fixed = TRUE)[[1]]
      found <- schema[toupper(schema$column_name) %in% toupper(alternatives), ]
      requirements$status[r] <- if (nrow(found) > 0) "ok" else "missing"
      requirements$found_columns[r] <- paste(found$column_name, collapse = "|")
      requirements$column_types[r] <- paste(found$column_type, collapse = "|")
    }
  }

  dir.create(dirname(output_path), recursive = TRUE, showWarnings = FALSE)
  utils::write.csv(requirements, output_path, row.names = FALSE, na = "")

  problems <- requirements[requirements$status != "ok", ]
  message(sprintf(
    "Checked %d required columns in %d tables: %d ok, %d missing, %d in missing tables.",
    nrow(requirements), nrow(tables),
    sum(requirements$status == "ok"),
    sum(requirements$status == "missing"),
    sum(requirements$status == "table_missing")
  ))
  if (nrow(problems) > 0) {
    message("Not found:")
    for (r in seq_len(nrow(problems))) {
      message(sprintf(
        "  %-9s %-16s %-14s %s",
        problems$registry[r], problems$table[r], problems$column[r], problems$status[r]
      ))
    }
  }
  message("Full report: ", output_path)

  invisible(requirements)
}

if (sys.nframe() == 0L) {
  check_parquet_columns()
}
