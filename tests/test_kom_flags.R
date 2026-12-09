source("R/variables/variables_kom.R")
source("R/ingest/check_code_masking.R")

# These checks test the code lists and date rules, so masking is turned off
# (masking_path = NA); test_variable_availability.R tests the masking.
kom_defs_path <- "resources/variable_definitions_kom.csv"

# Raw PAR rows with HDIA and DIA1 (the long view below unpivots only these).
par_columns <- function(lopnr, indatuma, hdia, dia1 = NA_character_) {
  data.frame(LopNr = lopnr, INDATUMA = indatuma, HDIA = hdia, DIA1 = dia1)
}

register_test_par_views <- function(con, par_sv, par_ov) {
  DBI::dbWriteTable(con, "par_sv_raw", par_sv, overwrite = TRUE)
  DBI::dbWriteTable(con, "par_ov_raw", par_ov, overwrite = TRUE)
  DBI::dbExecute(con, "
    CREATE OR REPLACE VIEW par_diag_long AS
    SELECT LopNr, INDATUMA, UTDATUMA, diag_code FROM (
      SELECT LopNr, INDATUMA, INDATUMA AS UTDATUMA, HDIA, DIA1 FROM par_ov_raw
      UNION ALL
      SELECT LopNr, INDATUMA, UTDATUMA, HDIA, DIA1 FROM par_sv_raw
    ) UNPIVOT (diag_code FOR col IN (HDIA, DIA1))
    WHERE diag_code IS NOT NULL
  ")
  register_par_op_long(con, parquet_base = "unused")
}

# Index date is 2015-03-01 for everyone.
#   1   inpatient MI, discharged 2014                    kom_mi = 1
#   2   inpatient MI, discharged on the index date       kom_mi = 0
#   3   diabetes and COPD, admitted on the index date    kom_diabetes = kom_copd = 1
#   4   diabetes, admitted the day after index           kom_diabetes = 0
#   5   ICD-9 427D and 294B (1992)                       kom_af = kom_dementia = 1
#   6   KVÅ FNG02 and KOP 3065 (2010)                    kom_pci = kom_cabg = 1
#   7   FNG02 in a stay discharged on the index date     kom_pci = 0
#   8   dialysis diagnosis Z491 (outpatient 2014)        kom_dialysis = 1
#   9   dialysis operation KOP V9200 and N180 (1995)     kom_dialysis = kom_renal_failure = 1
#   10  no PAR records                                   all 0
#   11  outpatient I10 and E11 on the index date         kom_hypertension = 0, kom_diabetes = 1
#   12  lower-case code with spaces " i480"              kom_af = 1
check_kom_rules <- function(con, date_type) {
  par_sv <- par_columns(
    lopnr = c(1, 2, 3, 4, 5, 6, 7, 9, 12),
    indatuma = c(
      "20140101", "20150220", "20150301", "20150302", "19920101",
      "20100101", "20150225", "19950101", "20100101"
    ),
    hdia = c("I219", "I214", "E119", "E119", "427D", "I251", "I251", "N180", " i480"),
    dia1 = c(NA, NA, "J449", NA, "294B", NA, NA, NA, NA)
  )
  par_sv$UTDATUMA <- c(
    "20140105", "20150301", "20150305", "20150306", "19920110",
    "20100105", "20150301", "19950105", "20100105"
  )
  # Inpatient operations in numbered lower-case columns, as in the 2024
  # delivery; outpatient operations in one space-separated OP column.
  par_sv$op1 <- c(NA, NA, NA, NA, NA, "FNG02", "FNG02", "V9200", NA)
  par_sv$op2 <- c(NA, NA, NA, NA, NA, "3065", NA, NA, NA)
  par_ov <- par_columns(
    lopnr = c(8, 11),
    indatuma = c("20140101", "20150301"),
    hdia = c("Z491", "I10"),
    dia1 = c(NA, "E119")
  )
  par_ov$OP <- NA_character_
  register_test_par_views(con, par_sv, par_ov)

  index_dates <- rep("20150301", 12)
  if (date_type == "integer") index_dates <- as.integer(index_dates)
  cohort <- dplyr::copy_to(
    con, data.frame(LopNr = 1:12, Datum = index_dates),
    paste0("kom_cohort_", date_type), temporary = TRUE, overwrite = TRUE
  )
  result <- add_kom_flags(con, cohort, parquet_base = "unused",
                          variable_defs_path = kom_defs_path, masking_path = NA) |>
    dplyr::collect()
  result <- result[order(result$LopNr), ]

  persons_with_flag <- function(variable_name) result$LopNr[result[[variable_name]] == 1L]

  defs <- read.csv(kom_defs_path, stringsAsFactors = FALSE)
  kom_columns <- unique(defs$variable_name)
  stopifnot(
    nrow(result) == 12L,
    all(kom_columns %in% names(result)),
    all(vapply(result[kom_columns], is.integer, logical(1))),
    !anyNA(result[kom_columns]),

    # discharged_before_index: a stay that ends on the index date does not count.
    identical(persons_with_flag("kom_mi"), 1L),
    identical(persons_with_flag("kom_vascular_disease"), 1L),
    # admitted_up_to_index: admitted on the index date counts (also an
    # outpatient visit), the day after does not.
    identical(persons_with_flag("kom_diabetes"), c(3L, 11L)),
    identical(persons_with_flag("kom_copd"), 3L),
    identical(persons_with_flag("kom_hypertension"), integer(0)),
    # ICD-9 codes; codes are trimmed and upper-cased.
    identical(persons_with_flag("kom_af"), c(5L, 12L)),
    identical(persons_with_flag("kom_dementia"), 5L),
    # Operation codes, KVÅ and KOP; not from a stay ending on the index date.
    identical(persons_with_flag("kom_pci"), 6L),
    identical(persons_with_flag("kom_cabg"), 6L),
    # Dialysis from a diagnosis or an operation code.
    identical(persons_with_flag("kom_dialysis"), c(8L, 9L)),
    # Prefix match: N180 is in kom_renal_failure (N17-N19).
    identical(persons_with_flag("kom_renal_failure"), 9L),
    # Person 10 has no PAR records.
    all(unlist(result[result$LopNr == 10, kom_columns]) == 0L),
    identical(result$Datum, index_dates)
  )

  # index_stay_counts = FALSE (case-comparator set): the index stay does not
  # count for any flag, and the chronic-disease flags get new names.
  strict <- add_kom_flags(con, cohort, parquet_base = "unused",
                          variable_defs_path = kom_defs_path, masking_path = NA,
                          index_stay_counts = FALSE) |>
    dplyr::collect()
  strict <- strict[order(strict$LopNr), ]
  strict_with_flag <- function(variable_name) strict$LopNr[strict[[variable_name]] == 1L]
  stopifnot(
    !any(c("kom_copd", "kom_dementia", "kom_diabetes") %in% names(strict)),
    all(c("kom_copd_before_index", "kom_dementia_before_index", "kom_diabetes_before_index") %in% names(strict)),
    # Persons 3 and 11 had diabetes recorded only during the index stay/visit.
    identical(strict_with_flag("kom_diabetes_before_index"), integer(0)),
    identical(strict_with_flag("kom_copd_before_index"), integer(0)),
    # Flags already using discharged_before_index are unchanged.
    identical(strict_with_flag("kom_dementia_before_index"), 5L),
    identical(strict_with_flag("kom_mi"), persons_with_flag("kom_mi")),
    identical(strict_with_flag("kom_pci"), persons_with_flag("kom_pci"))
  )
}

# Every alternative of every pattern matches a code dated before index.
# This catches regex typos in the transcribed code lists; it does not check
# the lists against the old document.
check_every_code_alternative <- function(con) {
  defs <- read.csv(kom_defs_path, stringsAsFactors = FALSE)

  diag_rows <- data.frame()
  op_rows <- data.frame()
  expected <- data.frame()
  for (i in seq_len(nrow(defs))) {
    for (code in expand_code_pattern(defs$pattern[i])) {
      person <- nrow(expected) + 1L
      expected <- rbind(expected, data.frame(LopNr = person, variable_name = defs$variable_name[i]))
      if (defs$source[i] == "par_diagnosis") {
        diag_rows <- rbind(diag_rows, data.frame(LopNr = person, code = code))
      } else {
        op_rows <- rbind(op_rows, data.frame(LopNr = person, code = code))
      }
    }
  }

  par_sv <- par_columns(
    lopnr = c(diag_rows$LopNr, op_rows$LopNr),
    indatuma = "20100101",
    hdia = c(diag_rows$code, rep(NA, nrow(op_rows)))
  )
  par_sv$UTDATUMA <- "20100105"
  par_sv$op1 <- c(rep(NA, nrow(diag_rows)), op_rows$code)
  par_ov <- par_columns(
    lopnr = integer(0), indatuma = character(0), hdia = character(0), dia1 = character(0)
  )
  par_ov$OP <- character(0)
  register_test_par_views(con, par_sv, par_ov)

  cohort <- dplyr::copy_to(
    con, data.frame(LopNr = expected$LopNr, Datum = 20150301L),
    "kom_cohort_all_codes", temporary = TRUE, overwrite = TRUE
  )
  result <- add_kom_flags(con, cohort, parquet_base = "unused",
                          variable_defs_path = kom_defs_path, masking_path = NA) |>
    dplyr::collect()

  for (k in seq_len(nrow(expected))) {
    flag <- result[[expected$variable_name[k]]][result$LopNr == expected$LopNr[k]]
    if (!identical(flag, 1L)) {
      stop("Code for ", expected$variable_name[k], " (person ", expected$LopNr[k], ") did not match")
    }
  }
}

check_definition_validation <- function(con) {
  bad_defs <- read.csv(kom_defs_path, stringsAsFactors = FALSE)
  bad_defs$source[1] <- "lmr"
  bad_path <- tempfile(fileext = ".csv")
  on.exit(unlink(bad_path), add = TRUE)
  write.csv(bad_defs, bad_path, row.names = FALSE)

  cohort <- dplyr::copy_to(con, data.frame(LopNr = 1L, Datum = 20150301L),
                           "kom_cohort_validation", temporary = TRUE, overwrite = TRUE)
  error <- tryCatch(
    add_kom_flags(con, cohort, parquet_base = "unused", variable_defs_path = bad_path),
    error = function(e) conditionMessage(e)
  )
  stopifnot(is.character(error), grepl("source must be", error))
}

con <- get_duckdb_con()
for (date_type in c("text", "integer")) {
  check_kom_rules(con, date_type)
}
check_every_code_alternative(con)
check_definition_validation(con)
disconnect_duckdb(con)
message("Synthetic kom flag checks passed")
