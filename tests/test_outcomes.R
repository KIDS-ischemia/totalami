source("R/variables/variables_outcomes.R")

# Index date 2015-03-01 for everyone.
#   AMI: days 1-30 (to 2015-03-31) only a new RIKSHIA admission after the
#        index stay counts; from 2015-04-01 only a PAR main diagnosis.
#   Stroke, HF: PAR main diagnosis more than 7 days after index
#        (from 2015-03-09).
check_outcome_dates <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  DBI::dbWriteTable(con, "par_sv_raw", data.frame(
    LopNr = c(1, 2, 3, 4, 4, 5, 6, 7, 8, 9, 10, 13, 14, 19, 19, 19, 21, 22),
    INDATUMA = c(
      "20150303",              # 1  PAR AMI in the first 30 days: not counted
      "20150331",              # 2  PAR AMI on day 30: not counted
      "20150401",              # 3  PAR AMI on day 31: counts
      "20160101", "20170101",  # 4  two strokes: the earliest counts
      "20150302",              # 5  HF the day after index: blanked
      "20150308",              # 6  HF on day 7: blanked
      "20150601",              # 7  HF as secondary diagnosis only
      "19980101",              # 8  ICD-9 410 before index
      "20150601",              # 9  ICD-9 stroke code 434
      "20170101",              # 10 PAR AMI (RIKSHIA 2016 is after day 30)
      "20150309",              # 13 HF on day 8: counts
      "20150310",              # 14 PAR AMI on day 9: not counted
      "20150315",              # 19 stroke on day 14, inside the long index stay
      "20150403",              # 19 PAR AMI on day 33, inside the long index stay
      "20150410",              # 19 PAR AMI after the index stay ended (04-05): counts
      "20150304",              # 21 thoracic surgery stay 03-04 to 03-12 (PAR only)
      "20150301"               # 22 the index hospital stay in PAR, 03-01 to 03-06
    ),
    HDIA = c("I219", "I21", "I214", "I639", "I619", "I509", "I50", "J18",
             "410A", "434X", "I21", "I500", "I21", "I639", "I214", "I219", "I214", "I214"),
    DIA1 = c(rep(NA, 7), "I50", rep(NA, 10))
  ))
  # Discharge dates: the admission date, except the two PAR-only stays.
  DBI::dbExecute(con, "ALTER TABLE par_sv_raw ADD COLUMN UTDATUMA VARCHAR")
  DBI::dbExecute(con, "UPDATE par_sv_raw SET UTDATUMA = CASE
    WHEN LopNr = 21 THEN '20150312' WHEN LopNr = 22 THEN '20150306' ELSE INDATUMA END")

  DBI::dbWriteTable(con, "rikshia", data.frame(
    LopNr = c(10, 11, 12, 12, 12, 14, 9, 15, 15, 15, 15, 16, 16, 17, 18, 18, 18, 19, 19, 20, 20, 20, 20, 21, 21, 22, 22, 22, 23, 23, 24, 24),
    ADMISSION_DATE = as.Date(c(
      "2016-05-01",  # 10 RIKSHIA AMI after day 30: not counted
      "2015-03-15",  # 11 new RIKSHIA admission on day 14, no index stay: counts
      "2015-03-01",  # 12 index stay 03-01 to 03-05
      "2015-03-05",  # 12 transfer admitted on the index discharge date: not counted
      "2015-03-20",  # 12 reinfarction on day 19: counts
      "2015-03-10",  # 14 RIKSHIA admission on day 9: counts
      "2015-03-12",  # 9  RIKSHIA registration without an AMI diagnosis
      "2015-03-01",  # 15 chain of transfers: index 03-01 to 03-02,
      "2015-03-02",  # 15   transfer 03-02 to 03-03,
      "2015-03-03",  # 15   transfer 03-03 to 03-08: one stay, not counted
      "2015-03-09",  # 15 readmission the day after the chain ends: counts
      "2015-03-01",  # 16 index stay with no discharge date (end unknown)
      "2015-03-02",  # 16 transfer the next day: not counted
      "2015-03-01",  # 17 index stay discharged before admission (invalid):
                     #    the index registration is not its own reinfarction
      "2015-03-01",  # 18 duplicate index records: one discharged 03-05,
      "2015-03-01",  # 18   one with no discharge date (end is still known)
      "2015-03-10",  # 18 reinfarction on day 9: counts
      "2015-03-01",  # 19 long index stay: 03-01 to 03-20,
      "2015-03-20",  # 19   transfer 03-20 to 04-05
      "2015-03-01",  # 20 index stay 03-01 to 03-03,
      "2015-03-03",  # 20   transfer with two records, one discharged 03-05,
      "2015-03-03",  # 20   one without a discharge date (end still known)
      "2015-03-20",  # 20 reinfarction on day 19: counts
      "2015-03-01",  # 21 index 03-01 to 03-04, then thoracic surgery in PAR only,
      "2015-03-12",  # 21   back on 03-12 with I21: the same stay, not counted
      "2015-03-01",  # 22 index registration 03-01 to 03-03 (CCU part),
      "2015-03-06",  # 22   new registration the day PAR discharge ends: not counted
      "2015-03-20",  # 22 reinfarction on day 19: counts
      "2015-03-01",  # 23 index 03-01 to 03-03; new registration on day 9
      "2015-03-10",  #    transferred from another unit: not counted
      "2015-03-01",  # 24 index 03-01 to 03-03; new registration on day 9 by
      "2015-03-10"   #    ambulance redirected to the PCI hospital: counts
    )),
    DISCHARGE_DATE = as.Date(c(
      "2016-05-05", "2015-03-20", "2015-03-05", "2015-03-10", "2015-03-25", "2015-03-15", "2015-03-14",
      "2015-03-02", "2015-03-03", "2015-03-08", "2015-03-12",
      NA, "2015-03-06",
      "2015-02-20",
      "2015-03-05", NA, "2015-03-14",
      "2015-03-20", "2015-04-05",
      "2015-03-03", "2015-03-05", NA, "2015-03-24",
      "2015-03-04", "2015-03-15",
      "2015-03-03", "2015-03-10", "2015-03-25",
      "2015-03-03", "2015-03-14", "2015-03-03", "2015-03-14"
    )),
    # Raw discharge diagnoses; person 14's AMI code is in a later position.
    DIAG1 = c("I214", "I219", "I210", "I214", "I21", "I10", "I200",
              "I214", "I214", "I214", "I219", "I214", "I214", "I214",
              "I214", "I214", "I214",
              "I214", "I214", "I214", "I214", "I214", "I219",
              "I214", "I214", "I214", "I214", "I219",
              "I214", "I219", "I214", "I219"),
    DIAG2 = c(NA, NA, NA, NA, NA, "I214", NA, rep(NA, 25))
  ))
  for (i in 3:31) DBI::dbExecute(con, sprintf("ALTER TABLE rikshia ADD COLUMN DIAG%d VARCHAR", i))
  # How the patient came in ("Överflyttad från"): 3 = other unit (person 23),
  # 1 = redirected ambulance (person 24); missing for everyone else.
  DBI::dbExecute(con, "ALTER TABLE rikshia ADD COLUMN TRANSFERREDPATIENT INTEGER")
  DBI::dbExecute(con, "UPDATE rikshia SET TRANSFERREDPATIENT = 3
                       WHERE LopNr = 23 AND ADMISSION_DATE = DATE '2015-03-10'")
  DBI::dbExecute(con, "UPDATE rikshia SET TRANSFERREDPATIENT = 1
                       WHERE LopNr = 24 AND ADMISSION_DATE = DATE '2015-03-10'")

  for (date_type in c("text", "integer")) {
    index_dates <- rep("20150301", 24)
    if (date_type == "integer") index_dates <- as.integer(index_dates)
    cohort <- dplyr::copy_to(
      con, data.frame(LopNr = 1:24, Datum = index_dates),
      paste0("cohort_", date_type), temporary = TRUE
    )
    result <- add_outcome_dates(con, cohort, parquet_base = "unused") |>
      dplyr::collect()
    result <- result[order(result$LopNr), ]

    stopifnot(
      nrow(result) == 24L,
      identical(
        as.integer(result$AMIDate),
        c(NA, NA, 20150401L, NA, NA, NA, NA, NA, NA, 20170101L, 20150315L, 20150320L, NA, 20150310L,
          20150309L, NA, NA, 20150310L, 20150410L, 20150320L, NA, 20150320L, NA, 20150310L)
      ),
      identical(
        as.integer(result$StrokeDate),
        c(NA, NA, NA, 20160101L, NA, NA, NA, NA, 20150601L, NA, NA, NA, NA, NA, NA, NA, NA, NA, NA, NA, NA, NA, NA, NA)
      ),
      identical(
        as.integer(result$HFHospDate),
        c(rep(NA, 12), 20150309L, rep(NA, 11))
      ),
      # Index stay end unknown (no valid discharge): persons 16 and 17 only;
      # person 18 has a duplicate without a date but also a valid one.
      # Person 12's chain and person 15's transfers have valid dates.
      identical(
        as.integer(result$IndexStayEndUnknown),
        c(rep(0L, 15), 1L, 1L, rep(0L, 7))
      )
    )
  }
}

check_outcome_dates()
message("Synthetic outcome date checks passed")
