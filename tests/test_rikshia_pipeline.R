source("R/subprojects/rikshia/run_project.R")
source("tests/synthetic_registries.R")

# End-to-end run of run_rikshia_project() on synthetic Parquet files
# (see tests/synthetic_registries.R for the persons).
check_rikshia_pipeline <- function() {
  root <- tempfile("rikshia_test_")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  cfg <- synthetic_cfg(root)
  write_synthetic_registries(cfg$paths$parquet)

  run <- suppressMessages(run_rikshia_project(cfg = cfg, overwrite = TRUE))

  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)
  out <- DBI::dbGetQuery(con, sprintf(
    "SELECT * FROM read_parquet('%s') ORDER BY LopNr, Datum, LVEF", run$out_path
  ))
  row <- function(lopnr, datum) out[which(out$LopNr == lopnr & out$Datum == datum), ]
  undated <- out[is.na(out$Datum), ]
  eos <- as.Date("2022-12-31")

  stopifnot(
    # All RIKSHIA records are kept, including both records of one admission.
    nrow(out) == 7L,
    identical(as.numeric(out$LopNr), c(1, 1, 2, 2, 3, 4, 4)),
    identical(as.integer(out$n_rikshia_rows_same_admission), c(2L, 2L, 1L, 1L, 1L, 1L, NA)),
    identical(out$LVEF[out$LopNr == 1], c(1, 2)),
    # The wide RIKSHIA columns are joined back per record; the helper
    # columns used for that join are not in the output.
    all(c("DIAG1", "DIAG31", "DISCHARGE_DATE") %in% names(out)),
    !any(c("ADMISSION_DATE", "filename", "file_row_number", "source_file", "source_row") %in% names(out)),
    identical(out$DIAG2[out$LopNr == 2], c(NA, "I214")),

    # Personnummer flags from SCB's background table, one row per person, so
    # the row count above is unchanged.
    all(c("AterPNr", "SenPNr", "FelSenPNr", "n_grunduppg_rows") %in% names(out)),
    identical(as.numeric(out$AterPNr), c(0, 0, 0, 0, 1, 0, 0)),
    identical(as.numeric(out$FelSenPNr), c(0, 0, 0, 0, 0, 1, 1)),
    all(out$SenPNr == 1), all(out$n_grunduppg_rows == 1L),

    # Whether the registration is an AMI, from raw discharge diagnoses.
    identical(as.integer(out$IndexAMI_main),  c(1L, 1L, 1L, 0L, 0L, 1L, 1L)),
    identical(as.integer(out$IndexAMI_any),   c(1L, 1L, 1L, 1L, 0L, 1L, 1L)),
    identical(as.integer(out$IndexAMI_first), c(1L, 1L, 1L, 0L, 0L, 1L, 0L)),

    # Education from LISA: person 1 has no known level in 2014 (the year
    # before index), so the 2013 level is used; the others are not in LISA.
    identical(as.integer(out$Education_level), c(4L, 4L, NA, NA, NA, NA, NA)),
    identical(as.integer(out$Education_3cat), c(2L, 2L, NA, NA, NA, NA, NA)),
    identical(as.integer(out$Education_year), c(2013L, 2013L, NA, NA, NA, NA, NA)),
    # Income from LISA in the year before index (2014 for person 1); raw
    # LISA columns are not added to the rikshia output.
    identical(out$DispInk_harm, c(200, 200, NA, NA, NA, NA, NA)),
    identical(as.integer(out$LISA_year), c(2014L, 2014L, 2014L, 2015L, 2015L, 2014L, NA)),
    !"DispInk04" %in% names(out),
    # Civil status from RTB in the year before index; RTB's raw columns are
    # not added to the rikshia output.
    identical(as.integer(out$Civil_cat), c(1L, 1L, NA, NA, NA, NA, NA)),
    identical(as.integer(out$RTB_year), c(2014L, 2014L, 2014L, 2015L, 2015L, 2014L, NA)),
    !"Civil" %in% names(out),
    # First creatinine and eGFR (CKD-EPI 2021): age = index year - 1950;
    # person 3 is a woman. A 0 is no value; the undated registration has no
    # index date, so its values are NA.
    isTRUE(all.equal(out$Creatinine_first, c(88.4, 90, NA, NA, 70.72, 120, NA))),
    identical(as.integer(out$Creatinine_day), c(0L, 0L, NA, NA, -1L, NA, NA)),
    isTRUE(all.equal(round(out$eGFR_first, 2), c(83.52, 81.75, NA, NA, 81.21, 57.88, NA))),
    # Country of birth; person 4's country is unknown ("Okänt").
    identical(as.integer(out$Born_abroad), c(0L, 0L, 0L, 0L, 1L, 1L, 1L)),
    identical(as.integer(out$Birth_region), c(1L, 1L, 1L, 1L, 4L, NA, NA)),

    # A registration without an admission date has no index date: it is
    # kept with its RIKSHIA columns and AMI flags, but everything measured
    # from the index date is NA, not 0.
    nrow(undated) == 1L, undated$LVEF == 2, undated$DIAG1 == "I214",
    is.na(undated$kom_hypertension), is.na(undated$CCI_weighted),
    is.na(undated$LMR_aspirin_6m), is.na(undated$SCAAR_had_pci),
    is.na(undated$DM), is.na(undated$AMIDate), is.na(undated$IndexStayEndUnknown),
    is.na(undated$Death_event), is.na(undated$CensorDate), is.na(undated$FollowUpDays),

    # SCAAR flags are computed once per admission and attached to both
    # records; the stay window uses the latest discharge date.
    all(out$SCAAR_had_pci[out$LopNr == 1] == 1L),
    # Two records of one admission must not double-count its procedures.
    all(out$SCAAR_n_procedures[out$LopNr == 1] == 1L),
    row(2, 20150601L)$SCAAR_had_angio == 1L, row(2, 20150601L)$SCAAR_had_pci == 0L,
    row(2, 20180101L)$SCAAR_had_angio == 0L,
    # Person 3's angiography is dated after the recorded discharge but has the
    # stay's care-episode id (sos_mceid), so it belongs to the stay.
    row(3, 20160110L)$SCAAR_had_angio == 1L, row(3, 20160110L)$SCAAR_indikation == 4,
    # Delays of the first PCI in the stay, across midnight.
    all(out$SCAAR_symptom_to_wire_min[out$LopNr == 1] == 95L),
    all(out$SCAAR_ecg_to_puncture_min[out$LopNr == 1] == 40L),
    is.na(row(2, 20150601L)$SCAAR_symptom_to_wire_min),

    # Death, CV death, emigration censoring, administrative end.
    row(2, 20150601L)$Death_event == 1L, row(2, 20150601L)$CVDeath_event == 1L,
    row(2, 20150601L)$CensorDate == as.Date("2020-01-01"),
    row(2, 20180101L)$Death_event == 1L,
    row(3, 20160110L)$CensorDate == as.Date("2017-05-01"),
    row(3, 20160110L)$Death_event == 0L,
    row(3, 20160110L)$FollowUpDays == as.integer(as.Date("2017-05-01") - as.Date("2016-01-10")),
    row(4, 20150201L)$CensorDate == eos,
    is.na(row(4, 20150201L)$EmigDate),

    # Baseline flags: PAR kom, Charlson, LMR with the 6-month window.
    row(4, 20150201L)$kom_hypertension == 1L, row(4, 20150201L)$kom_copd == 1L,
    row(4, 20150201L)$kom_mi == 0L,
    # The PAR record of the 2018 admission itself (I214, discharged
    # 2018-01-04) is not a comorbidity at that index date.
    row(2, 20180101L)$kom_mi == 0L,
    row(4, 20150201L)$CCI_chronic_obstructive_pulmonary_disease == 1L,
    row(4, 20150201L)$CCI_weighted == 1,
    row(1, 20150301L)[1, "CCI_weighted"] == 0,
    row(4, 20150201L)$LMR_aspirin_6m == 1L,
    row(4, 20150201L)$LMR_fibrates_6m == 1L,
    row(4, 20150201L)$LMR_bempedoic_acid_6m == 0L,
    row(4, 20150201L)$LMR_statin_6m == 0L,

    # Diabetes from a drug, hypertension from a diagnosis.
    all(out$DM[out$LopNr == 1] == 1L), all(out$DM_drug[out$LopNr == 1] == 1L),
    row(4, 20150201L)$HTN == 1L, row(4, 20150201L)$DM == 0L,
    row(4, 20150201L)$LMR_complete_lookback == 1L,

    # Outcomes: the 2018 admission is a subsequent AMI for the 2015 index;
    # MACE is the earliest of CV death, AMI and stroke.
    row(2, 20150601L)$AMIDate == 20180101L, row(2, 20150601L)$AMI_event == 1L,
    row(2, 20150601L)$AMI_days == as.integer(as.Date("2018-01-01") - as.Date("2015-06-01")),
    row(2, 20150601L)$MACEDate == 20180101L, row(2, 20150601L)$MACE_event == 1L,
    is.na(row(2, 20180101L)$AMIDate), row(2, 20180101L)$AMI_event == 0L,
    row(2, 20180101L)$MACE_event == 1L, row(2, 20180101L)$MACEDate == 20200101L,
    # A stroke after emigration is not an event; time runs to CensorDate.
    row(3, 20160110L)$StrokeDate == 20180101L,
    row(3, 20160110L)$Stroke_event == 0L, row(3, 20160110L)$MACE_event == 0L,
    row(3, 20160110L)$Stroke_days == row(3, 20160110L)$FollowUpDays,
    all(out$Stroke_event == 0L, na.rm = TRUE), all(out$HFHosp_event == 0L, na.rm = TRUE)
  )

  summary_lines <- readLines(file.path(run$paths$qc, "summary.txt"))
  stopifnot(
    any(grepl("^n_rows: +7$", summary_lines)), any(grepl("^n_rows_no_admission_date: 1$", summary_lines)),
    any(grepl("^n_patients: +4$", summary_lines)),
    any(grepl("^n_rows_dup_admission: 2$", summary_lines)),
    # The v4 masking rules (registry_manifest.yaml) remove every code of
    # these two flags, so they are NA; the scores are still computed.
    any(grepl("^unavailable_in_delivery: kom_thyroid_disease, CCI_hemiplegia$", summary_lines)),
    all(is.na(out$kom_thyroid_disease)), all(is.na(out$CCI_hemiplegia)),
    # Not NA where the registration has an admission date.
    !anyNA(out$kom_mi[!is.na(out$Datum)]), !anyNA(out$CCI_weighted[!is.na(out$Datum)]),
    !anyNA(out$CCI_unweighted[!is.na(out$Datum)])
  )
}

check_rikshia_pipeline()
message("Synthetic RIKSHIA pipeline checks passed")
