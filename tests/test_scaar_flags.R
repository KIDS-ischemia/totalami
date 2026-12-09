source("R/variables/variables_scaar.R")

# Admission 2015-03-01 for everyone. The stay window ends at the discharge
# date, or 30 days after admission when the discharge date is missing or
# before the admission date.
check_scaar_flags <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  DBI::dbWriteTable(con, "scaar_procedur", data.frame(
    LopNr = c(1, 1, 2, 2, 3, 3, 4, 4, 5, 5),
    INTERDAT = as.Date(c(
      "2015-03-02", "2015-03-10",  # 1 PCI in the stay; angio after discharge
      "2015-03-02", "2019-05-05",  # 2 no discharge date: angio day 1 counts,
                                   #   a PCI four years later does not
      "2015-03-02", "2015-04-15",  # 3 discharge before admission: angio day 1
                                   #   counts, a PCI on day 45 does not
      "2015-03-03", "2015-03-20",  # 4 duplicate records, one without discharge
                                   #   date: the latest valid date (03-05) ends
                                   #   the stay, so day 19 does not count
      "2015-03-02", "2015-03-02"   # 5 two procedures the same day: the earlier
                                   #   puncture (08:00) gives the indication
    )),
    REGTYP = c(2, 1, 1, 2, 1, 2, 3, 2, 1, 1),
    INDIKATION = c(1, 2, 3, 3, 4, 4, 5, 5, 7, 6),
    STICKDAT = as.Date(c(rep(NA, 8), "2015-03-02", "2015-03-02")),
    STICKTID = c(rep(NA, 8), "08:00:00", "14:00:00")
  ))

  cohort <- dplyr::copy_to(con, data.frame(
    LopNr = c(1, 2, 3, 4, 4, 5),
    Datum = 20150301L,
    DISCHARGE_DATE = as.Date(c("2015-03-06", NA, "2015-02-20", "2015-03-05", NA, "2015-03-06"))
  ), "cohort", temporary = TRUE)

  result <- add_scaar_flags(con, cohort, parquet_base = "unused") |>
    dplyr::collect()
  result <- result[order(result$LopNr, is.na(result$DISCHARGE_DATE)), ]

  stopifnot(
    nrow(result) == 6L,
    identical(as.integer(result$SCAAR_n_procedures), c(1L, 1L, 1L, 1L, 1L, 2L)),
    identical(as.integer(result$SCAAR_had_pci),      c(1L, 0L, 0L, 1L, 1L, 0L)),
    identical(as.integer(result$SCAAR_had_angio),    c(0L, 1L, 1L, 1L, 1L, 1L)),
    identical(as.integer(result$SCAAR_indikation),   c(1L, 3L, 4L, 5L, 5L, 7L))
  )
}

check_scaar_flags()
message("Synthetic SCAAR flag checks passed")
