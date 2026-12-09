# variables_kom.R
#
# Comorbidity ("kom") flags from Patientregistret (PAR), as defined in the
# earlier TOTAL-AMI database (UCR's SAS program 3_rh_sos_db.sas, documented
# in icd_flaggor.doc). The code lists are in
# resources/variable_definitions_kom.csv.
#
# Main entry point:
#   add_kom_flags(con, cohort_tbl, parquet_base, variable_defs_path,
#                 date_col = "Datum", id_col = "LopNr",
#                 masking_path = active_masking_path(),
#                 index_stay_counts = TRUE)
#
# A flag is 1 when PAR has a matching code (prefix match, upper case) in any
# diagnosis position (HDIA, DIA1-DIA30) or operation column, inpatient or
# outpatient, under the row's date rule:
#   discharged_before_index  discharge date (UTDATUMA) < index date. The
#                            index stay does not count. Outpatient visits
#                            have no UTDATUMA; INDATUMA is used.
#   admitted_up_to_index     admission date (INDATUMA) <= index date. Used
#                            for chronic diseases (COPD, dementia, diabetes),
#                            so a diagnosis recorded during the index stay
#                            counts.
# Operation codes always use discharged_before_index.
#
# index_stay_counts = FALSE applies discharged_before_index to every row and
# renames the variables defined with admitted_up_to_index to
# <name>_before_index (kom_copd_before_index, kom_dementia_before_index,
# kom_diabetes_before_index). Used for the case-comparator set: cases have a
# hospital stay on the index date and comparators do not, so counting the
# index stay would give cases more chances to have a diagnosis recorded. The
# new names make sure these flags are never mistaken for the RIKSHIA cohort's
# kom_copd, kom_dementia and kom_diabetes, which count the index stay.
#
# ICD-9 (PAR inpatient 1987-1997) and ICD-10 codes are matched in the same
# columns without a date window: ICD-10 codes start with a letter, and the
# Swedish ICD-9 V-codes (V56A) have a letter in the fourth position.
#
# The same variable_name in several rows (kom_dialysis from diagnoses and
# from operation codes) gives one flag that is 1 if any of its rows matches.
#
# Masking: a flag whose codes are all truncated or blanked in the delivery
# (status "unavailable" in variable_availability(), from the rules named by
# code_masking in registry_manifest.yaml) is NA for everyone, because 0 would
# say that nobody has the condition. In v4 this is kom_thyroid_disease.
# Flags with some codes lost ("partial") stay 0/1. masking_path = NA turns
# this off.

library(dplyr)
library(DBI)
library(here)

source(here::here("R/utils/db_connect.R"))
if (!exists("register_par_diag_long", mode = "function")) {
  source(here::here("R/variables/variables_par.R"))
}
if (!exists("register_par_op_long", mode = "function")) {
  source(here::here("R/variables/variables_prior_coronary.R"))
}
if (!exists("definition_availability", mode = "function")) {
  source(here::here("R/ingest/check_code_masking.R"))
}

# ── Internal: read and check the definitions file ─────────────────────────

read_kom_definitions <- function(variable_defs_path) {
  defs <- read.csv(variable_defs_path, stringsAsFactors = FALSE, na.strings = character())

  required_columns <- c("variable_name", "source", "pattern", "date_rule")
  missing_columns <- setdiff(required_columns, names(defs))
  if (length(missing_columns) > 0) {
    stop("Kom definitions: missing columns: ", paste(missing_columns, collapse = ", "))
  }
  if (!all(defs$source %in% c("par_diagnosis", "par_operation"))) {
    stop("Kom definitions: source must be par_diagnosis or par_operation")
  }
  if (!all(defs$date_rule %in% c("discharged_before_index", "admitted_up_to_index"))) {
    stop("Kom definitions: date_rule must be discharged_before_index or admitted_up_to_index")
  }
  if (any(defs$source == "par_operation" & defs$date_rule != "discharged_before_index")) {
    stop("Kom definitions: operation codes have no admission date; use discharged_before_index")
  }
  if (!all(grepl("^kom_[a-z0-9_]+$", defs$variable_name))) {
    stop("Kom definitions: variable_name must be snake_case and start with kom_")
  }
  if (any(duplicated(defs[c("variable_name", "source")]))) {
    stop("Kom definitions: one row per variable_name and source")
  }
  if (any(defs$pattern == "")) {
    stop("Kom definitions: empty pattern")
  }

  # Column name for each row's partial flag, e.g. kom_dialysis_par_operation.
  defs$row_column <- paste0(defs$variable_name, "_", defs$source)
  defs
}

# Variables defined with admitted_up_to_index (the index stay counts).
kom_index_stay_variables <- function(defs) {
  unique(defs$variable_name[defs$date_rule == "admitted_up_to_index"])
}

# One MAX(CASE WHEN ...) per definition row: 1 if any of the person's codes
# matches the pattern (and, for discharged_before_index diagnoses, the stay
# ended before the index date).
kom_row_flag_sql <- function(pattern, date_rule, row_column) {
  date_condition <- ""
  if (date_rule == "discharged_before_index") {
    date_condition <- " AND discharged_before_index"
  }
  sprintf(
    "MAX(CASE WHEN regexp_matches(code, '^(%s)')%s THEN 1 ELSE 0 END) AS %s",
    pattern, date_condition, row_column
  )
}

# ── Main function ─────────────────────────────────────────────────────────

