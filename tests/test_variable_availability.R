source("R/variables/variables_kom.R")
source("R/variables/variables_charlson.R")

# Small masking rules and kom definitions in a temporary resources directory.
# Expected status per variable:
#   kom_mi               available    I21 and ICD-9 410 are kept in full
#   kom_ckd              partial      N18 kept; N185 truncated to N18
#   kom_thyroid_disease  unavailable  E00-E07: no rule, all blanked
#   kom_dialysis         partial      Z49 blanked; KOP V9200 kept
write_test_resources <- function(resources_dir) {
  write_csv <- function(df, file) {
    utils::write.csv(df, file.path(resources_dir, file), row.names = FALSE)
  }
  write_csv(data.frame(
    code_system = c("icd10", "icd10", "icd9", "kop"),
    from = c("I00", "N00", "410", "V9200"),
    to = c("I99", "N29", "436", "V9200"),
    match = "range",
    level = c("full", "3", "full", "full"),
    precedence = 1,
    source = "test"
  ), "masking.csv")
  write_csv(data.frame(
    variable_name = c("kom_mi", "kom_ckd", "kom_thyroid_disease", "kom_dialysis", "kom_dialysis"),
    source = c("par_diagnosis", "par_diagnosis", "par_diagnosis", "par_diagnosis", "par_operation"),
    pattern = c("I21|410", "N18|N185", "E0[0-7]", "Z49", "V9200"),
    date_rule = "discharged_before_index",
    description = "test"
  ), "variable_definitions_kom.csv")
  write_csv(data.frame(
    variable_name = c("myocardial_infarction", "hemiplegia"),
    icd10_pattern = c("I21", "G81"), icd9_pattern = c("410", "342")
  ), "variable_definitions_charlson.csv")
}

check_availability_status <- function(resources_dir) {
  masking_path <- file.path(resources_dir, "masking.csv")
  availability <- variable_availability(masking_path = masking_path, resources_dir = resources_dir)
  status <- stats::setNames(availability$status, availability$variable)

  stopifnot(
    identical(availability$definitions, c(rep("kom", 4), rep("charlson", 2))),
    identical(status[["kom_mi"]], "available"),
    identical(status[["kom_ckd"]], "partial"),
    identical(status[["kom_thyroid_disease"]], "unavailable"),
    # Both rows of a variable are combined: the operation code is kept.
    identical(status[["kom_dialysis"]], "partial"),
    # Charlson variables are named as their output columns.
    identical(status[["CCI_myocardial_infarction"]], "available"),
    identical(status[["CCI_hemiplegia"]], "unavailable"),
    availability$n_codes[availability$variable == "kom_thyroid_disease"] == 8L,
    availability$n_lost[availability$variable == "kom_thyroid_disease"] == 8L,
    availability$n_lost[availability$variable == "kom_mi"] == 0L,
    availability$lost_codes[availability$variable == "kom_ckd"] == "N185 (as N18)",
    availability$lost_codes[availability$variable == "kom_dialysis"] == "Z49",
    setequal(
      unavailable_variables(masking_path = masking_path, resources_dir = resources_dir),
      c("kom_thyroid_disease", "CCI_hemiplegia")
    ),
    # Without masking rules everything is available.
    all(variable_availability(masking_path = NA, resources_dir = resources_dir)$status == "available")
  )

  # check_code_masking() writes the availability next to the code report.
  suppressMessages(check_code_masking(masking_path = masking_path, resources_dir = resources_dir))
  written <- utils::read.csv(file.path(resources_dir, "metadata", "variable_availability.csv"))
  stopifnot(identical(written$status, availability$status))
}

# add_kom_flags(): the unavailable flag is NA for everyone, even for a person
# with a matching code; the other flags are 0/1.
#   1  I21 and E05 (2014)     kom_mi = 1, kom_thyroid_disease = NA
#   2  KOP V9200 (2014)       kom_dialysis = 1
#   3  no PAR records         0, kom_thyroid_disease = NA
check_kom_flags_na <- function(con, resources_dir) {
  DBI::dbWriteTable(con, "par_diag_long", data.frame(
    LopNr = c(1L, 1L), INDATUMA = "20140101", UTDATUMA = "20140105",
    diag_code = c("I21", "E05")
  ), overwrite = TRUE)
  DBI::dbWriteTable(con, "par_op_long", data.frame(
    LopNr = 2L, UTDATUMA = "20140105", op_code = "V9200"
  ), overwrite = TRUE)
  cohort <- dplyr::copy_to(con, data.frame(LopNr = 1:3, Datum = 20150301L),
                           "availability_kom_cohort", temporary = TRUE, overwrite = TRUE)

  run <- function(masking_path) {
    result <- add_kom_flags(
      con, cohort, parquet_base = "unused",
      variable_defs_path = file.path(resources_dir, "variable_definitions_kom.csv"),
      masking_path = masking_path
    ) |>
      dplyr::collect()
    result[order(result$LopNr), ]
  }

  result <- run(file.path(resources_dir, "masking.csv"))
  stopifnot(
    is.integer(result$kom_thyroid_disease),
    all(is.na(result$kom_thyroid_disease)),
    identical(result$kom_mi, c(1L, 0L, 0L)),
    identical(result$kom_dialysis, c(0L, 1L, 0L)),
    identical(result$kom_ckd, c(0L, 0L, 0L))
  )

  # Masking off: the flag is computed as usual.
  result <- run(NA)
  stopifnot(identical(result$kom_thyroid_disease, c(1L, 0L, 0L)))
}

