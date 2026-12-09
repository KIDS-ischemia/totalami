source("R/utils/db_connect.R")

check_rikshia_admission_dates <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  path <- file.path(tempdir(), "rikshia_dates.parquet")
  DBI::dbWriteTable(con, "tmp", data.frame(
    LopNr = 1:4,
    ADMISSION_DATE = as.Date(c("1808-05-01", "1990-12-31", "1991-01-01", NA))
  ))
  DBI::dbExecute(con, sprintf("COPY tmp TO '%s' (FORMAT PARQUET)", path))

  # Admission dates before the start of RIKSHIA (1991) are typing errors and
  # read as missing; the rows are kept.
  register_rikshia(con, path)
  out <- DBI::dbGetQuery(con, "SELECT LopNr, ADMISSION_DATE FROM rikshia ORDER BY LopNr")
  stopifnot(
    nrow(out) == 4L,
    identical(is.na(out$ADMISSION_DATE), c(TRUE, TRUE, FALSE, TRUE)),
    out$ADMISSION_DATE[3] == as.Date("1991-01-01"),
    inherits(out$ADMISSION_DATE, "Date")
  )
}

check_rikshia_admission_dates()
message("RIKSHIA admission date checks passed")
