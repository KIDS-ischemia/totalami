# variables_outcomes.R
#
# Dates of the first non-death outcome events after the index date. Code
# lists and rules are in resources/variable_definitions_outcomes.csv.
#
# Main entry point:
#   add_outcome_dates(con, cohort_tbl, parquet_base,
#                     date_col = "Datum", id_col = "LopNr")
#
# For each row of the definitions file (AMIDate, StrokeDate, HFHospDate) the
# output is the earliest event date as integer YYYYMMDD, NA if none:
#   - New AMI, days 1-30: a new RIKSHIA registration with an AMI code in any
#     raw discharge diagnosis (DIAG1-DIAG31; UCR's d_AMI is not used) that
#     starts after the index stay has ended and is not a transfer from
#     another hospital or unit (TRANSFERREDPATIENT 2-4).
#   - New AMI from day 31, stroke and HF hospitalisation: a PAR inpatient
#     stay with the main diagnosis (HDIA) that starts more than blanking_days
#     after index (30 for AMI, 7 for stroke and HF) and after the index stay
#     has ended.
#
# The index stay is the hospital stay around the index registration. It
# starts with the RIKSHIA registrations admitted on the index date (several
# records of one admission are one stay, ending at the latest valid
# discharge) and a PAR inpatient stay admitted the same day. A RIKSHIA
# registration or PAR inpatient stay admitted on or before the current end
# (no extra tolerance) belongs to it and moves the end to its discharge;
# repeated until nothing extends it. So transfers between hospitals and
# wards, including wards that do not register in RIKSHIA, are one stay,
# while a readmission the day after the last discharge is a new event. A
# RIKSHIA discharge date that is missing or before admission makes the end
# unknown: IndexStayEndUnknown = 1, no RIKSHIA AMI is counted in days 1-30
# (the stay is taken to last 30 days), and the PAR events use the blanking
# days alone. PAR stays never start the chain and are used only with a valid
# discharge date. Without a RIKSHIA registration on the index date
# (comparators) the stay ends on the index date.
#
# Reasons and checks on the delivered data: docs/development_decisions.md.
#
# Event indicators and times are derived in each pipeline's follow-up step,
# where CensorDate is known. MACEDate (CV death, AMI, stroke) and
# MACEHFDate (also HF hospitalisation) are derived there too.

library(dplyr)
library(DBI)
library(here)

source(here::here("R/utils/db_connect.R"))
if (!exists("register_par_diag_long", mode = "function")) {
  source(here::here("R/variables/variables_par.R"))
}

