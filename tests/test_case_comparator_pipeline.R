source("R/subprojects/case_comparator/run_project.R")
source("tests/synthetic_registries.R")

# End-to-end run of run_case_comparator_project() on synthetic Parquet files
# (see tests/synthetic_registries.R for the persons).
check_case_comparator_pipeline <- function() {
  root <- tempfile("case_comparator_test_")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  cfg <- synthetic_cfg(root)
  write_synthetic_registries(cfg$paths$parquet)

  run <- suppressMessages(run_case_comparator_project(cfg = cfg, overwrite = TRUE))
  out <- as.data.frame(arrow::read_parquet(file.path(
    run$paths$base, "TAMI4_case_control_analysis_set.parquet"
  )))
  out <- out[order(out$LopNr), ]
  rikshia <- as.data.frame(arrow::read_parquet(run$rikshia_out_path))
  row <- function(lopnr) out[out$LopNr == lopnr, ]
  eos <- as.Date("2022-12-31")

  stopifnot(
    # One row per person in each matched set.
    identical(as.numeric(out$LopNr), c(1, 2, 4, 5, 101, 102, 201, 401, 501)),
    identical(as.integer(out$Fall), c(1L, 1L, 1L, 1L, 0L, 0L, 0L, 0L, 0L)),
    # A case without a RIKSHIA registration on the index date flags its whole
    # matched set; other sets are 0.
    row(5)$case_without_rikshia == 1L, row(501)$case_without_rikshia == 1L,
    row(1)$case_without_rikshia == 0L, row(101)$case_without_rikshia == 0L,
    identical(row(101)$MatchId, "1_20150301"),
    row(1)$Datum == as.Date("2015-03-01"), row(101)$Datum == as.Date("2015-03-01"),

    # RIKSHIA columns are in a separate file with one row per case
    # admission. The case's admission has two RIKSHIA records; one is kept
    # and the count is in both files. Comparators have no RIKSHIA record.
    !"LVEF" %in% names(out),
    row(1)$n_rikshia_rows_same_admission == 2L,
    is.na(row(101)$n_rikshia_rows_same_admission),
    nrow(rikshia) == nrow(unique(rikshia[c("LopNr", "Datum")])),
    all(rikshia$LopNr %in% out$LopNr[out$Fall == 1]),
    rikshia$n_rikshia_rows_same_admission[rikshia$LopNr == 1] == 2L,
    rikshia$LVEF[rikshia$LopNr == 1] %in% c(1, 2),
    rikshia$Datum[rikshia$LopNr == 1] == as.Date("2015-03-01"),

    # Follow-up.
    row(2)$Death_event == 1L, row(2)$CVDeath_event == 1L,
    row(201)$Death_event == 1L, row(201)$CVDeath_event == 0L,
    row(102)$CensorDate == as.Date("2016-01-01"), row(102)$Death_event == 0L,
    # Emigration before the index date is ignored.
    row(101)$CensorDate == eos,

    # Baseline variables.
    row(101)$kom_mi == 1L, row(101)$kom_vascular_disease == 1L,
    row(4)$kom_hypertension == 1L, row(4)$kom_copd_before_index == 1L, row(1)$kom_mi == 0L,
    # The chronic-disease flags are renamed here (index stay not counted).
    !any(c("kom_copd", "kom_dementia", "kom_diabetes") %in% names(out)),
    all(c("kom_copd_before_index", "kom_dementia_before_index", "kom_diabetes_before_index") %in% names(out)),
    row(101)$CCI_myocardial_infarction == 1L,
    row(4)$CCI_chronic_obstructive_pulmonary_disease == 1L,
    row(4)$LMR_fibrates_6m == 1L, row(4)$LMR_statin_6m == 0L,
    # RTB and LISA from the year before index (2014), regardless of digits
    # in the path; RTB 2015 has other values and is not used.
    row(101)$Civil == "OG", row(101)$RTB_year == 2014L, row(101)$Kommun == 180,
    row(101)$DispInk04 == 300, row(101)$LISA_year == 2014L,
    row(101)$DispInk_harm == 300, is.na(row(101)$DispInkKE_harm),
    # The placeholder index date 1969-01-01 is before the first RTB and LISA
    # year in the data, so there is no year to take them from.
    is.na(row(5)$RTB_year), is.na(row(5)$LISA_year),
    row(1)$Civil == "G",
    # Civil status in four groups: G married, OG unmarried; person 102's two
    # RTB rows disagree, so Civil and Civil_cat are NA.
    row(1)$Civil_cat == 1L, row(101)$Civil_cat == 2L, is.na(row(102)$Civil_cat),
    is.na(row(5)$Civil_cat),
    # Education: the latest known level up to the year before index. Person 1
    # has "*" in 2014, so 2013 is used; 2015 is after the year before index.
    row(101)$Education_level == 6L, row(101)$Education_3cat == 3L, row(101)$Education_year == 2014L,
    row(1)$Education_level == 4L, row(1)$Education_3cat == 2L, row(1)$Education_year == 2013L,
    row(102)$Education_level == 2L, row(102)$Education_3cat == 1L,
    is.na(row(5)$Education_level), is.na(row(5)$Education_3cat),
    # Duplicate SCB rows (person 102, after a change of personnummer) do not
    # multiply the cohort rows: grunduppg uses the SenPNr = 1 row; in RTB
    # and LISA a value is kept when the rows agree and NA when they disagree.
    row(102)$UtlSvBakg == "22",
    # Country of birth: person 102's latest row (born in Sweden) is used.
    row(1)$Born_abroad == 0L, row(101)$Born_abroad == 1L, row(102)$Born_abroad == 0L,
    row(1)$Birth_region == 1L, row(101)$Birth_region == 2L, row(102)$Birth_region == 1L,
    is.na(row(401)$Born_abroad), is.na(row(401)$Birth_region),
    row(101)$Birth_country_group == 2L, row(102)$Birth_country_group == 1L,
    row(102)$n_grunduppg_rows == 2L,
    is.na(row(102)$Civil), row(102)$Kommun == 180, row(102)$DispInk04 == 400,
    row(101)$is_comparator_at_any_time == 1,

    # Diabetes and hypertension.
    row(1)$DM == 1L, row(4)$HTN == 1L, row(101)$HTN == 0L,

    # Outcomes after index, censored at CensorDate.
    row(2)$AMI_event == 1L, row(2)$MACE_event == 1L,
    row(101)$Stroke_event == 1L, row(101)$MACE_event == 1L,
    row(101)$Stroke_days == as.integer(as.Date("2017-01-01") - as.Date("2015-03-01")),
    row(102)$HFHosp_event == 1L, row(102)$MACE_event == 0L,
    # MACE with HF includes the HF hospitalisation.
    row(102)$MACEHF_event == 1L, row(102)$MACEHFDate == 20151201L,
    # A non-cardiovascular death is not MACE.
    row(201)$MACE_event == 0L, row(201)$MACE_days == row(201)$FollowUpDays,

    # The v4 masking rules (registry_manifest.yaml) remove every code of
    # these two flags, so they are NA and listed in the QC note.
    all(is.na(out$kom_thyroid_disease)), all(is.na(out$CCI_hemiplegia)),
    !anyNA(out$kom_mi), !anyNA(out$CCI_weighted),
    any(grepl(
      "^unavailable_in_delivery: kom_thyroid_disease, CCI_hemiplegia$",
      readLines(file.path(run$paths$qc, "summary.txt"))
    ))
  )

  # When the year before index is later than the latest LISA year in the
  # data, the latest year is used: without the 2014 and 2015 files, 2013.
  lisa_dir <- registry_dir(cfg$paths$parquet, "lisa")
  file.remove(file.path(lisa_dir, c("lisa_2014.parquet", "lisa_2015.parquet")))
  run <- suppressMessages(run_case_comparator_project(cfg = cfg, overwrite = TRUE))
  out <- as.data.frame(arrow::read_parquet(run$out_path))
  stopifnot(
    all(out$LISA_year[format(out$Datum, "%Y") == "2015"] == 2013L),
    out$DispInk04[out$LopNr == 101] == 250,
    is.na(out$DispInk04[out$LopNr == 102]),
    out$Education_level[out$LopNr == 101] == 5L,
    out$Education_year[out$LopNr == 101] == 2013L
  )
}

check_case_comparator_pipeline()
message("Synthetic case-comparator pipeline checks passed")
