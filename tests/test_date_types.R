source("R/variables/variables_kom.R")

check_kom_date_types <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  DBI::dbWriteTable(con, "par_diag_long", data.frame(
    LopNr = 1:5,
    INDATUMA = c("20191201", "20191201", "20191201", "20191201", "20191201"),
    UTDATUMA = c("20191231", "20200101", "20200102", "invalid", NA),
    diag_code = "I10"
  ))
  DBI::dbWriteTable(con, "par_op_long", data.frame(
    LopNr = integer(0), UTDATUMA = character(0), op_code = character(0)
  ))

  for (date_type in c("text", "integer")) {
    index_dates <- rep("20200101", 6)
    if (date_type == "integer") index_dates <- as.integer(index_dates)
    cohort <- dplyr::copy_to(
      con,
      data.frame(LopNr = 1:6, Datum = index_dates),
      paste0("cohort_", date_type),
      temporary = TRUE
    )
    result <- add_kom_flags(
      con, cohort,
      parquet_base = "unused",
      variable_defs_path = "resources/variable_definitions_kom.csv"
    ) |>
      dplyr::collect()
    result <- result[order(result$LopNr), ]
    stopifnot(
      nrow(result) == 6L,
      identical(result$Datum, index_dates),
      identical(result$kom_hypertension, c(1L, 0L, 0L, 0L, 0L, 0L))
    )
  }
}

check_kom_date_types()
message("Synthetic kom date-type checks passed")
