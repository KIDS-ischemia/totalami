# Synthetic registry Parquet files for end-to-end pipeline tests.
# Not a test itself; sourced by tests/test_*_pipeline.R and
# tests/test_parquet_column_check.R. Files are written to the paths given by
# registry_manifest.yaml, so the tests also exercise the manifest lookup.
#
# Persons (all index admissions 2015-2016):
#   1    RIKSHIA admission 2015-03-01 recorded twice (discharge 03-06 and
#        03-07, LVEF 1 and 2); PCI in SCAAR on 03-02; metformin before index.
#        Case with comparators 101 and 102.
#   2    RIKSHIA admissions 2015-06-01 and 2018-01-01; the second is a
#        subsequent AMI, also in PAR as main diagnosis; angiography without
#        PCI 2015-06-02; CV death 2020-01-01. Case (2015) with comparator 201.
#   3    RIKSHIA admission 2016-01-10; emigrates 2017-05-01; stroke
#        2018-01-01 after emigration (not an event). Not in the matching file.
#   4    RIKSHIA admission 2015-02-01; hypertension (inpatient 2010), COPD
#        (outpatient 2012); aspirin and a fibrate within 6 months, a statin
#        before that. Case with comparator 401.
#   101  comparator; prior MI 2012; emigration before index (ignored);
#        ischaemic stroke 2017-01-01.
#   102  comparator; HF hospitalisation 2015-12-01; emigrates 2016-01-01.
#   201  comparator; non-CV death 2018-01-01.
#   401  comparator.

source("R/utils/db_connect.R")

write_parquet_file <- function(con, df, path) {
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  DBI::dbWriteTable(con, "tmp_write", df, overwrite = TRUE)
  DBI::dbExecute(con, sprintf("COPY tmp_write TO '%s' (FORMAT PARQUET)", path))
  DBI::dbRemoveTable(con, "tmp_write")
}

# Single-file table: <registry dir>/<stem>.parquet
table_file <- function(parquet, registry, table) {
  file.path(registry_dir(parquet, registry), paste0(registry_table_stem(registry, table), ".parquet"))
}

# Chunked table: <registry dir>/<stem>/part-0001.parquet
table_chunk <- function(parquet, registry, table) {
  file.path(registry_dir(parquet, registry), registry_table_stem(registry, table), "part-0001.parquet")
}

par_rows <- function(lopnr, indatuma, hdia, op = NA_character_) {
  rows <- data.frame(LopNr = lopnr, INDATUMA = indatuma, HDIA = hdia)
  for (i in 1:30) rows[[paste0("DIA", i)]] <- NA_character_
  rows$OP <- op
  rows
}

