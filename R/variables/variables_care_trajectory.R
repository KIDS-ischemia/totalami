# variables_care_trajectory.R
#
# Tables for following a person through the registries.
#
#   build_care_events(con, parquet_base, include_outpatient = FALSE)
#       One row per care contact or event, sorted by person and date:
#         LopNr, event_date, event_end_date, source, event_type, code,
#         record_id, care_chain_id
#       source / event_type / code:
#         rikshia      coronary_care_admission  DIAG1 (main discharge diagnosis)
#         scaar        angio, pci, angio_pci    INDIKATION (from REGTYP 1/2/3)
#         scaar_ct     coronary_ct              INDIKATION_MAIN
#         par_sv       inpatient_stay           HDIA (main diagnosis)
#         par_ov       outpatient_visit         HDIA (only if include_outpatient)
#         dors         death                    ULORSAK (underlying cause)
#         senutv       emigration               -
#       event_end_date is the discharge date for stays, otherwise the event
#       date. Incomplete DORS dates are set to the 15th (day 00) or 1 July
#       (month 0000), as in add_dors_death_dates(). record_id and
#       care_chain_id are sos_sid and sos_mceid where the source has them.
#
#   build_registry_presence(con, parquet_base)
#       One row per person found in any source, with n_<source>,
#       first_<source> and last_<source> for rikshia, scaar, scaar_ct,
#       par_sv, par_ov, lmr, dors and senutv. Useful for checking coverage
#       and linkage (e.g. SCAAR procedures without a RIKSHIA registration).
#
# Sources missing from a delivery are left out with a warning. Optional
# columns (sos_sid, sos_mceid, DIAG1) become NULL when absent.

library(DBI)
library(dplyr)
library(here)

source(here::here("R/utils/db_connect.R"))

# Registers each source table as a view; returns the names that exist.
register_trajectory_sources <- function(con, parquet_base) {
  sources <- list(
    rikshia = c("rikshia", "main"),
    scaar_procedur = c("scaar", "procedures"),
    scaar_ctprocedur = c("scaar", "ct_procedures"),
    par_sv_raw = c("par_sv", "main"),
    par_ov_raw = c("par_ov", "main"),
    lmr_raw = c("lmr", "main"),
    dors = c("dors", "main"),
    senutv = c("totalami", "senutv")
  )
  present <- character()
  for (view in names(sources)) {
    if (!DBI::dbExistsTable(con, view)) {
      path <- registry_table_path(parquet_base, sources[[view]][1], sources[[view]][2], must_exist = FALSE)
      if (is.na(path)) {
        warning("Source not found, left out of the care trajectory: ", view, call. = FALSE)
        next
      }
      if (view == "rikshia") register_rikshia(con, path) else register_parquet(con, view, path)
    }
    present <- c(present, view)
  }
  present
}

# Column reference if the view has it (any case), otherwise NULL.
column_or_null <- function(con, view, column) {
  columns <- DBI::dbListFields(con, view)
  found <- columns[toupper(columns) == toupper(column)][1]
  if (is.na(found)) "NULL" else sprintf('"%s"', found)
}

# YYYYMMDD text or number to DATE; NULL when it is not a valid date.
ymd_sql <- function(column) {
  sprintf("try_strptime(CAST(TRY_CAST(%s AS INTEGER) AS VARCHAR), '%%Y%%m%%d')::DATE", column)
}