add_kom_flags <- function(con, cohort_tbl, parquet_base,
                          variable_defs_path = here::here("resources/variable_definitions_kom.csv"),
                          date_col = "Datum", id_col = "LopNr",
                          masking_path = active_masking_path(),
                          index_stay_counts = TRUE) {
  defs <- read_kom_definitions(variable_defs_path)
  availability <- definition_availability("kom", variable_defs_path, masking_path)
  unavailable <- availability$variable[availability$status == "unavailable"]

  if (!index_stay_counts) {
    renamed <- kom_index_stay_variables(defs)
    defs$date_rule <- "discharged_before_index"
    in_renamed <- defs$variable_name %in% renamed
    defs$variable_name[in_renamed] <- paste0(defs$variable_name[in_renamed], "_before_index")
    defs$row_column <- paste0(defs$variable_name, "_", defs$source)
    unavailable <- ifelse(unavailable %in% renamed, paste0(unavailable, "_before_index"), unavailable)
  }
  diag_defs <- defs[defs$source == "par_diagnosis", ]
  op_defs <- defs[defs$source == "par_operation", ]

  if (!DBI::dbExistsTable(con, "par_diag_long")) {
    register_par_diag_long(con, parquet_base)
  }
  if (nrow(op_defs) > 0 && !DBI::dbExistsTable(con, "par_op_long")) {
    register_par_op_long(con, parquet_base)
  }

  # Step 1: distinct cohort keys.
  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE TEMP TABLE kom_keys AS
     SELECT DISTINCT %s AS LopNr, %s AS Datum FROM (%s) c",
    id_col, date_col,
    dbplyr::sql_render(cohort_tbl |> select(all_of(c(id_col, date_col))))
  ))

  # Step 2: diagnoses admitted up to the index date (the wider of the two
  # rules), with a column telling whether the stay ended before the index
  # date. A valid stay has INDATUMA <= UTDATUMA, so this keeps every record
  # that either rule can use.
  DBI::dbExecute(con, "
    CREATE OR REPLACE TEMP TABLE kom_diag AS
    SELECT
      k.LopNr, k.Datum,
      upper(trim(p.diag_code)) AS code,
      COALESCE(TRY_CAST(p.UTDATUMA AS INTEGER) < TRY_CAST(k.Datum AS INTEGER), FALSE)
        AS discharged_before_index
    FROM kom_keys k
    INNER JOIN par_diag_long p
      ON k.LopNr = p.LopNr
     AND TRY_CAST(p.INDATUMA AS INTEGER) <= TRY_CAST(k.Datum AS INTEGER)
  ")

  diag_flags_sql <- vapply(seq_len(nrow(diag_defs)), function(i) {
    kom_row_flag_sql(diag_defs$pattern[i], diag_defs$date_rule[i], diag_defs$row_column[i])
  }, character(1))
  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE TEMP TABLE kom_diag_flags AS
     SELECT LopNr, Datum, %s
     FROM kom_diag
     GROUP BY LopNr, Datum",
    paste(diag_flags_sql, collapse = ",\n       ")
  ))

  # Step 3: operations from stays that ended before the index date.
  if (nrow(op_defs) > 0) {
    DBI::dbExecute(con, "
      CREATE OR REPLACE TEMP TABLE kom_op AS
      SELECT k.LopNr, k.Datum, upper(trim(p.op_code)) AS code
      FROM kom_keys k
      INNER JOIN par_op_long p
        ON k.LopNr = p.LopNr
       AND TRY_CAST(p.UTDATUMA AS INTEGER) < TRY_CAST(k.Datum AS INTEGER)
    ")

    op_flags_sql <- vapply(seq_len(nrow(op_defs)), function(i) {
      # Every operation row is discharged_before_index, already applied above.
      sprintf(
        "MAX(CASE WHEN regexp_matches(code, '^(%s)') THEN 1 ELSE 0 END) AS %s",
        op_defs$pattern[i], op_defs$row_column[i]
      )
    }, character(1))
    DBI::dbExecute(con, sprintf(
      "CREATE OR REPLACE TEMP TABLE kom_op_flags AS
       SELECT LopNr, Datum, %s
       FROM kom_op
       GROUP BY LopNr, Datum",
      paste(op_flags_sql, collapse = ",\n         ")
    ))
  }

  # Step 4: one flag per variable, 1 if any of its rows matched.
  variable_names <- unique(defs$variable_name)
  flag_sql <- vapply(variable_names, function(variable_name) {
    variable_rows <- defs[defs$variable_name == variable_name, ]
    table_alias <- ifelse(variable_rows$source == "par_diagnosis", "d", "o")
    parts <- sprintf("COALESCE(%s.%s, 0)", table_alias, variable_rows$row_column)
    sprintf("GREATEST(%s) AS %s", paste(parts, collapse = ", "), variable_name)
  }, character(1))

  op_join <- ""
  if (nrow(op_defs) > 0) {
    op_join <- "LEFT JOIN kom_op_flags o ON k.LopNr = o.LopNr AND k.Datum = o.Datum"
  }
  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE TEMP TABLE kom_flags AS
     SELECT k.LopNr AS %s, k.Datum AS %s, %s
     FROM kom_keys k
     LEFT JOIN kom_diag_flags d ON k.LopNr = d.LopNr AND k.Datum = d.Datum
     %s",
    id_col, date_col,
    paste(flag_sql, collapse = ",\n       "),
    op_join
  ))

  # Step 5: join back to the cohort; rows without a match get 0. Flags that
  # cannot be identified in this delivery (all codes masked) are NA.
  result <- cohort_tbl |>
    left_join(dplyr::tbl(con, "kom_flags"), by = c(id_col, date_col))
  for (variable_name in variable_names) {
    if (variable_name %in% unavailable) {
      result <- result |>
        mutate(!!variable_name := NA_integer_)
    } else {
      result <- result |>
        mutate(!!variable_name := coalesce(as.integer(!!sym(variable_name)), 0L))
    }
  }
  result
}
