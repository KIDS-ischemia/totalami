# variables_prior_coronary.R
#
# Flags for coronary events before the index date: prior myocardial
# infarction and prior coronary angiography or revascularisation. Used as
# exclusion criteria so that cases and comparators are free of known coronary
# disease at the index date, under the same rules.
#
# Main entry point:
#   add_prior_coronary_flags(con, cohort_tbl, parquet_base,
#                            variable_defs_path, gap_days = 0,
#                            date_col = "Datum", id_col = "LopNr")
#
# Sources and rules (an event is prior when its date < index date - gap_days):
#   PRIOR_scaar_procedure    any SCAAR record (angiography and/or PCI);
#                            date = INTERDAT
#   PRIOR_rikshia_admission  a RIKSHIA registration with an AMI code (I21, I22,
#                            ICD-9 410) in any discharge diagnosis; date =
#                            DISCHARGE_DATE, or ADMISSION_DATE when the
#                            discharge date is missing or before admission.
#                            Other registrations (angina, chest pain) are not
#                            prior coronary events here.
#   PRIOR_<variable_name>    PAR diagnoses (HDIA, DIA1-DIA30) or operation codes
#                            matching the definitions file; date = UTDATUMA
#                            (INDATUMA for outpatient visits)
#   PRIOR_any                1 if any of the flags above is 1
#
# gap_days > 0 treats events that end shortly before the index date as part
# of the index episode (e.g. a transfer from a hospital that is not in
# RIKSHIA), not as prior events.
#
# Requires views: scaar_procedur, rikshia. PAR views are registered on demand.

library(dplyr)
library(DBI)
library(here)

source(here::here("R/utils/db_connect.R"))
if (!exists("INDEX_AMI_PATTERN")) {
  source(here::here("R/variables/variables_rikshia.R"))
}
if (!exists("register_par_diag_long", mode = "function")) {
  source(here::here("R/variables/variables_par.R"))
}

# ── Internal: long-format view of PAR operation codes ─────────────────────
#
# Creates view "par_op_long" with columns LopNr, UTDATUMA, op_code.
# Two operation-code layouts are supported (column names in any case; the
# 2024 delivery has op1-op30 in both par_ov and par_sv):
#   - one column OP holding all codes separated by spaces
#   - separate columns OP1, OP2, ... (operation dates OPD1, ... are not used)
# Stops if neither is found.

par_operation_select <- function(con, view_name, date_expr) {
  columns <- DBI::dbListFields(con, view_name)
  numbered_op_columns <- grep("^OP[0-9]+$", columns, value = TRUE, ignore.case = TRUE)
  single_op_column <- columns[toupper(columns) == "OP"]

  if (length(single_op_column) == 1) {
    sprintf(
      "SELECT LopNr, %s AS UTDATUMA, unnest(string_split(trim(CAST(%s AS VARCHAR)), ' ')) AS op_code
       FROM %s WHERE %s IS NOT NULL",
      date_expr, single_op_column, view_name, single_op_column
    )
  } else if (length(numbered_op_columns) > 0) {
    sprintf(
      "SELECT LopNr, UTDATUMA, op_code FROM (
         SELECT LopNr, %s AS UTDATUMA, %s FROM %s
       ) UNPIVOT (op_code FOR op_column IN (%s))",
      date_expr,
      paste(numbered_op_columns, collapse = ", "),
      view_name,
      paste(numbered_op_columns, collapse = ", ")
    )
  } else {
    stop("No operation-code column (OP or OP1, OP2, ...) found in ", view_name)
  }
}

register_par_op_long <- function(con, parquet_base) {
  if (!DBI::dbExistsTable(con, "par_ov_raw") || !DBI::dbExistsTable(con, "par_sv_raw")) {
    register_parquet(con, "par_ov_raw", registry_table_path(parquet_base, "par_ov", "main"))
    register_parquet(con, "par_sv_raw", registry_table_path(parquet_base, "par_sv", "main"))
  }

  # Outpatient visits have no UTDATUMA; INDATUMA is used, as for diagnoses.
  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE VIEW par_op_long AS
     SELECT LopNr, UTDATUMA, upper(trim(op_code)) AS op_code
     FROM (%s UNION ALL %s) ops
     WHERE op_code IS NOT NULL AND trim(op_code) != ''",
    par_operation_select(con, "par_ov_raw", "INDATUMA"),
    par_operation_select(con, "par_sv_raw", "UTDATUMA")
  ))
  report_view("Registered view: par_op_long")
}

# ── Main function ─────────────────────────────────────────────────────────

