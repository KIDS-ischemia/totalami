# variables_scaar.R
#
# Aggregated SCAAR procedure flags for a cohort, joined on the hospital stay
# window defined by ADMISSION_DATE (as Datum integer) and DISCHARGE_DATE (DATE).
#
# One row per (LopNr, Datum) is returned — the one-row-per-patient grain is
# preserved. If a patient had multiple procedures during the stay, they are
# summarised into aggregate columns.
#
# Main entry point:
#   add_scaar_flags(con, cohort_tbl, parquet_base,
#                  date_col = "Datum",
#                  id_col = "LopNr",
#                  discharge_date_col = "DISCHARGE_DATE")
#
# Requires the cohort_tbl to have:
#   - id_col          (LopNr)
#   - date_col        (Datum — integer YYYYMMDD, used as admission date)
#   - discharge_date_col (DISCHARGE_DATE — DATE type from RIKSHIA)
#
# Output columns added (all prefixed SCAAR_):
#   SCAAR_n_procedures   — total SCAAR rows during stay
#   SCAAR_had_angio      — 1 if any procedure has REGTYP 1 (angio) or 3 (angio + PCI)
#   SCAAR_had_pci        — 1 if any procedure has REGTYP 2 (PCI) or 3 (angio + PCI)
#
# REGTYP is the raw procedure type (SWEDEHEART variable list: 1 = Angio,
# 2 = PCI, 3 = Angio + PCI). The UCR-derived d_ANGIO and d_PCI are not used.
#   SCAAR_first_proc_date — date of earliest procedure in stay (DATE)
#   SCAAR_indikation     — INDIKATION value from the first procedure (earliest
#                          date, then earliest puncture time, then the lowest
#                          code, so the choice is the same in every run)
#
# The stay window runs from the admission date to the discharge date. When
# the discharge date is missing or before the admission date, the end is not
# known and the window ends SCAAR_UNKNOWN_STAY_DAYS (30) days after
# admission, as in add_scaar_delay_times() and link_first_scaar_to_rikshia().
# Duplicate records of the same admission use the latest discharge date.
#
# A procedure belongs to the stay when its date is within the stay window, or
# when its care-episode id (sos_mceid) is the id of one of the admission's
# RIKSHIA registrations and its date is at most MCEID_MAX_GAP_DAYS before
# admission or after discharge (or missing). The id holds when discharge
# dates are wrong or missing; the limit drops the few id matches that are
# years away from the stay (on the full delivery, 2026-10-08, the id-only
# matches were mostly a day before admission and a few were more than 30
# days away). The id is used
# when both the cohort and SCAAR have sos_mceid.

library(DBI)
library(dplyr)
library(here)

source(here::here("R/utils/db_connect.R"))

