# variables_scaar_procedures.R
#
# Cleaned SCAAR tables with a selected set of raw fields under readable
# names. Selection, names and codings are in a definitions file per table
# (codings copied from the SWEDEHEART variable list, column Värdemängd):
#   build_scaar_procedures(con, parquet_base)
#       one row per angiography/PCI registration (sos_procedur);
#       resources/scaar_procedure_fields.csv
#   build_scaar_ct_examinations(con, parquet_base)
#       one row per coronary CT angiography (sos_ctprocedur);
#       resources/scaar_ct_fields.csv
#
# Rules, per field type in the definitions file:
#   key, text  copied as is
#   date       cast to DATE
#   number     cast to DOUBLE
#   code       cast to INTEGER; codes listed in unknown_codes (those labelled
#              Okänt/Okänd in the variable list) become NA; values on
#              records dated before valid_from become NA, since the field
#              did not exist then. All other codes are kept as recorded.
# A field in the definitions file that is not in the delivered table becomes
# an NA column, with a warning, so a new delivery does not stop the build.
#
# Derived columns of the procedure table (fixed, not in the definitions file):
#   symptom_onset_ts, diagnostic_ecg_ts, puncture_ts, wire_crossing_ts
#     date + clock time combined (SCAAR stores them separately)
#   is_angio, is_pci   from procedure_type (1 angio, 2 PCI, 3 angio + PCI)
#   symptom_to_ecg_min, ecg_to_puncture_min, ecg_to_wire_min,
#   symptom_to_puncture_min, symptom_to_wire_min
#     minutes between the time stamps; negative and very long values are
#     kept (limits are a choice for each study)

library(DBI)
library(dplyr)
library(here)

source(here::here("R/utils/db_connect.R"))

# SELECT-list entries for the fields of one definitions file, read from
# source_view; date_field is the record date used for valid_from.
cleaned_column_sql <- function(con, source_view, fields_path, date_field) {
  fields <- read.csv(fields_path, stringsAsFactors = FALSE, na.strings = "", colClasses = "character")
  available <- DBI::dbListFields(con, source_view)
  matched <- function(raw) available[toupper(available) == toupper(raw)][1]
  record_date <- matched(date_field)

  vapply(seq_len(nrow(fields)), function(i) {
    f <- fields[i, ]
    raw <- matched(f$raw_field)
    if (is.na(raw)) {
      warning("Field not in ", source_view, ", set to NA: ", f$raw_field, call. = FALSE)
      return(sprintf("NULL AS %s", f$name))
    }
    raw <- sprintf('"%s"', raw)
    switch(f$type,
      key = , text = sprintf("%s AS %s", raw, f$name),
      date = sprintf("CAST(%s AS DATE) AS %s", raw, f$name),
      number = sprintf("TRY_CAST(%s AS DOUBLE) AS %s", raw, f$name),
      code = {
        conditions <- character()
        if (!is.na(f$valid_from)) {
          conditions <- c(conditions, sprintf("CAST(\"%s\" AS DATE) < DATE '%s'", record_date, f$valid_from))
        }
        if (!is.na(f$unknown_codes)) {
          conditions <- c(conditions, sprintf(
            "TRY_CAST(%s AS INTEGER) IN (%s)", raw, gsub(";", ", ", f$unknown_codes)
          ))
        }
        value <- sprintf("TRY_CAST(%s AS INTEGER)", raw)
        if (length(conditions) == 0) {
          sprintf("%s AS %s", value, f$name)
        } else {
          sprintf("CASE WHEN %s THEN NULL ELSE %s END AS %s",
                  paste(conditions, collapse = " OR "), value, f$name)
        }
      },
      stop("Unknown field type in ", fields_path, ": ", f$type)
    )
  }, character(1))
}

build_scaar_procedures <- function(con, parquet_base,
                                   fields_path = here::here("resources/scaar_procedure_fields.csv")) {
  if (!DBI::dbExistsTable(con, "scaar_procedur")) {
    register_parquet(con, "scaar_procedur", registry_table_path(parquet_base, "scaar", "procedures"))
  }
  column_sql <- cleaned_column_sql(con, "scaar_procedur", fields_path, "INTERDAT")
  available <- DBI::dbListFields(con, "scaar_procedur")
  matched <- function(raw) available[toupper(available) == toupper(raw)][1]

  timestamp <- function(date_field, time_field) {
    if (is.na(matched(date_field)) || is.na(matched(time_field))) return("NULL")
    sprintf("CAST(%s AS DATE) + CAST(%s AS TIME)", matched(date_field), matched(time_field))
  }

  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE VIEW scaar_procedures AS
     WITH base AS (
       SELECT
         %s,
         %s AS symptom_onset_ts,
         %s AS diagnostic_ecg_ts,
         %s AS puncture_ts,
         %s AS wire_crossing_ts
       FROM scaar_procedur
     )
     SELECT
       *,
       CASE WHEN procedure_type IN (1, 3) THEN 1 WHEN procedure_type = 2 THEN 0 END AS is_angio,
       CASE WHEN procedure_type IN (2, 3) THEN 1 WHEN procedure_type = 1 THEN 0 END AS is_pci,
       date_diff('minute', symptom_onset_ts, diagnostic_ecg_ts)  AS symptom_to_ecg_min,
       date_diff('minute', diagnostic_ecg_ts, puncture_ts)       AS ecg_to_puncture_min,
       date_diff('minute', diagnostic_ecg_ts, wire_crossing_ts)  AS ecg_to_wire_min,
       date_diff('minute', symptom_onset_ts, puncture_ts)        AS symptom_to_puncture_min,
       date_diff('minute', symptom_onset_ts, wire_crossing_ts)   AS symptom_to_wire_min
     FROM base",
    paste(column_sql, collapse = ",\n         "),
    timestamp("SYMPTOM_ONSET_DATE", "SYMPTOM_ONSET_TIME"),
    timestamp("PREHOSPITAL_ECG_DATE", "PREHOSPITAL_ECG_TIME"),
    timestamp("STICKDAT", "STICKTID"),
    timestamp("LEDPASSDAT", "LEDPASSTID")
  ))

  dplyr::tbl(con, "scaar_procedures")
}

build_scaar_ct_examinations <- function(con, parquet_base,
                                        fields_path = here::here("resources/scaar_ct_fields.csv")) {
  if (!DBI::dbExistsTable(con, "scaar_ctprocedur")) {
    register_parquet(con, "scaar_ctprocedur", registry_table_path(parquet_base, "scaar", "ct_procedures"))
  }
  column_sql <- cleaned_column_sql(con, "scaar_ctprocedur", fields_path, "CTDAT")
  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE VIEW scaar_ct_examinations AS SELECT %s FROM scaar_ctprocedur",
    paste(column_sql, collapse = ",\n       ")
  ))
  dplyr::tbl(con, "scaar_ct_examinations")
}
