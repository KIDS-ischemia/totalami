source("R/ingest/check_masking_in_data.R")
source("tests/synthetic_registries.R")

# Runs check_masking_in_data() on the synthetic registries, which follow the
# v4 rules, then adds codes the rules do not allow and checks they are counted.
check_masking_in_data_synthetic <- function() {
  root <- tempfile("masking_in_data_test_")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  cfg <- synthetic_cfg(root)
  write_synthetic_registries(cfg$paths$parquet)
  output <- file.path(root, "masking_in_data.txt")

  result <- suppressMessages(check_masking_in_data(cfg = cfg, output_path = output))
  s <- result$summary
  stopifnot(
    nrow(s) > 0, file.exists(output),
    all(s$blanked_rows == 0), all(s$longer_rows == 0)
  )

  # Add a blanked diagnosis (G81, hemiplegia) and a too-long one (N185, kept
  # as N18) in 2015, and a full drug code (LMR is not masked in v4, so J01
  # is allowed).
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)
  # Operations: FNG05 is kept, DT016 is not.
  extra <- par_rows(lopnr = c(901, 902, 904), indatuma = c("20150101", "20150101", "20150101"),
                    hdia = c("G81", "N185", "[BLANKAD]"), op = c("FNG05 DT016", NA, NA))
  extra$UTDATUMA <- extra$INDATUMA
  write_parquet_file(con, extra, file.path(dirname(table_chunk(cfg$paths$parquet, "par_sv", "main")), "part-9999.parquet"))
  lmr_dir <- dirname(table_chunk(cfg$paths$parquet, "lmr", "main"))
  write_parquet_file(con, data.frame(LopNr = 903, ATC = "J01CA04", EDATUM = as.Date("2015-01-01")),
                     file.path(lmr_dir, "part-9999.parquet"))

  result <- suppressMessages(check_masking_in_data(cfg = cfg, output_path = output))
  s <- result$summary
  par_2015 <- s[s$source == "par_sv diagnoses" & s$period == "1987-2020", ]
  lmr_2015 <- s[s$source == "lmr atc" & s$period == "1987-2020", ]
  stopifnot(
    par_2015$blanked_rows == 1, par_2015$longer_rows == 1, par_2015$marker_rows == 1,
    nrow(result$lengths) > 0,
    lmr_2015$blanked_rows == 0, lmr_2015$longer_rows == 0,
    s$blanked_rows[s$source == "par_sv operations"] == 1,
    s$rows[s$source == "par_sv operations"] == 2,
    identical(classify_codes(c("I214", "N185", "G81", "C10AA01", "L04AX01"), "icd10", rules = utils::read.csv(
      here::here("resources/code_masking_v4.csv"), colClasses = "character"))[1:3],
      c("ok", "longer", "blanked"))
  )
}

check_masking_in_data_synthetic()
message("Synthetic masking-in-data checks passed")