add_outcome_dates <- function(con, cohort_tbl, parquet_base,
                              variable_defs_path = here::here("resources/variable_definitions_outcomes.csv"),
                              date_col = "Datum", id_col = "LopNr") {
  defs <- read.csv(variable_defs_path, stringsAsFactors = FALSE, na.strings = "")

  # par_sv_raw is registered together with the long diagnosis view.
  if (!DBI::dbExistsTable(con, "par_sv_raw")) {
    register_par_diag_long(con, parquet_base)
  }
  if (!DBI::dbExistsTable(con, "rikshia")) {
    register_rikshia(con, registry_table_path(parquet_base, "rikshia", "main"))
  }

  # index_stay_end: end of the index stay including transfers (see the file
  # header). stays: one row per RIKSHIA registration, with the discharge date
  # replaced by admission + unknown_end_days when it is missing or before
  # the admission. The recursive part follows the chain: a registration
  # admitted after the index date but on or before the current end, and
  # discharged after it, moves the end forward. The end only grows, so the
  # recursion stops.
  unknown_end_days <- 30L
  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE TEMP TABLE outcome_keys AS
     WITH RECURSIVE keys AS (
       SELECT DISTINCT
         %s AS LopNr,
         %s AS Datum,
         strptime(CAST(%s AS VARCHAR), '%%Y%%m%%d')::DATE AS index_date
       FROM (%s) c
     ),
     -- One row per person and admission date: duplicate records of the
     -- same admission are one stay, whose end is the latest valid discharge
     -- among them. Only if none of them has a valid discharge is the end
     -- unknown (taken as admission + unknown_end_days).
     stays AS (
       SELECT
         LopNr, admission_date,
         COALESCE(MAX(valid_end), admission_date + %d) AS stay_end,
         MAX(valid_end) IS NULL AS end_unknown
       FROM (
         SELECT
           r.LopNr,
           CAST(r.ADMISSION_DATE AS DATE) AS admission_date,
           CASE
             WHEN CAST(r.DISCHARGE_DATE AS DATE) >= CAST(r.ADMISSION_DATE AS DATE)
             THEN CAST(r.DISCHARGE_DATE AS DATE)
           END AS valid_end
         FROM rikshia r
         WHERE r.LopNr IN (SELECT LopNr FROM keys) AND r.ADMISSION_DATE IS NOT NULL
       ) records
       GROUP BY LopNr, admission_date
     ),
     -- PAR inpatient stays with a valid discharge date. They extend the chain
     -- like RIKSHIA registrations (a leg in a ward that does not register in
     -- RIKSHIA, e.g. thoracic surgery), but never make its end unknown and
     -- never start one: the chain starts only from a RIKSHIA registration.
     par_stays AS (
       SELECT LopNr, admission_date, MAX(discharge_date) AS stay_end, FALSE AS end_unknown
       FROM (
         SELECT p.LopNr,
                try_strptime(CAST(p.INDATUMA AS VARCHAR), '%%Y%%m%%d')::DATE AS admission_date,
                try_strptime(CAST(p.UTDATUMA AS VARCHAR), '%%Y%%m%%d')::DATE AS discharge_date
         FROM par_sv_raw p
         WHERE p.LopNr IN (SELECT LopNr FROM keys)
       ) par
       WHERE admission_date IS NOT NULL AND discharge_date >= admission_date
       GROUP BY LopNr, admission_date
     ),
     chain AS (
       -- Start: the RIKSHIA stay admitted on the index date, extended by a
       -- PAR stay admitted the same day that ends later (the same hospital
       -- stay recorded in PAR); without a RIKSHIA stay (comparators) the
       -- stay ends on the index date.
       SELECT k.LopNr, k.Datum, k.index_date,
              CASE WHEN s.LopNr IS NULL THEN k.index_date
                   ELSE GREATEST(s.stay_end, COALESCE(p.stay_end, s.stay_end)) END AS stay_end,
              COALESCE(s.end_unknown, FALSE) AS end_unknown
       FROM keys k
       LEFT JOIN stays s
         ON s.LopNr = k.LopNr AND s.admission_date = k.index_date
       LEFT JOIN par_stays p
         ON p.LopNr = k.LopNr AND p.admission_date = k.index_date
       UNION
       -- Transfers: admitted after the index date, on or before the current
       -- end, and ending later.
       SELECT c.LopNr, c.Datum, c.index_date, s.stay_end, s.end_unknown
       FROM chain c
       JOIN (SELECT * FROM stays UNION ALL SELECT * FROM par_stays) s
         ON  s.LopNr = c.LopNr
         AND s.admission_date >  c.index_date
         AND s.admission_date <= c.stay_end
         AND s.stay_end       >  c.stay_end
     )
     -- par_blank_from: PAR events must start after this date (as well as
     -- after the blanking days), so a transfer leg of a long index stay is
     -- not an outcome. It is the end of the index stay when that is known,
     -- else the index date (the blanking days alone apply, as before).
     SELECT LopNr, Datum, index_date,
            MAX(stay_end) AS index_stay_end,
            CAST(BOOL_OR(end_unknown) AS INTEGER) AS IndexStayEndUnknown,
            CASE WHEN BOOL_OR(end_unknown) THEN index_date ELSE MAX(stay_end) END AS par_blank_from
     FROM chain
     GROUP BY LopNr, Datum, index_date",
    id_col, date_col, date_col,
    dbplyr::sql_render(cohort_tbl |> select(all_of(c(id_col, date_col)))),
    unknown_end_days
  ))

  # A new RIKSHIA registration is not a new event when the patient was
  # transferred to it from another hospital or unit: RIKSHIA's
  # TRANSFERREDPATIENT ("Överflyttad från") 2 = other hospital, 3 = other
  # unit within the hospital, 4 = hospital that does not register in
  # SWEDEHEART. 0 (came directly), 1 (ambulance redirected to the PCI
  # hospital) and missing (mostly before 2006) count.
  not_transferred <- if ("TRANSFERREDPATIENT" %in% DBI::dbListFields(con, "rikshia")) {
    "\n          AND COALESCE(TRY_CAST(r.TRANSFERREDPATIENT AS INTEGER), 0) NOT IN (2, 3, 4)"
  } else {
    ""
  }

  outcome_sql <- vapply(seq_len(nrow(defs)), function(i) {
    par_date <- sprintf(
      "(SELECT MIN(TRY_CAST(p.INDATUMA AS INTEGER)) FROM par_sv_raw p
        WHERE p.LopNr = k.LopNr
          AND TRY_CAST(p.INDATUMA AS INTEGER) >
              CAST(strftime(GREATEST(k.index_date + %d, k.par_blank_from), '%%Y%%m%%d') AS INTEGER)
          AND regexp_matches(upper(trim(CAST(p.HDIA AS VARCHAR))), '^(%s)'))",
      as.integer(defs$blanking_days[i]), defs$pattern[i]
    )
    if (defs$rikshia_window_days[i] == 0) {
      return(sprintf("%s AS %s", par_date, defs$column_name[i]))
    }

    rikshia_diagnoses <- sprintf(
      "upper(concat_ws(' ', %s))",
      paste0("CAST(r.DIAG", 1:31, " AS VARCHAR)", collapse = ", ")
    )
    rikshia_date <- sprintf(
      "(SELECT MIN(CAST(strftime(CAST(r.ADMISSION_DATE AS DATE), '%%Y%%m%%d') AS INTEGER))
        FROM rikshia r
        WHERE r.LopNr = k.LopNr
          AND CAST(r.ADMISSION_DATE AS DATE) > k.index_stay_end
          AND CAST(r.ADMISSION_DATE AS DATE) <= k.index_date + %d
          AND regexp_matches(%s, '(^| )(%s)')%s)",
      as.integer(defs$rikshia_window_days[i]), rikshia_diagnoses, defs$rikshia_diag_pattern[i],
      not_transferred
    )
    # LEAST ignores NULL, so a date from either source is kept.
    sprintf("LEAST(%s, %s) AS %s", rikshia_date, par_date, defs$column_name[i])
  }, character(1))

  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE TEMP TABLE outcome_dates AS
     SELECT k.LopNr AS %s, k.Datum AS %s, k.IndexStayEndUnknown, %s
     FROM outcome_keys k",
    id_col, date_col, paste(outcome_sql, collapse = ",\n       ")
  ))

  cohort_tbl |>
    left_join(dplyr::tbl(con, "outcome_dates"), by = c(id_col, date_col))
}

