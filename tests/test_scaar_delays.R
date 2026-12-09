source("R/variables/variables_scaar_delays.R")

# Stay 2015-03-01 to 2015-03-06 for everyone.
check_scaar_delays <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  DBI::dbWriteTable(con, "scaar_procedur", data.frame(
    LopNr = c(1, 2, 2, 3, 3, 4, 5, 6, 6, 7, 7),
    INTERDAT = as.Date(c(
      "2015-03-02",                # 1 STEMI across midnight
      "2015-03-01", "2015-03-03",  # 2 angio only, then PCI without symptom time
      "2015-03-04", "2015-03-02",  # 3 two PCIs: the earlier puncture is used
      "2015-03-10",                # 4 PCI after discharge: outside the stay
      "2015-03-02",                # 5 ECG recorded before symptom onset
      "2015-03-01", "2015-03-03",  # 6 acute PCI without puncture time, then a
                                   #   staged PCI with times: delays are NA
      "2015-03-02", "2015-03-02"   # 7 two PCI records the same day with the
                                   #   same puncture time: the one with a wire
                                   #   time is used, in every run
    )),
    REGTYP = c(3, 1, 2, 3, 3, 3, 3, 3, 2, 3, 3),
    SYMPTOM_ONSET_MISSING = c(0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0),
    SYMPTOM_ONSET_DATE = as.Date(c("2015-03-01", NA, NA, "2015-03-04", "2015-03-02", "2015-03-10", "2015-03-02",
                                   "2015-03-01", "2015-03-01", "2015-03-02", "2015-03-02")),
    SYMPTOM_ONSET_TIME = c("23:30:00", NA, NA, "06:00:00", "08:00:00", "06:00:00", "10:00:00",
                           "06:00:00", "06:00:00", "08:00:00", "08:00:00"),
    PREHOSPITAL_ECG_DATE = as.Date(c("2015-03-02", NA, "2015-03-03", "2015-03-04", "2015-03-02", "2015-03-10", "2015-03-02",
                                     "2015-03-01", "2015-03-03", "2015-03-02", "2015-03-02")),
    PREHOSPITAL_ECG_TIME = c("00:10:00", NA, "09:00:00", "07:00:00", "09:00:00", "07:00:00", "09:30:00",
                             "07:00:00", "07:00:00", "09:00:00", "09:00:00"),
    STICKDAT = as.Date(c("2015-03-02", "2015-03-01", "2015-03-03", "2015-03-04", "2015-03-02", "2015-03-10", "2015-03-02",
                         NA, "2015-03-03", "2015-03-02", "2015-03-02")),
    STICKTID = c("00:50:00", "14:00:00", "10:30:00", "08:00:00", "10:00:00", "08:00:00", "10:40:00",
                 NA, "08:00:00", "10:00:00", "10:00:00"),
    LEDPASSDAT = as.Date(c("2015-03-02", NA, NA, NA, NA, NA, NA, NA, "2015-03-03", NA, "2015-03-02")),
    LEDPASSTID = c("01:05:00", NA, NA, NA, NA, NA, NA, NA, "08:20:00", NA, "10:15:00")
  ))

  cohort <- dplyr::copy_to(con, data.frame(
    LopNr = 1:7, Datum = 20150301L,
    DISCHARGE_DATE = as.Date("2015-03-06")
  ), "cohort", temporary = TRUE)

  result <- add_scaar_delay_times(con, cohort, parquet_base = "unused") |>
    dplyr::collect()
  result <- result[order(result$LopNr), ]
  delay <- function(name) as.integer(result[[paste0("SCAAR_", name, "_min")]])

  stopifnot(
    nrow(result) == 7L,
    identical(delay("symptom_to_ecg"),      c(40L, NA, 60L, NA, -30L, 60L, 60L)),
    identical(delay("ecg_to_puncture"),     c(40L, 90L, 60L, NA, 70L, NA, 60L)),
    identical(delay("ecg_to_wire"),         c(55L, NA, NA, NA, NA, NA, 75L)),
    identical(delay("symptom_to_puncture"), c(80L, NA, 120L, NA, 40L, NA, 120L)),
    identical(delay("symptom_to_wire"),     c(95L, NA, NA, NA, NA, NA, 135L)),
    identical(as.integer(result$SCAAR_symptom_onset_missing), c(0L, 1L, 0L, NA, 0L, 0L, 0L))
  )
}

check_scaar_delays()
message("Synthetic SCAAR delay checks passed")