write_synthetic_registries <- function(parquet) {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  write_parquet_file(con, data.frame(
    # Person 5: a case with the placeholder index date 1969-01-01 and no
    # RIKSHIA registration (comparator 501).
    LopNr = c(1, 1, 2, 4, 5),
    Datum = c("20150301", "20150301", "20150601", "20150201", "19690101"),
    LopNrKontroll = c(101, 102, 201, 401, 501),
    Sekvens = c(1, 2, 1, 1, 1),
    FoddAr = 1950, Kon = 1, Lan = 1
  ), table_file(parquet, "totalami", "kopplkontroller"))

  write_parquet_file(con, data.frame(
    LopNr = c(3, 102, 101),
    SenUtvDatum = c("20170501", "20160101", "20100101")
  ), table_file(parquet, "totalami", "senutv"))

  # Person 102 changed personnummer: two rows, SenPNr 0 (earlier) and 1
  # (latest), with different values. Person 3 has a reused personnummer
  # (AterPNr 1); person 4's latest personnummer is incorrect (FelSenPNr 1).
  write_parquet_file(con, data.frame(
    LopNr = c(1, 2, 3, 4, 101, 102, 102, 201, 401), FoddAr = 1950,
    Kon = c(1, 1, 2, 1, 1, 1, 1, 1, 1),
    Kontroll = c(0, 0, 0, 0, 1, 1, 1, 1, 1),
    SenPNr = c(1, 1, 1, 1, 1, 0, 1, 1, 1),
    AterPNr = c(0, 0, 1, 0, 0, 0, 0, 0, 0),
    FelSenPNr = c(0, 0, 0, 1, 0, 0, 0, 0, 0),
    UtlSvBakg = c("22", "21", "11", "11", "11", "11", "22", "22", ""),
    FodelselandGrp = c("Sverige", "Sverige", "Asien", "Okänt", "Norden utom Sverige",
                       "Afrika", "Sverige", "Sverige", "")
  ), table_file(parquet, "totalami", "grunduppg"))

  write_parquet_file(con, data.frame(
    LopNr = c(1, 1, 2, 2, 3, 4, 4),
    ADMISSION_DATE = as.Date(c(
      "2015-03-01", "2015-03-01", "2015-06-01", "2018-01-01", "2016-01-10", "2015-02-01", NA
    )),
    DISCHARGE_DATE = as.Date(c(
      "2015-03-06", "2015-03-07", "2015-06-05", "2018-01-04", "2016-01-15", "2015-02-05", "2015-03-10"
    )),
    LVEF = c(1, 2, 3, 3, 4, 1, 2),
    sos_mceid = c(11, 12, 21, 22, 31, 41, 42),
    TRANSFERREDPATIENT = 0,  # came directly ("Överflyttad från" = Nej)
    # First creatinine (UCR's copy): person 3's sample is from the emergency
    # visit the day before admission; a 0 is not a value; undated samples.
    D_S_CREATININ = c(88.4, 90, NA, 0, 70.72, 120, 100),
    D_CREATDATE = as.Date(c("2015-03-01", "2015-03-01", NA, NA, "2016-01-09", NA, NA)),
    # 2018 admission of person 2: AMI only as a secondary diagnosis;
    # person 3: chest pain, not an AMI; person 4's second registration has no
    # admission date.
    DIAG1 = c("I214", "I214", "I210", "I200", "R074", "I214", "I214"),
    DIAG2 = c(NA, NA, NA, "I214", NA, NA, NA)
  ) |> cbind(stats::setNames(
    as.data.frame(matrix(NA_character_, nrow = 7, ncol = 29)), paste0("DIAG", 3:31)
  )), table_chunk(parquet, "rikshia", "main"))

  # Person 3: an angiography dated after the recorded discharge, registered
  # in the same care episode (sos_mceid 31) as the 2016 RIKSHIA stay.
  write_parquet_file(con, data.frame(
    LopNr = c(1, 2, 3),
    sos_mceid = c(11, 21, 31),
    INTERDAT = as.Date(c("2015-03-02", "2015-06-02", "2016-01-17")),
    REGTYP = c(3, 1, 1),
    INDIKATION = c(1, 2, 4),
    # Person 1: symptoms 23:30 the evening before the PCI, wire 01:05.
    SYMPTOM_ONSET_MISSING = c(0, 0, 0),
    SYMPTOM_ONSET_DATE = as.Date(c("2015-03-01", NA, NA)),
    SYMPTOM_ONSET_TIME = c("23:30:00", NA, NA),
    PREHOSPITAL_ECG_DATE = as.Date(c("2015-03-02", NA, NA)),
    PREHOSPITAL_ECG_TIME = c("00:10:00", NA, NA),
    STICKDAT = as.Date(c("2015-03-02", "2015-06-02", "2016-01-17")),
    STICKTID = c("00:50:00", "11:00:00", "09:00:00"),
    LEDPASSDAT = as.Date(c("2015-03-02", NA, NA)),
    LEDPASSTID = c("01:05:00", NA, NA)
  ), table_file(parquet, "scaar", "procedures"))

  # Coronary CT angiography: person 101 in 2014 (before index), with an
  # unknown prior-MI answer.
  write_parquet_file(con, data.frame(
    LopNr = 101, sos_sid = "ct1", CTDAT = as.Date("2014-05-01"),
    INDIKATION_MAIN = 1, TIDINF = 9, TATAST_STENOS_GRAD = 4, CALCIUMSCORE = 250
  ), table_file(parquet, "scaar", "ct_procedures"))

  write_parquet_file(con, data.frame(
    LopNr = c(2, 201),
    DODSDAT = c("20200101", "20180101"),
    ULORSAK = c("I21", "C34")
  ), table_file(parquet, "dors", "main"))

  rtb_dir <- registry_dir(parquet, "rtb")
  # RTB: index dates in 2015 use 2014 (the year before index); 2015 has
  # other values to show it is not used. Person 102 has two rows in RTB 2014
  # (civil status disagrees) and in LISA 2014 (income agrees), as after a
  # change of personnummer.
  write_parquet_file(con, data.frame(
    LopNr = c(1, 101, 102, 102), Alder = 64, Kon = 1, Civil = c("G", "OG", "G", "S"),
    Forsamling = 1, Kommun = 180, Lan = 1
  ), file.path(rtb_dir, "rtb_2014.parquet"))
  write_parquet_file(con, data.frame(
    LopNr = c(1, 101, 102), Alderslut = 65, Kon = 1, Civil = c("S", "S", "S"),
    Forsamling = 2, Kommun = 181, Lan = 1
  ), file.path(rtb_dir, "rtb_2015.parquet"))
  # LISA: index dates in 2015 use 2014 (the year before index). 2015 has
  # other values to show it is not used; 2013 is used when the later files
  # are removed (latest LISA year before the year before index).
  # Education: person 1 has "*" (not known) in 2014, so the 2013 level is
  # used; 2015 levels are after the year before index and not used.
  lisa_dir <- registry_dir(parquet, "lisa")
  write_parquet_file(con, data.frame(
    LopNr = c(1, 101), DispInk04 = c(150, 250), Sun2000niva_old = c("4", "5")
  ), file.path(lisa_dir, "lisa_2013.parquet"))
  write_parquet_file(con, data.frame(
    LopNr = c(1, 101, 102, 102), DispInk04 = c(200, 300, 400, 400),
    Sun2000niva_old = c("*", "6", "2", "2")
  ), file.path(lisa_dir, "lisa_2014.parquet"))
  write_parquet_file(con, data.frame(
    LopNr = c(1, 101, 102), DispInk04 = c(900, 900, 900), Sun2000niva_old = "7"
  ), file.path(lisa_dir, "lisa_2015.parquet"))

  par_sv <- par_rows(
    lopnr = c(4, 101, 101, 102, 3, 2),
    indatuma = c("20100101", "20120101", "20170101", "20151201", "20180101", "20180101"),
    hdia = c("I10", "I219", "I639", "I509", "I639", "I214")
  )
  par_sv$UTDATUMA <- c("20100103", "20120105", "20170110", "20151210", "20180105", "20180104")
  write_parquet_file(con, par_sv, table_chunk(parquet, "par_sv", "main"))
  write_parquet_file(
    con, par_rows(lopnr = 4, indatuma = "20120101", hdia = "J44"),
    table_chunk(parquet, "par_ov", "main")
  )

  write_parquet_file(con, data.frame(
    LopNr = c(4, 4, 4, 1),
    ATC = c("B01AC06", "C10AA01", "C10AB05", "A10BA02"),
    EDATUM = c("2015-01-01", "2014-01-01", "2015-01-15", "2015-02-01")
  ), table_chunk(parquet, "lmr", "main"))
}

synthetic_cfg <- function(root) {
  list(paths = list(
    parquet = file.path(root, "parquet"),
    derived = file.path(root, "derived"),
    end_of_followup = "2022-12-31"
  ))
}
