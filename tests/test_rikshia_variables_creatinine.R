source("R/utils/db_connect.R")
source("R/variables/variables_rikshia.R")

# CKD-EPI 2021 against values computed by hand from the published equation.
check_creatinine_egfr <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  DBI::dbWriteTable(con, "grunduppg", data.frame(
    LopNr = 1:4, FoddAr = c(1955, 1965, 1945, 1950), Kon = c(2, 1, 2, NA)
  ))
  cohort <- dplyr::copy_to(con, data.frame(
    LopNr = 1:4,
    Datum = c(20150101L, 20150101L, 20150101L, 20150101L),
    # Woman 60 years, Scr 0.8 mg/dL; man 50, 1.0 mg/dL; woman 70, 0.5 mg/dL
    # (below kappa); sex unknown.
    D_S_CREATININ = c(70.72, 88.4, 44.2, 88.4),
    D_CREATDATE = as.Date(c("2015-01-01", NA, "2014-12-31", NA))
  ), "cohort", temporary = TRUE)

  out <- add_creatinine_egfr(con, cohort) |> dplyr::collect()
  out <- out[order(out$LopNr), ]
  stopifnot(
    isTRUE(all.equal(round(out$eGFR_first, 2), c(84.30, 91.69, 100.84, NA))),
    identical(as.integer(out$Creatinine_day), c(0L, NA, -1L, NA)),
    !any(c("egfr_age", "egfr_female") %in% names(out))
  )
}

check_creatinine_egfr()
message("Synthetic creatinine and eGFR checks passed")
