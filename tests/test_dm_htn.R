source("R/variables/variables_dm_htn.R")

# Index date 2015-07-01 unless stated; 180-day drug lookback.
check_dm_htn_flags <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  DBI::dbWriteTable(con, "par_diag_long", data.frame(
    LopNr = c(1, 2, 7, 8, 10, 13, 14, 15),
    UTDATUMA = c("20100101", "19950101", "20140101", "20120101", "20140101",
                 "19900101", "20140101", "20150701"),
    diag_code = c("E119", "250A", "O244", "I10", "I509", "401X", "N184", "E11")
  ))
  DBI::dbWriteTable(con, "lmr", data.frame(
    LopNr = c(3, 4, 5, 6, 9, 10, 11, 12, 14),
    ATC = c("A10BA02", "A10BJ06", "A10BK01", "A10BD15", "C08CA01",
            "C09AA05", "C07AB02", "C09DX04", "C09AA02"),
    EDATUM = "2015-05-01"
  ))

  cohort <- dplyr::copy_to(con, data.frame(
    LopNr = 1:16,
    Datum = c(rep(20150701L, 15), 20051201L)
  ), "cohort", temporary = TRUE)

  result <- add_dm_htn_flags(con, cohort, parquet_base = "unused") |>
    dplyr::collect()
  result <- result[order(result$LopNr), ]
  flag <- function(name) as.integer(result[[name]])

  stopifnot(
    nrow(result) == 16L,
    # 1 E11 diagnosis; 2 ICD-9 250; 3 metformin; 4 GLP-1 only; 5 SGLT2 only;
    # 6 metformin + SGLT2 combination; 7 gestational only; 15 diagnosis on
    # the index date (not before).
    identical(flag("DM_diagnosis"), c(1L, 1L, rep(0L, 14))),
    identical(flag("DM_drug"),      c(0L, 0L, 1L, 0L, 0L, 1L, rep(0L, 10))),
    identical(flag("DM"),           c(1L, 1L, 1L, 0L, 0L, 1L, rep(0L, 10))),
    # 8 I10; 9 amlodipine; 10 ramipril with heart failure; 11 beta blocker
    # only; 12 sacubitril/valsartan; 13 ICD-9 401; 14 enalapril with CKD.
    identical(flag("HTN_diagnosis"), c(rep(0L, 7), 1L, 0L, 0L, 0L, 0L, 1L, 0L, 0L, 0L)),
    identical(flag("HTN_drug"),      c(rep(0L, 8), 1L, 1L, 0L, 0L, 0L, 1L, 0L, 0L)),
    identical(flag("HTN_explaining_diagnosis"), c(rep(0L, 9), 1L, 0L, 0L, 0L, 1L, 0L, 0L)),
    identical(flag("HTN"),           c(rep(0L, 7), 1L, 1L, 0L, 0L, 0L, 1L, 0L, 0L, 0L)),
    # LMR covers the whole 180-day window only from 2005-12-28.
    identical(flag("LMR_complete_lookback"), c(rep(1L, 15), 0L))
  )
}

check_dm_htn_flags()
message("Synthetic diabetes/hypertension checks passed")