# Outcomes that get _event and _days columns in the follow-up step, in output
# order. The composites are added by add_mace_dates() before this is used.
OUTCOME_DATE_COLUMNS <- c("AMIDate", "StrokeDate", "HFHospDate", "MACEDate", "MACEHFDate")

# Composite endpoints (integer YYYYMMDD; LEAST ignores missing dates):
#   MACEDate    3-point MACE: CV death, AMI or stroke
#   MACEHFDate  3-point MACE or HF hospitalisation
add_mace_dates <- function(cohort_tbl) {
  cohort_tbl |>
    mutate(
      MACEDate = sql("LEAST(CVDeathDate, AMIDate, StrokeDate)"),
      MACEHFDate = sql("LEAST(CVDeathDate, AMIDate, StrokeDate, HFHospDate)")
    )
}

# Name stem used for the derived columns: "AMIDate" -> "AMI".
outcome_stem <- function(date_column) sub("Date$", "", date_column)

# SQL select-list fragment for the follow-up step (DuckDB). For each outcome:
#   <stem>_event  1 if the event date is on or before CensorDate
#   <stem>_days   days from index to the event, or to CensorDate if no event
# datum_date and censor_date name DATE columns already in the query.
outcome_followup_sql <- function(datum_date = "Datum_date", censor_date = "CensorDate") {
  fragments <- vapply(OUTCOME_DATE_COLUMNS, function(column) {
    event_date <- sprintf("try_strptime(CAST(%s AS VARCHAR), '%%Y%%m%%d')::DATE", column)
    sprintf(
      "CASE WHEN %s IS NOT NULL AND %s <= %s THEN 1 ELSE 0 END AS %s_event,
       DATEDIFF('day', %s, LEAST(%s, %s)) AS %s_days",
      column, event_date, censor_date, outcome_stem(column),
      datum_date, event_date, censor_date, outcome_stem(column)
    )
  }, character(1))
  paste(fragments, collapse = ",\n       ")
}
