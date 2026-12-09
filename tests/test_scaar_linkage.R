source("R/linkage/link_scaar_rikshia.R")

check_scaar_rikshia_link <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  # One person per scenario.
  DBI::dbWriteTable(con, "scaar_procedur", data.frame(
    LopNr = c(1, 2, 3, 4, 5, 5, 6, 7, 8, 9, 10, 10, 11, 12),
    INTERDAT = as.Date(c(
      "2015-03-03",               # 1: inside stay
      "2015-03-01",               # 2: on admission day
      "2015-03-06",               # 3: on discharge day
      "2015-03-07",               # 4: day after discharge
      "2010-05-05", "2015-03-03", # 5: earlier angio without AMI admission
      "2015-03-02",               # 6: transfer between two RIKSHIA stays
      "2015-01-20",               # 7: discharge missing, within 30 days
      "2015-03-01",               # 8: discharge missing, after 30 days
      "2015-03-03",               # 9: no RIKSHIA record at all
      NA, "2015-03-04",           # 10: undated record ignored
      NA,                         # 11: only undated records
      "2015-03-03"                # 12: discharge before admission, within 30 days
    ))
  ))

  DBI::dbWriteTable(con, "rikshia", data.frame(
    LopNr = c(1, 2, 3, 4, 5, 6, 6, 7, 8, 10, 10, 12),
    ADMISSION_DATE = as.Date(c(
      "2015-03-01", "2015-03-01", "2015-03-01", "2015-03-01",
      "2015-03-01",
      "2015-03-01", "2015-03-02",
      "2015-01-01", "2015-01-01",
      "2015-03-01", "2015-03-01",
      "2015-03-01"
    )),
    DISCHARGE_DATE = as.Date(c(
      "2015-03-06", "2015-03-06", "2015-03-06", "2015-03-06",
      "2015-03-06",
      "2015-03-02", "2015-03-06",
      NA, NA,
      "2015-03-05", "2015-03-08",
      "2015-02-20"
    ))
  ))

  result <- link_first_scaar_to_rikshia(con, max_stay_days = 30) |>
    dplyr::collect()
  result <- result[order(result$LopNr), ]

  stopifnot(
    # Person 11 has no dated SCAAR record and is not returned.
    identical(as.numeric(result$LopNr), c(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12)),
    identical(
      as.integer(result$ScaarFirstDate),
      c(20150303L, 20150301L, 20150306L, 20150307L, 20100505L,
        20150302L, 20150120L, 20150301L, 20150303L, 20150304L, 20150303L)
    ),
    # Index = admission date of the earliest stay containing the first angio.
    identical(
      as.integer(result$Datum),
      c(20150301L, 20150301L, 20150301L, NA, NA,
        20150301L, 20150101L, NA, NA, 20150301L, 20150301L)
    ),
    identical(
      as.integer(result$n_candidate_admissions),
      c(1L, 1L, 1L, 0L, 0L, 2L, 1L, 0L, 0L, 1L, 1L)
    ),
    # Duplicate RIKSHIA rows for the index admission: latest discharge kept.
    as.integer(result$IndexDischargeDate[result$LopNr == 10]) == 20150308L,
    as.integer(result$IndexDischargeDate[result$LopNr == 6]) == 20150302L,
    is.na(result$IndexDischargeDate[result$LopNr == 7]),
    # Without sos_mceid in the tables the id is not used.
    all(is.na(result$LinkedByMceid))
  )
}

# Linkage by care-episode id (sos_mceid) in addition to the date window.
check_scaar_rikshia_link_mceid <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  DBI::dbWriteTable(con, "scaar_procedur", data.frame(
    LopNr = c(1, 2, 3, 4),
    sos_mceid = c(101, 299, 301, 401),
    INTERDAT = as.Date(c(
      "2015-03-10",  # 1: after the recorded discharge, same care episode
      "2015-03-03",  # 2: inside the stay, different care episode
      "2015-03-03",  # 3: transfer; id of the second hospital's registration
      "2017-03-03"   # 4: same id but two years after the stay: not linked
    ))
  ))
  DBI::dbWriteTable(con, "rikshia", data.frame(
    LopNr = c(1, 2, 3, 3, 4),
    sos_mceid = c(101, 201, 300, 301, 401),
    ADMISSION_DATE = as.Date(c("2015-03-01", "2015-03-01", "2015-03-01", "2015-03-02", "2015-03-01")),
    DISCHARGE_DATE = as.Date(c("2015-03-06", "2015-03-06", "2015-03-03", "2015-03-08", "2015-03-06"))
  ))

  result <- link_first_scaar_to_rikshia(con) |> dplyr::collect()
  result <- result[order(result$LopNr), ]

  stopifnot(
    identical(as.integer(result$Datum), c(20150301L, 20150301L, 20150301L, NA)),
    identical(as.integer(result$LinkedByMceid), c(1L, 0L, 1L, 0L)),
    # The transfer keeps the earliest admission as the index admission.
    identical(as.integer(result$n_candidate_admissions), c(1L, 1L, 2L, 0L)),
    as.integer(result$IndexDischargeDate[result$LopNr == 3]) == 20150303L
  )
}

check_scaar_rikshia_link()
check_scaar_rikshia_link_mceid()
message("Synthetic SCAAR-RIKSHIA linkage checks passed")