# add_charlson_index() with the real definitions and rules that keep every
# ICD-9 and ICD-10 code except hemiplegia's (G114, G80-G83; ICD-9 342-344).
#   1  I21, I50, G81 (2019)   MI + CHF; hemiplegia NA
#   2  C50, C78 (2019)        metastatic tumour suppresses malignancy
#   3  no PAR records         0
check_charlson_na <- function(con) {
  rules_path <- tempfile(fileext = ".csv")
  on.exit(unlink(rules_path), add = TRUE)
  utils::write.csv(data.frame(
    code_system = c("icd10", "icd10", "icd10", "icd10", "icd10", "icd9", "icd9", "icd9"),
    from = c("A00", "G12", "G84", "G110", "G115", "000", "345", "V00"),
    to = c("G10", "G79", "Z99", "G113", "G119", "341", "999", "V99"),
    match = "range", level = "full", precedence = 1, source = "test"
  ), rules_path, row.names = FALSE)

  defs_path <- "resources/variable_definitions_charlson.csv"
  availability <- definition_availability("charlson", defs_path, rules_path)
  stopifnot(
    identical(availability$variable[availability$status != "available"], "CCI_hemiplegia"),
    identical(availability$status[availability$variable == "CCI_hemiplegia"], "unavailable")
  )

  DBI::dbWriteTable(con, "par_diag_long", data.frame(
    LopNr = c(1L, 1L, 1L, 2L, 2L), UTDATUMA = "20190101",
    diag_code = c("I21", "I50", "G81", "C50", "C78")
  ), overwrite = TRUE)
  cohort <- dplyr::copy_to(con, data.frame(LopNr = 1:3, Datum = "20200101"),
                           "availability_charlson_cohort", temporary = TRUE, overwrite = TRUE)

  run <- function(masking_path) {
    result <- add_charlson_index(con, cohort, defs_path, parquet_base = "unused",
                                 masking_path = masking_path) |>
      dplyr::collect()
    result[order(result$LopNr), ]
  }

  result <- run(rules_path)
  defs <- read.csv(defs_path, stringsAsFactors = FALSE, na.strings = "")
  defs <- defs[defs$variable_name != "liver_special", ]
  components <- as.matrix(result[paste0("CCI_", defs$variable_name)])
  stopifnot(
    is.integer(result$CCI_hemiplegia),
    all(is.na(result$CCI_hemiplegia)),
    # The other components are 0/1, and the scores are the sum of them.
    !anyNA(components[, colnames(components) != "CCI_hemiplegia"]),
    !anyNA(result$CCI_unweighted), !anyNA(result$CCI_weighted),
    all(result$CCI_unweighted == rowSums(components, na.rm = TRUE)),
    all(result$CCI_weighted ==
          rowSums(sweep(components, 2, defs$score_weight, "*"), na.rm = TRUE)),
    identical(result$CCI_myocardial_infarction, c(1L, 0L, 0L)),
    identical(as.numeric(result$CCI_unweighted), c(2, 1, 0)),
    identical(as.numeric(result$CCI_weighted), c(2, 6, 0)),
    identical(result$CCI_malignancy, c(0L, 0L, 0L)),
    identical(result$CCI_any_malignancy, c(0L, 1L, 0L))
  )

  # Masking off: hemiplegia (weight 2) is counted.
  result <- run(NA)
  stopifnot(
    identical(result$CCI_hemiplegia, c(1L, 0L, 0L)),
    identical(as.numeric(result$CCI_weighted), c(4, 6, 0))
  )
}

# The delivery in use: the manifest names the v4 rules, which remove every
# code of kom_thyroid_disease and CCI_hemiplegia.
check_active_delivery <- function() {
  stopifnot(
    basename(active_masking_path()) == "code_masking_v4.csv",
    identical(unavailable_variables(), c("kom_thyroid_disease", "CCI_hemiplegia"))
  )

  # A manifest without code_masking: no masking.
  manifest_path <- tempfile(fileext = ".yaml")
  on.exit(unlink(manifest_path), add = TRUE)
  writeLines(c(
    "registries:",
    "  par_sv:",
    "    full_name: \"PAR\"",
    "    source_format: sas",
    "    source_subdir: \"par_sv\"",
    "    id_var: \"LopNr\""
  ), manifest_path)
  stopifnot(is.na(active_masking_path(manifest_path)))
}

resources_dir <- tempfile("availability_test_")
dir.create(resources_dir)
write_test_resources(resources_dir)
check_availability_status(resources_dir)

con <- get_duckdb_con()
check_kom_flags_na(con, resources_dir)
check_charlson_na(con)
disconnect_duckdb(con)

check_active_delivery()
unlink(resources_dir, recursive = TRUE)
message("Variable availability checks passed")