add_prior_coronary_flags <- function(con, cohort_tbl, parquet_base,
                                     variable_defs_path = here::here("resources/variable_definitions_prior_coronary.csv"),
                                     gap_days = 0,
                                     date_col = "Datum", id_col = "LopNr") {
  defs <- read.csv(variable_defs_path, stringsAsFactors = FALSE)
  if (!all(defs$source %in% c("par_diagnosis", "par_operation"))) {
    stop("Prior coronary definitions: source must be par_diagnosis or par_operation")
  }

  if (!DBI::dbExistsTable(con, "par_diag_long")) {
    register_par_diag_long(con, parquet_base)
  }
  if (any(defs$source == "par_operation") && !DBI::dbExistsTable(con, "par_op_long")) {
    register_par_op_long(con, parquet_base)
  }

  # Cut-off date as integer YYYYMMDD: events strictly before it are prior.
  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE TEMP TABLE prior_coronary_keys AS
     SELECT DISTINCT
       %s AS LopNr,
       %s AS Datum,
       CAST(strftime(strptime(CAST(%s AS VARCHAR), '%%Y%%m%%d')::DATE - %d, '%%Y%%m%%d') AS INTEGER)
         AS cutoff_date
     FROM (%s) c",
    id_col, date_col, date_col, as.integer(gap_days),
    dbplyr::sql_render(cohort_tbl |> select(all_of(c(id_col, date_col))))
  ))

  par_flag_sql <- function(variable_name, source, pattern) {
    if (source == "par_diagnosis") {
      table <- "par_diag_long"
      code <- "upper(trim(p.diag_code))"
    } else {
      table <- "par_op_long"
      code <- "p.op_code"
    }
    sprintf(
      "CASE WHEN EXISTS (
         SELECT 1 FROM %s p
         WHERE p.LopNr = k.LopNr
           AND TRY_CAST(p.UTDATUMA AS INTEGER) < k.cutoff_date
           AND regexp_matches(%s, '^(%s)')
       ) THEN 1 ELSE 0 END AS PRIOR_%s",
      table, code, pattern, variable_name
    )
  }
  par_flags <- vapply(seq_len(nrow(defs)), function(i) {
    par_flag_sql(defs$variable_name[i], defs$source[i], defs$pattern[i])
  }, character(1))

  # Raw RIKSHIA discharge diagnoses present in the delivery.
  rikshia_diag <- intersect(paste0("DIAG", 1:31), DBI::dbListFields(con, "rikshia"))
  if (length(rikshia_diag) == 0) stop("RIKSHIA has no DIAG columns; PRIOR_rikshia_admission needs them")
  rikshia_diag_sql <- paste0("CAST(r.", rikshia_diag, " AS VARCHAR)", collapse = ", ")

  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE TEMP TABLE prior_coronary_flags AS
     SELECT
       k.LopNr AS %s,
       k.Datum AS %s,
       CASE WHEN EXISTS (
         SELECT 1 FROM scaar_procedur s
         WHERE s.LopNr = k.LopNr
           AND CAST(strftime(CAST(s.INTERDAT AS DATE), '%%Y%%m%%d') AS INTEGER) < k.cutoff_date
       ) THEN 1 ELSE 0 END AS PRIOR_scaar_procedure,
       CASE WHEN EXISTS (
         SELECT 1 FROM rikshia r
         WHERE r.LopNr = k.LopNr
           AND regexp_matches(upper(concat_ws(' ', %s)), '(^| )(%s)')
           AND CAST(strftime(CASE
                 WHEN CAST(r.DISCHARGE_DATE AS DATE) >= CAST(r.ADMISSION_DATE AS DATE)
                 THEN CAST(r.DISCHARGE_DATE AS DATE)
                 ELSE CAST(r.ADMISSION_DATE AS DATE) END, '%%Y%%m%%d') AS INTEGER)
               < k.cutoff_date
       ) THEN 1 ELSE 0 END AS PRIOR_rikshia_admission,
       %s
     FROM prior_coronary_keys k",
    id_col, date_col,
    rikshia_diag_sql, INDEX_AMI_PATTERN,
    paste(par_flags, collapse = ",\n       ")
  ))

  flag_names <- c(
    "PRIOR_scaar_procedure", "PRIOR_rikshia_admission",
    paste0("PRIOR_", defs$variable_name)
  )
  any_sql <- sprintf("CASE WHEN %s > 0 THEN 1 ELSE 0 END", paste(flag_names, collapse = " + "))

  cohort_tbl |>
    left_join(dplyr::tbl(con, "prior_coronary_flags"), by = c(id_col, date_col)) |>
    mutate(PRIOR_any = !!dbplyr::sql(any_sql))
}
