# variables_dm_htn.R
#
# Composite baseline variables for diabetes and hypertension, combining PAR
# diagnoses and LMR dispensations. Code lists are in
# resources/variable_definitions_dm_htn.csv.
#
# Main entry point:
#   add_dm_htn_flags(con, cohort_tbl, parquet_base, lookback_days = 180,
#                    date_col = "Datum", id_col = "LopNr")
#
# Components (0/1), one per row of the definitions file:
#   DM_diagnosis, HTN_diagnosis, HTN_explaining_diagnosis
#       PAR diagnosis in any position, inpatient or outpatient, with
#       UTDATUMA (outpatient: INDATUMA) before the index date. No lower limit.
#   DM_drug, HTN_drug
#       LMR dispensation (EDATUM) in (index - lookback_days, index), the same
#       window as add_atc_flags(). Codes matching exclude_pattern do not count.
#
# Composites:
#   DM  = DM_diagnosis or DM_drug
#   HTN = HTN_diagnosis, or HTN_drug without an explaining diagnosis
#         (heart failure, cardiomyopathy, chronic kidney disease, dialysis)
#
#   LMR_complete_lookback = 1 when the whole lookback window lies after
#   2005-07-01, when LMR starts. Before that the drug components are 0 by
#   construction and DM / HTN rest on diagnoses alone.

library(dplyr)
library(DBI)
library(here)

source(here::here("R/utils/db_connect.R"))
if (!exists("register_par_diag_long", mode = "function")) {
  source(here::here("R/variables/variables_par.R"))
}
if (!exists("register_lmr_if_needed", mode = "function")) {
  source(here::here("R/variables/variables_lmr.R"))
}

LMR_START_DATE <- "2005-07-01"

add_dm_htn_flags <- function(con, cohort_tbl, parquet_base,
                             variable_defs_path = here::here("resources/variable_definitions_dm_htn.csv"),
                             lookback_days = 180,
                             date_col = "Datum", id_col = "LopNr") {
  defs <- read.csv(variable_defs_path, stringsAsFactors = FALSE, na.strings = "")
  expected <- c("DM_diagnosis", "DM_drug", "HTN_diagnosis", "HTN_drug", "HTN_explaining_diagnosis")
  if (!setequal(defs$column_name, expected)) {
    stop("DM/HTN definitions must define exactly: ", paste(expected, collapse = ", "))
  }

  if (!DBI::dbExistsTable(con, "par_diag_long")) {
    register_par_diag_long(con, parquet_base)
  }
  register_lmr_if_needed(con, parquet_base)

  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE TEMP TABLE dm_htn_keys AS
     SELECT DISTINCT
       %s AS LopNr,
       %s AS Datum,
       TRY_CAST(%s AS INTEGER) AS index_int,
       strptime(CAST(%s AS VARCHAR), '%%Y%%m%%d')::DATE AS index_date
     FROM (%s) c",
    id_col, date_col, date_col, date_col,
    dbplyr::sql_render(cohort_tbl |> select(all_of(c(id_col, date_col))))
  ))

  component_sql <- vapply(seq_len(nrow(defs)), function(i) {
    exclude <- defs$exclude_pattern[i]
    if (defs$source[i] == "par_diagnosis") {
      code <- "upper(trim(p.diag_code))"
      condition <- sprintf(
        "SELECT 1 FROM par_diag_long p
         WHERE p.LopNr = k.LopNr
           AND TRY_CAST(p.UTDATUMA AS INTEGER) < k.index_int
           AND regexp_matches(%s, '^(%s)')",
        code, defs$pattern[i]
      )
    } else if (defs$source[i] == "lmr") {
      code <- "l.ATC"
      condition <- sprintf(
        "SELECT 1 FROM lmr l
         WHERE l.LopNr = k.LopNr
           AND TRY_CAST(l.EDATUM AS DATE) > k.index_date - INTERVAL '%d' DAY
           AND TRY_CAST(l.EDATUM AS DATE) < k.index_date
           AND regexp_matches(%s, '^(%s)')",
        as.integer(lookback_days), code, defs$pattern[i]
      )
    } else {
      stop("Unknown source in DM/HTN definitions: ", defs$source[i])
    }
    if (!is.na(exclude)) {
      condition <- sprintf("%s\n           AND NOT regexp_matches(%s, '^(%s)')", condition, code, exclude)
    }
    sprintf("CASE WHEN EXISTS (%s) THEN 1 ELSE 0 END AS %s", condition, defs$column_name[i])
  }, character(1))

  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE TEMP TABLE dm_htn_flags AS
     SELECT
       k.LopNr AS %s,
       k.Datum AS %s,
       %s,
       CASE WHEN k.index_date - INTERVAL '%d' DAY >= DATE '%s' THEN 1 ELSE 0 END
         AS LMR_complete_lookback
     FROM dm_htn_keys k",
    id_col, date_col,
    paste(component_sql, collapse = ",\n       "),
    as.integer(lookback_days), LMR_START_DATE
  ))

  cohort_tbl |>
    left_join(dplyr::tbl(con, "dm_htn_flags"), by = c(id_col, date_col)) |>
    mutate(
      DM = if_else(DM_diagnosis == 1L | DM_drug == 1L, 1L, 0L),
      HTN = if_else(
        HTN_diagnosis == 1L | (HTN_drug == 1L & HTN_explaining_diagnosis == 0L),
        1L, 0L
      )
    )
}
