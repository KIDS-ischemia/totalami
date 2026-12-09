source("R/variables/variables_prior_coronary.R")

par_columns <- function(lopnr, indatuma, hdia, op) {
  rows <- data.frame(LopNr = lopnr, INDATUMA = indatuma, HDIA = hdia)
  for (i in 1:30) rows[[paste0("DIA", i)]] <- NA_character_
  rows$OP <- op
  rows
}

check_prior_coronary_flags <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  # Index date is 2015-03-01 for everyone.
  DBI::dbWriteTable(con, "scaar_procedur", data.frame(
    LopNr = c(1, 2),
    INTERDAT = as.Date(c("2015-02-28", "2015-03-01"))
  ))
  DBI::dbWriteTable(con, "rikshia", data.frame(
    LopNr = c(3, 4, 5, 13, 16),
    ADMISSION_DATE = as.Date(c("2010-01-01", "2015-02-20", "2015-02-25", "2014-06-01", "2015-03-01")),
    DISCHARGE_DATE = as.Date(c("2010-01-05", "2015-02-27", NA, "2014-06-04", "2015-02-20")),
    # Person 13: an earlier registration for angina, not an AMI: not prior.
    # Person 16: the index registration itself, with a discharge date before
    # admission: not prior.
    DIAG1 = c("I214", "I219", "I210", "I200", "I214")
  ))

  par_sv <- par_columns(
    lopnr = c(6, 7, 8, 9, 10, 11, 12),
    indatuma = "20000101",
    hdia = c("I219", "410A", "41099", "I252", "Z951", NA, NA),
    op = c(NA, NA, NA, NA, NA, "FNG05 TFN40", "TFN40 FNC10")
  )
  # Inpatient care uses numbered lower-case columns (op1, op2, ...) as in the
  # 2024 delivery; outpatient care keeps a single space-separated OP column.
  par_sv$op1 <- c(NA, NA, NA, NA, NA, "FNG05", "TFN40")
  par_sv$op2 <- c(NA, NA, NA, NA, NA, "TFN40", "FNC10")
  par_sv$OP <- NULL
  par_sv$UTDATUMA <- c(
    "20140101", "19950101", "19800101", "20140101", "20140101", "20140101",
    "20150301"
  )
  par_ov <- par_columns(
    lopnr = c(13, 14),
    indatuma = c("20150228", "20150301"),
    hdia = c("I21", "I21"),
    op = NA
  )
  DBI::dbWriteTable(con, "par_sv_raw", par_sv)
  DBI::dbWriteTable(con, "par_ov_raw", par_ov)
  # Build the long views from the raw tables written above.
  DBI::dbExecute(con, "
    CREATE OR REPLACE VIEW par_diag_long AS
    SELECT LopNr, INDATUMA, UTDATUMA, diag_code FROM (
      SELECT LopNr, INDATUMA, INDATUMA AS UTDATUMA, HDIA FROM par_ov_raw
      UNION ALL
      SELECT LopNr, INDATUMA, UTDATUMA, HDIA FROM par_sv_raw
    ) UNPIVOT (diag_code FOR col IN (HDIA))
  ")
  register_par_op_long(con, parquet_base = "unused")

  for (date_type in c("text", "integer")) {
    index_dates <- rep("20150301", 16)
    if (date_type == "integer") index_dates <- as.integer(index_dates)
    cohort <- dplyr::copy_to(
      con, data.frame(LopNr = 1:16, Datum = index_dates),
      paste0("cohort_", date_type), temporary = TRUE
    )

    result <- add_prior_coronary_flags(con, cohort, parquet_base = "unused") |>
      dplyr::collect()
    result <- result[order(result$LopNr), ]

    stopifnot(
      nrow(result) == 16L,
      identical(as.integer(result$PRIOR_scaar_procedure), c(1L, 0L, rep(0L, 14))),
      identical(as.integer(result$PRIOR_rikshia_admission), c(0L, 0L, 1L, 1L, 1L, rep(0L, 11))),
      # Prior MI: ICD-10 I21, ICD-9 410A, ICD-8 41099; old MI I252 is not
      # included; outpatient I21 the day before counts, on the index day not.
      identical(
        as.integer(result$PRIOR_mi),
        c(0L, 0L, 0L, 0L, 0L, 1L, 1L, 1L, 0L, 0L, 0L, 0L, 1L, 0L, 0L, 0L)
      ),
      identical(as.integer(result$PRIOR_revasc_status), c(rep(0L, 9), 1L, rep(0L, 6))),
      # Operation codes split from a space-separated OP column; the CABG on
      # the index date is not prior.
      identical(as.integer(result$PRIOR_pci), c(rep(0L, 10), 1L, rep(0L, 5))),
      identical(as.integer(result$PRIOR_cabg), rep(0L, 16)),
      identical(
        as.integer(result$PRIOR_any),
        c(1L, 0L, 1L, 1L, 1L, 1L, 1L, 1L, 0L, 1L, 1L, 0L, 1L, 0L, 0L, 0L)
      )
    )

    # A 3-day gap treats events dated within 3 days before index as part of
    # the index episode: persons 1 (SCAAR 1 day before), 4 (discharged 2
    # days before) and 13 (outpatient MI 1 day before) no longer count;
    # person 5 (admitted 4 days before, discharge missing) still does.
    gap_result <- add_prior_coronary_flags(
      con, cohort, parquet_base = "unused", gap_days = 3
    ) |>
      dplyr::collect()
    gap_result <- gap_result[order(gap_result$LopNr), ]
    stopifnot(
      identical(
        as.integer(gap_result$PRIOR_any),
        c(0L, 0L, 1L, 0L, 1L, 1L, 1L, 1L, 0L, 1L, 1L, 0L, 0L, 0L, 0L, 0L)
      )
    )
  }
}

check_prior_coronary_flags()
message("Synthetic prior coronary event checks passed")
