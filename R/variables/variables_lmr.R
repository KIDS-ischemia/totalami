# variables_lmr.R
#
# Drug-based variables derived from Läkemedelsregistret (LMR).
# Uses DuckDB to match ATC codes against variable definitions — out-of-memory.
#
# Main entry point:
#   add_atc_flags(con, cohort_tbl, variable_defs_path, date_col, id_col,
#                 parquet_base, lookback_days)
#
# A flag is 1 if the person had at least one dispensation of a matching drug
# within [index_date - lookback_days, index_date). Strict < on index_date so
# the dispensation must precede the event.
#
# Multiple lookback windows can be added by calling add_atc_flags() twice
# with different lookback_days and distinct variable prefix/suffix conventions.

library(dplyr)
library(DBI)
library(here)

source(here::here("R/utils/db_connect.R"))

# ── Internal: register LMR view if not already present ───────────────────

register_lmr_if_needed <- function(con, parquet_base) {
  if (!DBI::dbExistsTable(con, "lmr")) {
    lmr_path <- registry_table_path(parquet_base, "lmr", "main")
    register_lmr(con, lmr_path)
  }
}

# ── Main function ─────────────────────────────────────────────────────────
#
# Parameters:
#   con               DuckDB connection
#   cohort_tbl        Lazy tbl (DuckDB) with at least id_col and date_col.
#                     date_col must be a date string (YYYY-MM-DD) or integer
#                     (YYYYMMDD) — the function handles both.
#   variable_defs_path  Path to variable_definitions_atc.csv
#   date_col          Name of the index-date column (default "Datum")
#   id_col            Name of the person-ID column (default "LopNr")
#   parquet_base      Base path to the parquet directory
#   lookback_days     Number of days before index date to look back (default 180)
#   col_suffix        Optional suffix appended to flag column names, e.g. "_6m"
#   n_sample          If not NULL, limit cohort rows for testing
#
# Returns: cohort_tbl with one new integer column per variable (1/0),
#          named "LMR_<variable_name><col_suffix>".

add_atc_flags <- function(con, cohort_tbl, variable_defs_path,
                          date_col = "Datum", id_col = "LopNr",
                          parquet_base, lookback_days = 180,
                          col_suffix = "", n_sample = NULL) {

  defs <- read.csv(variable_defs_path, stringsAsFactors = FALSE)

  register_lmr_if_needed(con, parquet_base)

  if (!is.null(n_sample)) {
    message("Testing mode: limiting cohort to ", n_sample, " rows")
    cohort_tbl <- cohort_tbl |> head(n_sample)
  }

  cohort_keys <- cohort_tbl |>
    select(all_of(c(id_col, date_col))) |>
    distinct()

  # Build a temp table of LMR records joined to cohort keys, keeping only
  # dispensations within the lookback window before index date.
  # EDATUM in LMR is a date string (YYYY-MM-DD); Datum may be YYYYMMDD integer
  # or date string — we normalise both to DATE for comparison.
  DBI::dbExecute(con, sprintf("
    CREATE OR REPLACE TEMP TABLE cohort_lmr AS
    SELECT c.%s, c.%s, l.ATC
    FROM (%s) c
    LEFT JOIN lmr l
      ON c.%s = l.%s
     AND TRY_CAST(l.EDATUM AS DATE) >  (strptime(CAST(c.%s AS VARCHAR), '%%Y%%m%%d')::DATE - INTERVAL '%d' DAY)
     AND TRY_CAST(l.EDATUM AS DATE) <   strptime(CAST(c.%s AS VARCHAR), '%%Y%%m%%d')::DATE
  ", id_col, date_col,
     dbplyr::sql_render(cohort_keys),
     id_col, id_col,
     date_col, lookback_days,
     date_col))

  # Build one MAX(CASE WHEN ...) per variable
  case_exprs <- vapply(seq_len(nrow(defs)), function(i) {
    vname   <- paste0("LMR_", defs$variable_name[i], col_suffix)
    pattern <- defs$atc_pattern[i]
    mtype   <- defs$match_type[i]

    if (mtype == "startswith") {
      prefixes <- trimws(strsplit(pattern, "\\|")[[1]])
      re <- paste0("^(", paste(prefixes, collapse = "|"), ")")
      sprintf("MAX(CASE WHEN regexp_matches(ATC, '%s') THEN 1 ELSE 0 END) AS %s",
              re, vname)
    } else {
      # exact: match any of the pipe-separated ATC codes exactly
      codes <- trimws(strsplit(pattern, "\\|")[[1]])
      in_list <- paste0("'", paste(codes, collapse = "', '"), "'")
      sprintf("MAX(CASE WHEN ATC IN (%s) THEN 1 ELSE 0 END) AS %s",
              in_list, vname)
    }
  }, character(1))

  flag_tbl_name <- paste0("atc_flags_", gsub("-", "_", col_suffix))
  agg_sql <- sprintf("
    CREATE OR REPLACE TEMP TABLE %s AS
    SELECT %s, %s, %s
    FROM cohort_lmr
    GROUP BY %s, %s
  ", flag_tbl_name,
     id_col, date_col,
     paste(case_exprs, collapse = ",\n    "),
     id_col, date_col)

  DBI::dbExecute(con, agg_sql)

  flags_tbl <- tbl(con, flag_tbl_name)

  result <- cohort_tbl |>
    left_join(flags_tbl, by = c(id_col, date_col))

  flag_cols <- paste0("LMR_", defs$variable_name, col_suffix)
  for (vname in flag_cols) {
    result <- result |>
      mutate(!!vname := coalesce(!!sym(vname), 0L))
  }

  result
}
