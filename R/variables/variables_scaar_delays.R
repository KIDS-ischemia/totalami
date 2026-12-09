# variables_scaar_delays.R
#
# Treatment delays from SCAAR time stamps, in minutes.
#
# SCAAR records each time point as a date and a clock time in separate fields
# (date and time types in Parquet), so delays that cross midnight are correct:
#   symptom onset   SYMPTOM_ONSET_DATE + SYMPTOM_ONSET_TIME
#   diagnostic ECG  PREHOSPITAL_ECG_DATE + PREHOSPITAL_ECG_TIME
#                   (the ECG that triggered reperfusion; first medical contact)
#   puncture        STICKDAT + STICKTID
#   wire crossing   LEDPASSDAT + LEDPASSTID (recorded for STEMI)
#
# A delay is NA when either time point is missing. Negative or very long
# delays are kept as recorded: plausibility limits are decided in each study.
# SYMPTOM_ONSET_MISSING (symptom onset unknown) is carried through as is.
#
# Entry points:
#   register_scaar_delay_view(con)
#       View "scaar_delays": one row per SCAAR record with LopNr, INTERDAT,
#       is_pci (REGTYP 2 or 3: PCI, or angio + PCI) and the delays below. For studies that pick their own index
#       procedure.
#   add_scaar_delay_times(con, cohort_tbl, parquet_base, max_stay_days = 30)
#       For each (LopNr, Datum) stay, the delays of the first PCI during the
#       stay: the earliest procedure date, and on that date the earliest
#       puncture. If that PCI lacks a time point its delays are NA; a later
#       (for example staged) PCI with times is not used instead. Remaining ties
#       are broken on wire time and the delay values themselves, so the result
#       is the same in every run (procedures equal in all of these give the
#       same delays). The stay runs from
#       Datum to the latest DISCHARGE_DATE of that admission, or Datum +
#       max_stay_days when discharge is missing or before Datum (see
#       scaar_stay_end_sql() in variables_scaar.R). A procedure with the
#       care-episode id (sos_mceid) of one of the admission's RIKSHIA
#       registrations also belongs to the stay, within MCEID_MAX_GAP_DAYS
#       (see variables_scaar.R).
#
# Delay columns (minutes):
#   SCAAR_symptom_to_ecg_min        patient delay
#   SCAAR_ecg_to_puncture_min       system delay to puncture
#   SCAAR_ecg_to_wire_min           system delay to wire crossing (STEMI)
#   SCAAR_symptom_to_puncture_min
#   SCAAR_symptom_to_wire_min       total ischaemic time (STEMI)
#   SCAAR_symptom_onset_missing     SYMPTOM_ONSET_MISSING as recorded

library(DBI)
library(dplyr)
library(here)

source(here::here("R/utils/db_connect.R"))
if (!exists("stay_mceid_match_sql", mode = "function")) {
  source(here::here("R/variables/variables_scaar.R"))
}