add_scaar_flags <- function(con, cohort_tbl,
                             parquet_base,
                             date_col          = "Datum",
                             id_col            = "LopNr",
                             discharge_date_col = "DISCHARGE_DATE") {

  # Register the SCAAR procedure table if not already present. Its location
  # (stem/ directory or stem.parquet) comes from registry_manifest.yaml.
  if (!DBI::dbExistsTable(con, "scaar_procedur")) {
    scaar_path <- registry_table_path(parquet_base, "scaar", "procedures", must_exist = FALSE)
    if (is.na(scaar_path)) {
      warning("SCAAR parquet not found under: ", registry_dir(parquet_base, "scaar"),
              "\nRun run_ingest(only = 'scaar') first. Skipping SCAAR flags.")
      return(cohort_tbl)
    }
    register_parquet(con, "scaar_procedur", scaar_path)
  }

  # Build cohort keys with stay window: one row per (id, admission date).
  # Duplicate records for the same admission can carry different discharge
  # dates; the latest is used so the flags are computed once per admission
  # and the join back cannot multiply rows.
  use_mceid <- scaar_mceid_available(con, cohort_tbl)
  cohort_keys_sql <- dbplyr::sql_render(
    cohort_tbl |>
      group_by(across(all_of(c(id_col, date_col)))) |>
      summarise(
        !!discharge_date_col := max(.data[[discharge_date_col]], na.rm = TRUE),
        mceids = !!stay_mceids_sql(use_mceid),
        .groups = "drop"
      )
  )

  # Join SCAAR procedures to the stay window, then aggregate:
  # INTERDAT (DATE) must fall within [admission date, stay end], where the
  # stay end is the discharge date, or admission + SCAAR_UNKNOWN_STAY_DAYS
  # when the discharge date is missing or before admission.
  DBI::dbExecute(con, sprintf("
    CREATE OR REPLACE TEMP TABLE scaar_flags AS
    SELECT
      c.%s,
      c.%s,
      COUNT(*)                                             AS SCAAR_n_procedures,
      MAX(CASE WHEN s.REGTYP IN (1, 3) THEN 1 ELSE 0 END) AS SCAAR_had_angio,
      MAX(CASE WHEN s.REGTYP IN (2, 3) THEN 1 ELSE 0 END) AS SCAAR_had_pci,
      MIN(s.INTERDAT)                                      AS SCAAR_first_proc_date,
      FIRST(s.INDIKATION ORDER BY s.INTERDAT,
            CAST(s.STICKDAT AS DATE) + CAST(s.STICKTID AS TIME) NULLS LAST,
            s.INDIKATION NULLS LAST)                       AS SCAAR_indikation
    FROM (%s) c
    JOIN scaar_procedur s
      ON  s.%s = c.%s
      AND (
            s.INTERDAT BETWEEN strptime(CAST(c.%s AS VARCHAR), '%%Y%%m%%d')::DATE AND %s
            OR %s
          )
    GROUP BY c.%s, c.%s
  ",
    id_col, date_col,
    cohort_keys_sql,
    id_col, id_col,
    date_col,
    scaar_stay_end_sql(sprintf("strptime(CAST(c.%s AS VARCHAR), '%%Y%%m%%d')::DATE", date_col),
                       sprintf("c.%s", discharge_date_col)),
    stay_mceid_match_sql(use_mceid, "c.mceids", "s.sos_mceid", "s.INTERDAT",
                         sprintf("strptime(CAST(c.%s AS VARCHAR), '%%Y%%m%%d')::DATE", date_col),
                         sprintf("c.%s", discharge_date_col)),
    id_col, date_col
  ))

  flags_tbl <- tbl(con, "scaar_flags")

  # Left join — patients with no SCAAR record during stay get NA → coerce to 0
  result <- cohort_tbl |>
    left_join(flags_tbl, by = c(id_col, date_col)) |>
    mutate(
      SCAAR_n_procedures = coalesce(SCAAR_n_procedures, 0L),
      SCAAR_had_angio    = coalesce(SCAAR_had_angio,    0L),
      SCAAR_had_pci      = coalesce(SCAAR_had_pci,      0L)
    )

  result
}

# sos_mceid is used to match SCAAR procedures to RIKSHIA stays when both the
# cohort and the SCAAR table have it.
scaar_mceid_available <- function(con, cohort_tbl) {
  "sos_mceid" %in% colnames(cohort_tbl) &&
    "sos_mceid" %in% DBI::dbListFields(con, "scaar_procedur")
}

# The care-episode ids of a stay's RIKSHIA registrations, as a list.
stay_mceids_sql <- function(use_mceid) {
  if (use_mceid) {
    dbplyr::sql("LIST(sos_mceid) FILTER (WHERE sos_mceid IS NOT NULL)")
  } else {
    dbplyr::sql("CAST(NULL AS BIGINT[])")
  }
}

MCEID_MAX_GAP_DAYS <- 30

# Days after admission at which a stay with an unknown end (discharge date
# missing or before admission) is taken to end.
SCAAR_UNKNOWN_STAY_DAYS <- 30

# SQL expression for the end of a stay: the discharge date, or admission +
# days when the discharge date is missing or before the admission date.
scaar_stay_end_sql <- function(admission_date, discharge_date, days = SCAAR_UNKNOWN_STAY_DAYS) {
  sprintf(
    "CASE WHEN CAST(%s AS DATE) >= CAST(%s AS DATE) THEN CAST(%s AS DATE)
          ELSE CAST(%s AS DATE) + %d END",
    discharge_date, admission_date, discharge_date, admission_date, as.integer(days)
  )
}

# SQL condition: the procedure's id is one of the stay's ids, and its date is
# missing or within MCEID_MAX_GAP_DAYS of the stay (admission to stay end;
# a stay end that is missing or before admission counts as the admission
# date).
stay_mceid_match_sql <- function(use_mceid, list_column, id_column,
                                 procedure_date, admission_date, stay_end) {
  if (!use_mceid) return("FALSE")
  sprintf(
    "(list_contains(%s, %s) AND (CAST(%s AS DATE) IS NULL OR CAST(%s AS DATE) BETWEEN
       CAST(%s AS DATE) - %d AND GREATEST(COALESCE(CAST(%s AS DATE), CAST(%s AS DATE)), CAST(%s AS DATE)) + %d))",
    list_column, id_column, procedure_date, procedure_date,
    admission_date, MCEID_MAX_GAP_DAYS, stay_end, admission_date, admission_date, MCEID_MAX_GAP_DAYS
  )
}
