# link_scaar_rikshia.R
#
# Links each person's first-ever SCAAR procedure to the RIKSHIA AMI admission
# it belongs to. Used to build SCAAR-based cohorts whose index date is the
# RIKSHIA admission date (the AMI debut), not the procedure date.
#
# Main entry point:
#   link_first_scaar_to_rikshia(con, max_stay_days = 30)
#
# Requires DuckDB views:
#   scaar_procedur  SCAAR procedures: LopNr, INTERDAT (procedure date)
#   rikshia         RIKSHIA admissions: LopNr, ADMISSION_DATE, DISCHARGE_DATE
#
# Rules:
#   - First procedure: the earliest INTERDAT per person over all SCAAR
#     records, whatever the procedure type. Every SCAAR record involves a
#     coronary angiography, so this is the person's first angiography in
#     SCAAR. Records with a missing INTERDAT are ignored.
#   - Candidate admissions: RIKSHIA admissions for the same LopNr where
#     ADMISSION_DATE <= first procedure date <= DISCHARGE_DATE. When
#     DISCHARGE_DATE is missing (e.g. in-hospital death) or before admission,
#     the stay is assumed to end max_stay_days after admission
#     (scaar_stay_end_sql()), so an undated admission cannot absorb
#     procedures years later.
#     A RIKSHIA registration with the same care-episode id (sos_mceid) as a
#     procedure on the first date is also a candidate when the procedure is
#     at most MCEID_MAX_GAP_DAYS (30) before admission or after discharge.
#     The id is the hospital episode the procedure was registered in, so it
#     holds when discharge dates are wrong or missing; it does not group
#     transfers between hospitals (one id per registration, registry check C
#     2026-10-08), so the date window is still needed. sos_mceid is used
#     only when both tables have it.
#   - Index admission: the earliest candidate admission. With inter-hospital
#     transfers, overlapping RIKSHIA stays can both contain the procedure;
#     the earliest one marks the AMI debut.
#
# Returns a lazy tbl with one row per person with any dated SCAAR record:
#   LopNr
#   ScaarFirstDate          first SCAAR procedure date, integer YYYYMMDD
#   Datum                   index admission date, integer YYYYMMDD; NA if unlinked
#   IndexDischargeDate      discharge date of the index admission, integer
#                           YYYYMMDD; NA if missing or unlinked
#   n_candidate_admissions  number of distinct candidate admission dates (0 = unlinked)
#   LinkedByMceid           1 if a RIKSHIA registration shares sos_mceid with a
#                           first-date procedure, else 0 (NA without sos_mceid)

library(DBI)
library(dplyr)
library(here)

source(here::here("R/utils/db_connect.R"))
if (!exists("stay_mceid_match_sql", mode = "function")) {
  source(here::here("R/variables/variables_scaar.R"))
}

link_first_scaar_to_rikshia <- function(con, max_stay_days = 30) {
  DBI::dbExecute(con, "
    CREATE OR REPLACE TEMP TABLE scaar_first_procedure AS
    SELECT LopNr, MIN(CAST(INTERDAT AS DATE)) AS first_procedure_date
    FROM scaar_procedur
    WHERE INTERDAT IS NOT NULL
    GROUP BY LopNr
  ")

  use_mceid <- "sos_mceid" %in% DBI::dbListFields(con, "scaar_procedur") &&
    "sos_mceid" %in% DBI::dbListFields(con, "rikshia")

  date_window_candidates <- sprintf("
    SELECT
      f.LopNr,
      CAST(r.ADMISSION_DATE AS DATE) AS admission_date,
      CAST(r.DISCHARGE_DATE AS DATE) AS discharge_date,
      0 AS by_mceid
    FROM scaar_first_procedure f
    JOIN rikshia r
      ON  r.LopNr = f.LopNr
      AND f.first_procedure_date >= CAST(r.ADMISSION_DATE AS DATE)
      AND f.first_procedure_date <= %s",
    scaar_stay_end_sql("r.ADMISSION_DATE", "r.DISCHARGE_DATE", max_stay_days))

  mceid_candidates <- "
    SELECT DISTINCT
      f.LopNr,
      CAST(r.ADMISSION_DATE AS DATE) AS admission_date,
      CAST(r.DISCHARGE_DATE AS DATE) AS discharge_date,
      1 AS by_mceid
    FROM scaar_first_procedure f
    JOIN scaar_procedur s
      ON  s.LopNr = f.LopNr
      AND CAST(s.INTERDAT AS DATE) = f.first_procedure_date
    JOIN rikshia r
      ON  r.LopNr = f.LopNr
      AND r.sos_mceid = s.sos_mceid
      AND f.first_procedure_date BETWEEN CAST(r.ADMISSION_DATE AS DATE) - %d
          AND GREATEST(COALESCE(CAST(r.DISCHARGE_DATE AS DATE), CAST(r.ADMISSION_DATE AS DATE)),
                       CAST(r.ADMISSION_DATE AS DATE)) + %d"

  DBI::dbExecute(con, paste(
    "CREATE OR REPLACE TEMP TABLE scaar_rikshia_candidates AS",
    date_window_candidates,
    if (use_mceid) paste("UNION ALL", sprintf(mceid_candidates, MCEID_MAX_GAP_DAYS, MCEID_MAX_GAP_DAYS)) else ""
  ))

  # Among duplicate RIKSHIA rows for the index admission, keep the latest
  # recorded discharge date so the stay window is not cut short.
  DBI::dbExecute(con, sprintf("
    CREATE OR REPLACE TEMP TABLE scaar_rikshia_link AS
    WITH index_admission AS (
      SELECT
        LopNr,
        MIN(admission_date) AS admission_date,
        COUNT(DISTINCT admission_date) AS n_candidate_admissions
      FROM scaar_rikshia_candidates
      GROUP BY LopNr
    ),
    index_discharge AS (
      SELECT c.LopNr, MAX(c.discharge_date) AS discharge_date
      FROM scaar_rikshia_candidates c
      JOIN index_admission i
        ON c.LopNr = i.LopNr AND c.admission_date = i.admission_date
      GROUP BY c.LopNr
    )
    SELECT
      f.LopNr,
      CAST(strftime(f.first_procedure_date, '%%Y%%m%%d') AS INTEGER) AS ScaarFirstDate,
      CAST(strftime(i.admission_date, '%%Y%%m%%d') AS INTEGER) AS Datum,
      CAST(strftime(d.discharge_date, '%%Y%%m%%d') AS INTEGER) AS IndexDischargeDate,
      COALESCE(i.n_candidate_admissions, 0) AS n_candidate_admissions,
      %s AS LinkedByMceid
    FROM scaar_first_procedure f
    LEFT JOIN index_admission i ON f.LopNr = i.LopNr
    LEFT JOIN index_discharge d ON f.LopNr = d.LopNr
    LEFT JOIN (
      SELECT LopNr, MAX(by_mceid) AS by_mceid FROM scaar_rikshia_candidates GROUP BY LopNr
    ) m ON f.LopNr = m.LopNr
  ", if (use_mceid) "COALESCE(m.by_mceid, 0)" else "CAST(NULL AS INTEGER)"))

  dplyr::tbl(con, "scaar_rikshia_link")
}