register_scaar_delay_view <- function(con) {
  mceid <- if ("sos_mceid" %in% DBI::dbListFields(con, "scaar_procedur")) "sos_mceid" else "CAST(NULL AS BIGINT)"
  DBI::dbExecute(con, sprintf("
    CREATE OR REPLACE VIEW scaar_delays AS
    WITH stamps AS (
      SELECT
        LopNr,
        CAST(INTERDAT AS DATE) AS INTERDAT,
        %s AS sos_mceid,
        CASE WHEN REGTYP IN (2, 3) THEN 1 ELSE 0 END AS is_pci,
        SYMPTOM_ONSET_MISSING,
        CAST(SYMPTOM_ONSET_DATE AS DATE) + CAST(SYMPTOM_ONSET_TIME AS TIME) AS symptom_ts,
        CAST(PREHOSPITAL_ECG_DATE AS DATE) + CAST(PREHOSPITAL_ECG_TIME AS TIME) AS ecg_ts,
        CAST(STICKDAT AS DATE) + CAST(STICKTID AS TIME) AS puncture_ts,
        CAST(LEDPASSDAT AS DATE) + CAST(LEDPASSTID AS TIME) AS wire_ts
      FROM scaar_procedur
    )
    SELECT
      LopNr, INTERDAT, sos_mceid, is_pci, puncture_ts, wire_ts,
      date_diff('minute', symptom_ts, ecg_ts)      AS SCAAR_symptom_to_ecg_min,
      date_diff('minute', ecg_ts, puncture_ts)     AS SCAAR_ecg_to_puncture_min,
      date_diff('minute', ecg_ts, wire_ts)         AS SCAAR_ecg_to_wire_min,
      date_diff('minute', symptom_ts, puncture_ts) AS SCAAR_symptom_to_puncture_min,
      date_diff('minute', symptom_ts, wire_ts)     AS SCAAR_symptom_to_wire_min,
      SYMPTOM_ONSET_MISSING                        AS SCAAR_symptom_onset_missing
    FROM stamps
  ", mceid))
  report_view("Registered view: scaar_delays")
}

add_scaar_delay_times <- function(con, cohort_tbl, parquet_base,
                                  max_stay_days = 30,
                                  date_col = "Datum", id_col = "LopNr",
                                  discharge_date_col = "DISCHARGE_DATE") {
  if (!DBI::dbExistsTable(con, "scaar_procedur")) {
    register_parquet(con, "scaar_procedur", registry_table_path(parquet_base, "scaar", "procedures"))
  }
  register_scaar_delay_view(con)

  # One stay per (id, admission date); duplicates of an admission can carry
  # different discharge dates, so the latest is used.
  use_mceid <- scaar_mceid_available(con, cohort_tbl)
  stays_sql <- dbplyr::sql_render(
    cohort_tbl |>
      group_by(across(all_of(c(id_col, date_col)))) |>
      summarise(
        stay_end = max(.data[[discharge_date_col]], na.rm = TRUE),
        mceids = !!stay_mceids_sql(use_mceid),
        .groups = "drop"
      )
  )

  delay_columns <- c(
    "SCAAR_symptom_to_ecg_min", "SCAAR_ecg_to_puncture_min", "SCAAR_ecg_to_wire_min",
    "SCAAR_symptom_to_puncture_min", "SCAAR_symptom_to_wire_min", "SCAAR_symptom_onset_missing"
  )

  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE TEMP TABLE scaar_stay_delays AS
     WITH stays AS (
       SELECT
         %s AS key_id, %s AS key_date,
         strptime(CAST(%s AS VARCHAR), '%%Y%%m%%d')::DATE AS admission_date,
         %s AS stay_end,
         mceids
       FROM (%s) s
     )
     SELECT s.key_id AS %s, s.key_date AS %s, %s
     FROM stays s
     JOIN scaar_delays d
       ON d.LopNr = s.key_id
      AND (d.INTERDAT BETWEEN s.admission_date AND s.stay_end OR %s)
      AND d.is_pci = 1
     QUALIFY row_number() OVER (
       PARTITION BY s.key_id, s.key_date
       ORDER BY d.INTERDAT, d.puncture_ts NULLS LAST, d.wire_ts NULLS LAST, %s
     ) = 1",
    id_col, date_col, date_col,
    scaar_stay_end_sql(sprintf("strptime(CAST(%s AS VARCHAR), '%%Y%%m%%d')::DATE", date_col),
                       "stay_end", max_stay_days),
    stays_sql,
    id_col, date_col,
    paste0("d.", delay_columns, collapse = ", "),
    stay_mceid_match_sql(use_mceid, "s.mceids", "d.sos_mceid", "d.INTERDAT",
                         "s.admission_date", "s.stay_end"),
    paste0("d.", delay_columns, " NULLS LAST", collapse = ", ")
  ))

  cohort_tbl |>
    left_join(dplyr::tbl(con, "scaar_stay_delays"), by = c(id_col, date_col))
}
