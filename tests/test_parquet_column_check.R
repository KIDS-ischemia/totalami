source("R/ingest/check_parquet_columns.R")
source("tests/synthetic_registries.R")

check_parquet_column_check <- function() {
  root <- tempfile("column_check_test_")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  cfg <- synthetic_cfg(root)
  write_synthetic_registries(cfg$paths$parquet)
  report_path <- file.path(root, "report.csv")

  # The synthetic files contain every required column except most of the
  # fields for the SCAAR procedure and CT tables, which are reported missing.
  result <- suppressMessages(check_parquet_columns(cfg = cfg, output_path = report_path))
  procedure_table <- result$used_by %in% c("build_scaar_procedures", "build_scaar_ct_examinations")
  stopifnot(
    nrow(result) > 0,
    all(result$status[!procedure_table] == "ok"),
    all(result$status[procedure_table] %in% c("ok", "missing")),
    file.exists(report_path),
    result$found_columns[result$registry == "par_sv" & result$column == "OP|OP1"] == "OP",
    result$column_types[result$registry == "rikshia" & result$column == "ADMISSION_DATE"] == "DATE"
  )

  # A missing column and a missing table are reported, not fatal.
  requirements <- data.frame(
    registry = c("dors", "dors", "scaar"),
    table = c("main", "main", "procedures"),
    column = c("LopNr", "NOT_A_COLUMN", "LopNr"),
    used_by = "test", notes = ""
  )
  requirements_path <- file.path(root, "requirements.csv")
  utils::write.csv(requirements, requirements_path, row.names = FALSE)
  unlink(table_file(cfg$paths$parquet, "scaar", "procedures"))

  result <- suppressMessages(check_parquet_columns(
    cfg = cfg, requirements_path = requirements_path, output_path = report_path
  ))
  stopifnot(identical(result$status, c("ok", "missing", "table_missing")))
}

check_parquet_column_check()
message("Synthetic Parquet column check passed")
