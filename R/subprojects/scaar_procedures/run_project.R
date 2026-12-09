# scaar_procedures/run_project.R
#
# Writes the cleaned SCAAR tables to derived/subprojects/scaar_procedures/base/:
#   TAMI4_scaar_procedures.parquet        one row per angiography/PCI
#   TAMI4_scaar_ct_examinations.parquet   one row per coronary CT angiography
# Field selection and codings: resources/scaar_procedure_fields.csv and
# resources/scaar_ct_fields.csv; rules: R/variables/variables_scaar_procedures.R.
# The CT table is skipped with a warning if the delivery has no CT file.

library(duckdb)
library(DBI)
library(dplyr)
library(here)
library(cli)

source(here::here("R/subprojects/helpers.R"))
source(here::here("R/utils/db_connect.R"))
source(here::here("R/variables/variables_scaar_procedures.R"))

run_scaar_procedures_project <- function(overwrite = FALSE, cfg = load_cfg()) {
  paths <- subproject_paths(cfg, "scaar_procedures")
  paths <- lapply(paths, function(p) normalizePath(p, winslash = "/", mustWork = FALSE))
  ensure_subproject_dirs(paths)

  out_path <- file.path(paths$base, "TAMI4_scaar_procedures.parquet")
  if (file.exists(out_path) && !overwrite) {
    cli_alert_warning("TAMI4_scaar_procedures.parquet already exists; skipping (overwrite = FALSE)")
    return(invisible(list(project = "scaar_procedures", paths = paths, out_path = out_path)))
  }

  cli_h2("Running subproject: scaar_procedures")
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  procedures <- build_scaar_procedures(con, cfg$paths$parquet)
  write_parquet_local(con, sprintf(
    "%s ORDER BY LopNr, procedure_date, puncture_ts", dbplyr::sql_render(procedures)
  ), out_path)
  cli_alert_success("Wrote procedures → {out_path}")

  qc <- DBI::dbGetQuery(con, sprintf("
    SELECT
      COUNT(*) AS n_procedures,
      COUNT(DISTINCT LopNr) AS n_persons,
      SUM(CASE WHEN procedure_type = 1 THEN 1 ELSE 0 END) AS n_angio_only,
      SUM(CASE WHEN procedure_type = 2 THEN 1 ELSE 0 END) AS n_pci_only,
      SUM(CASE WHEN procedure_type = 3 THEN 1 ELSE 0 END) AS n_angio_and_pci,
      SUM(CASE WHEN procedure_type IS NULL THEN 1 ELSE 0 END) AS n_type_missing,
      MIN(procedure_date) AS first_date,
      MAX(procedure_date) AS last_date
    FROM read_parquet('%s')", out_path))

  write_qc_note(paths, "summary.txt", c(
    paste0("created_at:      ", format(Sys.time(), "%Y-%m-%d %H:%M:%S")),
    paste0("n_procedures:    ", qc$n_procedures),
    paste0("n_persons:       ", qc$n_persons),
    paste0("n_angio_only:    ", qc$n_angio_only),
    paste0("n_pci_only:      ", qc$n_pci_only),
    paste0("n_angio_and_pci: ", qc$n_angio_and_pci),
    paste0("n_type_missing:  ", qc$n_type_missing),
    paste0("dates:           ", qc$first_date, " to ", qc$last_date),
    paste0("output:          ", out_path)
  ))

  # Coronary CT angiography
  ct_out_path <- file.path(paths$base, "TAMI4_scaar_ct_examinations.parquet")
  ct_path <- registry_table_path(cfg$paths$parquet, "scaar", "ct_procedures", must_exist = FALSE)
  n_ct <- NA
  if (is.na(ct_path)) {
    warning("SCAAR CT file not found; CT table not written", call. = FALSE)
  } else {
    register_parquet(con, "scaar_ctprocedur", ct_path)
    ct <- build_scaar_ct_examinations(con, cfg$paths$parquet)
    write_parquet_local(con, sprintf(
      "%s ORDER BY LopNr, examination_date", dbplyr::sql_render(ct)
    ), ct_out_path)
    n_ct <- DBI::dbGetQuery(con, sprintf("SELECT COUNT(*) AS n FROM read_parquet('%s')", ct_out_path))$n
    cli_alert_success("Wrote CT examinations → {ct_out_path}")
  }
  write(paste0("n_ct_examinations: ", n_ct), file.path(paths$qc, "summary.txt"), append = TRUE)

  cli_alert_success("Done. Procedures: {qc$n_procedures}  Persons: {qc$n_persons}  CT examinations: {n_ct}")

  invisible(list(project = "scaar_procedures", paths = paths, out_path = out_path, ct_out_path = ct_out_path))
}
