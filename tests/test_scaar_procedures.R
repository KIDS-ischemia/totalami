source("R/variables/variables_scaar_procedures.R")

check_scaar_procedures <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  # Only some of the fields in the definitions file; the rest must become NA.
  DBI::dbWriteTable(con, "scaar_procedur", data.frame(
    LopNr = c(1, 1, 2),
    sos_sid = c("a", "b", "c"),
    sos_mceid = c("m1", "m1", "m2"),
    INTERDAT = as.Date(c("2015-03-02", "2015-03-05", "2010-06-01")),
    REGTYP = c(3, 2, 1),
    INDIKATION = c(3, 9, 1),         # 9 is valvular work-up, not unknown
    TIDINF = c(9, 1, 0),             # 9 = Okänt -> NA
    STAGEDPROCEDURE = c(0, 1, 0),    # valid from 2013-11-28: NA for 2010
    PUNKT = c(2, 2, 1),
    WEIGHT = c(80, 80, 95),
    SYMPTOM_ONSET_DATE = as.Date(c("2015-03-01", NA, NA)),
    SYMPTOM_ONSET_TIME = c("23:30:00", NA, NA),
    PREHOSPITAL_ECG_DATE = as.Date(c("2015-03-02", NA, NA)),
    PREHOSPITAL_ECG_TIME = c("00:10:00", NA, NA),
    STICKDAT = as.Date(c("2015-03-02", "2015-03-05", "2010-06-01")),
    STICKTID = c("00:50:00", "09:00:00", "10:00:00"),
    LEDPASSDAT = as.Date(c("2015-03-02", NA, NA)),
    LEDPASSTID = c("01:05:00", NA, NA)
  ))

  warnings_seen <- character()
  result <- withCallingHandlers(
    build_scaar_procedures(con, parquet_base = "unused") |> dplyr::collect(),
    warning = function(w) {
      warnings_seen <<- c(warnings_seen, conditionMessage(w))
      invokeRestart("muffleWarning")
    }
  )
  result <- result[order(result$procedure_id), ]
  fields <- read.csv("resources/scaar_procedure_fields.csv", stringsAsFactors = FALSE)

  stopifnot(
    nrow(result) == 3L,
    all(fields$name %in% names(result)),
    identical(result$care_chain_id, c("m1", "m1", "m2")),
    identical(as.integer(result$procedure_type), c(3L, 2L, 1L)),
    identical(as.integer(result$is_pci), c(1L, 1L, 0L)),
    identical(as.integer(result$is_angio), c(1L, 0L, 1L)),
    identical(as.integer(result$indication), c(3L, 9L, 1L)),
    identical(as.integer(result$prior_mi), c(NA, 1L, 0L)),
    identical(as.integer(result$staged_procedure), c(0L, 1L, NA)),
    identical(as.integer(result$access_site), c(2L, 2L, 1L)),
    identical(result$weight_kg, c(80, 80, 95)),
    all(is.na(result$killip_class)),
    any(grepl("KILLIPKLASS", warnings_seen)),
    identical(as.integer(result$symptom_to_wire_min), c(95L, NA, NA)),
    identical(as.integer(result$ecg_to_puncture_min), c(40L, NA, NA))
  )
}

# End to end: the subproject writes the table from the synthetic registries.
check_scaar_procedures_project <- function() {
  source("R/subprojects/scaar_procedures/run_project.R")
  source("tests/synthetic_registries.R")
  root <- tempfile("scaar_procedures_test_")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  cfg <- synthetic_cfg(root)
  write_synthetic_registries(cfg$paths$parquet)

  run <- suppressWarnings(suppressMessages(run_scaar_procedures_project(cfg = cfg, overwrite = TRUE)))
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)
  out <- DBI::dbGetQuery(con, sprintf("SELECT * FROM read_parquet('%s')", run$out_path))
  ct <- DBI::dbGetQuery(con, sprintf("SELECT * FROM read_parquet('%s')", run$ct_out_path))
  summary_lines <- readLines(file.path(run$paths$qc, "summary.txt"))
  stopifnot(
    nrow(out) == 3L,
    identical(as.integer(out$is_pci), c(1L, 0L, 0L)),
    identical(as.integer(out$symptom_to_wire_min), c(95L, NA, NA)),
    any(grepl("^n_angio_and_pci: 1$", summary_lines)),
    # CT: unknown (9) becomes NA; INDIKATION_MAIN valid from 2016 -> NA in 2014;
    # the stenosis grade (from 2019-12-04) also NA; the calcium score is a number.
    nrow(ct) == 1L,
    is.na(ct$prior_mi), is.na(ct$indication_main), is.na(ct$most_severe_stenosis_grade),
    ct$calcium_score == 250,
    ct$examination_date == as.Date("2014-05-01"),
    any(grepl("^n_ct_examinations: 1$", summary_lines))
  )
}

check_scaar_procedures()
check_scaar_procedures_project()
message("Synthetic SCAAR procedure table checks passed")