build_care_events <- function(con, parquet_base, include_outpatient = FALSE) {
  present <- register_trajectory_sources(con, parquet_base)
  parts <- character()

  if ("rikshia" %in% present) {
    parts <- c(parts, sprintf(
      "SELECT LopNr, CAST(ADMISSION_DATE AS DATE) AS event_date,
              CAST(GREATEST(COALESCE(DISCHARGE_DATE, ADMISSION_DATE), ADMISSION_DATE) AS DATE) AS event_end_date,
              'rikshia' AS source, 'coronary_care_admission' AS event_type,
              CAST(%s AS VARCHAR) AS code, NULL AS record_id, CAST(%s AS VARCHAR) AS care_chain_id
       FROM rikshia",
      column_or_null(con, "rikshia", "DIAG1"), column_or_null(con, "rikshia", "sos_mceid")
    ))
  }
  if ("scaar_procedur" %in% present) {
    parts <- c(parts, sprintf(
      "SELECT LopNr, CAST(INTERDAT AS DATE), CAST(INTERDAT AS DATE),
              'scaar',
              CASE TRY_CAST(REGTYP AS INTEGER) WHEN 1 THEN 'angio' WHEN 2 THEN 'pci' WHEN 3 THEN 'angio_pci' ELSE 'scaar_unknown' END,
              CAST(TRY_CAST(%s AS INTEGER) AS VARCHAR), CAST(%s AS VARCHAR), CAST(%s AS VARCHAR)
       FROM scaar_procedur",
      column_or_null(con, "scaar_procedur", "INDIKATION"),
      column_or_null(con, "scaar_procedur", "sos_sid"),
      column_or_null(con, "scaar_procedur", "sos_mceid")
    ))
  }
  if ("scaar_ctprocedur" %in% present) {
    parts <- c(parts, sprintf(
      "SELECT LopNr, CAST(CTDAT AS DATE), CAST(CTDAT AS DATE), 'scaar_ct', 'coronary_ct',
              CAST(TRY_CAST(%s AS INTEGER) AS VARCHAR), CAST(%s AS VARCHAR), NULL
       FROM scaar_ctprocedur",
      column_or_null(con, "scaar_ctprocedur", "INDIKATION_MAIN"),
      column_or_null(con, "scaar_ctprocedur", "sos_sid")
    ))
  }
  if ("par_sv_raw" %in% present) {
    parts <- c(parts, sprintf(
      "SELECT LopNr, %s, COALESCE(%s, %s), 'par_sv', 'inpatient_stay',
              upper(trim(CAST(HDIA AS VARCHAR))), NULL, NULL
       FROM par_sv_raw",
      ymd_sql("INDATUMA"), ymd_sql("UTDATUMA"), ymd_sql("INDATUMA")
    ))
  }
  if (include_outpatient && "par_ov_raw" %in% present) {
    parts <- c(parts, sprintf(
      "SELECT LopNr, %s, %s, 'par_ov', 'outpatient_visit',
              upper(trim(CAST(HDIA AS VARCHAR))), NULL, NULL
       FROM par_ov_raw",
      ymd_sql("INDATUMA"), ymd_sql("INDATUMA")
    ))
  }
  if ("dors" %in% present) {
    # Incomplete dates: day 00 -> 15th, month 0000 -> 1 July.
    death_date <- "try_strptime(CASE
        WHEN substr(d, 5, 4) = '0000' THEN substr(d, 1, 4) || '0701'
        WHEN substr(d, 7, 2) = '00' THEN substr(d, 1, 6) || '15'
        ELSE d END, '%Y%m%d')::DATE"
    parts <- c(parts, sprintf(
      "SELECT LopNr, %s, %s, 'dors', 'death', upper(trim(CAST(ULORSAK AS VARCHAR))), NULL, NULL
       FROM (SELECT LopNr, ULORSAK, CAST(TRY_CAST(DODSDAT AS INTEGER) AS VARCHAR) AS d FROM dors)",
      death_date, death_date
    ))
  }
  if ("senutv" %in% present) {
    parts <- c(parts, sprintf(
      "SELECT LopNr, %s, %s, 'senutv', 'emigration', NULL, NULL, NULL FROM senutv",
      ymd_sql("SenUtvDatum"), ymd_sql("SenUtvDatum")
    ))
  }
  if (length(parts) == 0) stop("No care-trajectory sources found")

  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE VIEW care_events AS
     SELECT * FROM (
       %s
     ) e (LopNr, event_date, event_end_date, source, event_type, code, record_id, care_chain_id)
     WHERE event_date IS NOT NULL",
    paste(parts, collapse = "\n       UNION ALL\n       ")
  ))
  dplyr::tbl(con, "care_events")
}

build_registry_presence <- function(con, parquet_base) {
  present <- register_trajectory_sources(con, parquet_base)
  dates <- list(
    rikshia = list(view = "rikshia", date = "CAST(ADMISSION_DATE AS DATE)"),
    scaar = list(view = "scaar_procedur", date = "CAST(INTERDAT AS DATE)"),
    scaar_ct = list(view = "scaar_ctprocedur", date = "CAST(CTDAT AS DATE)"),
    par_sv = list(view = "par_sv_raw", date = ymd_sql("INDATUMA")),
    par_ov = list(view = "par_ov_raw", date = ymd_sql("INDATUMA")),
    lmr = list(view = "lmr_raw", date = "TRY_CAST(EDATUM AS DATE)"),
    dors = list(view = "dors", date = ymd_sql("DODSDAT")),
    senutv = list(view = "senutv", date = ymd_sql("SenUtvDatum"))
  )
  dates <- dates[vapply(dates, function(d) d$view %in% present, logical(1))]

  per_source <- vapply(names(dates), function(s) sprintf(
    "%s AS (SELECT LopNr, COUNT(*) AS n_%s, MIN(%s) AS first_%s, MAX(%s) AS last_%s
            FROM %s GROUP BY LopNr)",
    s, s, dates[[s]]$date, s, dates[[s]]$date, s, dates[[s]]$view
  ), character(1))
  persons <- paste(sprintf("SELECT LopNr FROM %s", names(dates)), collapse = " UNION ")
  selects <- paste(vapply(names(dates), function(s) sprintf(
    "COALESCE(%s.n_%s, 0) AS n_%s, %s.first_%s, %s.last_%s", s, s, s, s, s, s, s
  ), character(1)), collapse = ",\n       ")
  joins <- paste(sprintf("LEFT JOIN %s ON %s.LopNr = p.LopNr", names(dates), names(dates)), collapse = "\n     ")

  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE VIEW registry_presence AS
     WITH %s,
     persons AS (%s)
     SELECT p.LopNr,
       %s
     FROM persons p
     %s",
    paste(per_source, collapse = ",\n     "), persons, selects, joins
  ))
  dplyr::tbl(con, "registry_presence")
}
