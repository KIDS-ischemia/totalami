# variables_par.R
#
# Long-format view of Patientregistret (PAR) diagnoses, shared by the
# diagnosis-based variables (kom flags, Charlson, outcomes, DM/HTN, prior
# coronary events). Uses DuckDB to unpivot the wide diagnosis columns
# (HDIA, DIA1–DIA30) into long format — all out-of-memory.
#
# Main entry point:
#   register_par_diag_long(con, parquet_base)

library(dplyr)
library(DBI)
library(here)

source(here::here("R/utils/db_connect.R"))

# ── Internal: register PAR views and create a long-format diagnosis view ──
#
# Creates a DuckDB view "par_diag_long" with columns:
#   LopNr, INDATUMA, UTDATUMA, diag_code
# by unpivoting HDIA + DIA1–DIA30 from both par_ov and par_sv.

register_par_diag_long <- function(con, parquet_base) {
  par_ov_path <- registry_table_path(parquet_base, "par_ov", "main")
  par_sv_path <- registry_table_path(parquet_base, "par_sv", "main")

  register_parquet(con, "par_ov_raw", par_ov_path)
  register_parquet(con, "par_sv_raw", par_sv_path)

  # Build UNPIVOT column list: HDIA, DIA1 .. DIA30
  dia_cols <- c("HDIA", paste0("DIA", 1:30))
  dia_list <- paste(dia_cols, collapse = ", ")

  # par_ov has no UTDATUMA (outpatient = single-day visit), so we use
  # INDATUMA as UTDATUMA.  For par_sv we carry the real discharge date.
  # The downstream filter uses UTDATUMA < index_date to exclude diagnoses
  # from hospital stays that overlap the index event.
  sql <- sprintf("
    CREATE OR REPLACE VIEW par_diag_long AS
    SELECT LopNr, INDATUMA, UTDATUMA, diag_code
    FROM (
      SELECT LopNr, INDATUMA, INDATUMA AS UTDATUMA, %s FROM par_ov_raw
      UNION ALL
      SELECT LopNr, INDATUMA, UTDATUMA, %s FROM par_sv_raw
    ) sub
    UNPIVOT (diag_code FOR col IN (%s))
    WHERE diag_code IS NOT NULL AND diag_code != ''
  ", dia_list, dia_list, dia_list)

  DBI::dbExecute(con, sql)
  report_view("Registered view: par_diag_long")
}
