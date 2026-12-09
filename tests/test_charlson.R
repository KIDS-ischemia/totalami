source("R/variables/variables_charlson.R")

charlson_defs_path <- "resources/variable_definitions_charlson.csv"

# Mid-era diagnosis dates, well inside each ICD version's window in
# add_charlson_index(). Era boundaries are tested separately below.
mid_era_dates <- c(
    icd7_pattern = "19650101",
    icd8_pattern = "19750101",
    icd9_pattern = "19920101",
    icd10_pattern = "20100101"
)

# Turn one regex alternative from the definitions file into a literal code
# that the alternative matches, e.g. "C4[01]" -> "C40", "19[02-7]" -> "190".
example_code <- function(pattern_alternative) {
    gsub("\\[(.)[^]]*\\]", "\\1", pattern_alternative)
}

run_charlson <- function(con, par_rows, cohort_rows, date_type) {
    if (DBI::dbExistsTable(con, "par_diag_long")) {
        DBI::dbRemoveTable(con, "par_diag_long")
    }
    DBI::dbWriteTable(con, "par_diag_long", par_rows)

    if (date_type == "integer") cohort_rows$Datum <- as.integer(cohort_rows$Datum)
    cohort <- dplyr::copy_to(
        con, cohort_rows,
        paste0("cohort_", date_type, "_", sample.int(1e6, 1)),
        temporary = TRUE
    )

    result <- add_charlson_index(
        con, cohort, charlson_defs_path,
        parquet_base = "unused",
        # The code lists and hierarchy are tested without masking;
        # test_variable_availability.R tests the masking.
        masking_path = NA
    ) |>
        dplyr::collect()
    result[order(result$row_id), ]
}

# Every alternative in every ICD-era column should match a code of that era
# dated inside the era. This catches regex typos and era/column mix-ups in the
# transcribed code list; it does not validate the list against the reference.
check_every_code_alternative <- function(con, date_type) {
    defs <- read.csv(charlson_defs_path, stringsAsFactors = FALSE, na.strings = "")

    par_rows <- data.frame()
    expected_flags <- data.frame()
    for (i in seq_len(nrow(defs))) {
        for (era_column in names(mid_era_dates)) {
            pattern <- defs[[era_column]][i]
            if (is.na(pattern) || !nzchar(pattern)) next
            for (alternative in strsplit(pattern, "|", fixed = TRUE)[[1]]) {
                patient_id <- nrow(expected_flags) + 1L
                par_rows <- rbind(par_rows, data.frame(
                    LopNr = patient_id,
                    UTDATUMA = mid_era_dates[[era_column]],
                    diag_code = example_code(alternative)
                ))
                expected_flags <- rbind(expected_flags, data.frame(
                    LopNr = patient_id,
                    variable_name = defs$variable_name[i],
                    era = era_column,
                    code = example_code(alternative)
                ))
            }
        }
    }

    cohort_rows <- data.frame(
        row_id = expected_flags$LopNr,
        LopNr = expected_flags$LopNr,
        Datum = "20200101"
    )
    result <- run_charlson(con, par_rows, cohort_rows, date_type)
    stopifnot(nrow(result) == nrow(cohort_rows))

    for (k in seq_len(nrow(expected_flags))) {
        variable_name <- expected_flags$variable_name[k]
        # liver_special is not output on its own; alone it gives no score.
        if (variable_name == "liver_special") {
            ok <- result$CCI_weighted[k] == 0
        } else {
            ok <- result[[paste0("CCI_", variable_name)]][k] == 1L
        }
        if (!isTRUE(ok)) {
            stop(sprintf(
                "Charlson %s did not match code '%s' in %s (%s index date)",
                variable_name, expected_flags$code[k], expected_flags$era[k], date_type
            ))
        }
    }
}

# Hand-written scenarios: era boundaries, hierarchy rules, scores, dates and
# row grain. One cohort row per scenario; the index date is 2020-01-01 unless
# stated otherwise.
check_charlson_scenarios <- function(con, date_type) {
    par_rows <- data.frame(
        LopNr = c(
            1, 2, 3, 4,          # ICD-7 / ICD-8 boundary (1969-01-01)
            5, 6,                # ICD-8 / ICD-9 boundary (1987-01-01)
            7, 8,                # ICD-9 window ends 1998-01-01
            9, 10,               # ICD-10 window starts 1997-01-01
            11, 12,              # 1997 overlap, kept as in the reference
            13, 14,              # diagnosis on vs. before the index date
            15,                  # lower case and surrounding spaces
            16, 17, 17, 18, 19,  # liver hierarchy
            20, 20,              # diabetes hierarchy
            21, 21, 22,          # malignancy hierarchy
            23, 23, 23, 23,      # several conditions, repeated diagnosis
            24, 25,              # missing and invalid diagnosis dates
            27, 27,              # same person, two index dates
            28, 28               # mild and severe liver codes
        ),
        UTDATUMA = c(
            "19681231", "19690101", "19681231", "19690101",
            "19861231", "19870101",
            "19971231", "19980101",
            "19961231", "19970101",
            "19970615", "19980101",
            "20200101", "20191231",
            "20190101",
            "20190101", "20190101", "20190101", "20190101", "20190101",
            "20190101", "20190101",
            "20190101", "20190101", "20190101",
            "20190101", "20190101", "20190101", "20190201",
            NA, "invalid",
            "20150101", "20180101",
            "20190101", "20190101"
        ),
        diag_code = c(
            "420,1", "420,1", "410,99", "410,99",
            "411", "411",
            "410A", "410A",
            "I21", "I21",
            "V560", "V560",
            "I21", "I21",
            " i21 ",
            "K703", "K703", "R18", "I850", "R18",
            "E119", "E112",
            "C50", "C78", "C50",
            "I21", "I50", "G81", "I21",
            "I21", "I21",
            "I21", "I50",
            "K703", "I850"
        )
    )

    cohort_rows <- data.frame(
        row_id = 1:31,
        LopNr = c(1:26, 23, 23, 27, 27, 28),
        Datum = c(rep("20200101", 28), "20160101", "20200101", "20200101")
    )

    result <- run_charlson(con, par_rows, cohort_rows, date_type)
    by_row <- function(variable) stats::setNames(result[[variable]], result$row_id)

    mi <- by_row("CCI_myocardial_infarction")
    chf <- by_row("CCI_congestive_heart_failure")
    renal <- by_row("CCI_renal_disease")
    mild_liver <- by_row("CCI_mild_liver_disease")
    severe_liver <- by_row("CCI_severe_liver_disease")
    diabetes_without <- by_row("CCI_diabetes_without_chronic_complication")
    diabetes_with <- by_row("CCI_diabetes_with_chronic_complication")
    malignancy <- by_row("CCI_malignancy")
    metastatic <- by_row("CCI_metastatic_solid_tumor")
    hemiplegia <- by_row("CCI_hemiplegia")
    unweighted <- by_row("CCI_unweighted")
    weighted <- by_row("CCI_weighted")
    any_mild_liver <- by_row("CCI_any_mild_liver_disease")
    any_severe_liver <- by_row("CCI_any_severe_liver_disease")
    any_diabetes_without <- by_row("CCI_any_diabetes_without_chronic_complication")
    any_malignancy <- by_row("CCI_any_malignancy")

    stopifnot(
        # Row grain: every cohort row kept, including duplicate (LopNr, Datum).
        nrow(result) == 31L,
        identical(result$row_id, 1:31),
        identical(as.character(result$Datum), cohort_rows$Datum),
        !("CCI_liver_special" %in% names(result)),

        # ICD-7 "420,1" counts only before 1969; ICD-8 "410,99" only from 1969.
        mi[["1"]] == 1L, mi[["2"]] == 0L,
        mi[["3"]] == 0L, mi[["4"]] == 1L,
        # ICD-8 "411" stops counting in 1987; ICD-9 MI is only 410 and 412.
        mi[["5"]] == 1L, mi[["6"]] == 0L,
        # ICD-9 "410A" still counts in 1997 but not from 1998.
        mi[["7"]] == 1L, mi[["8"]] == 0L,
        # ICD-10 "I21" counts from 1997 but not in 1996.
        mi[["9"]] == 0L, mi[["10"]] == 1L,
        # Overlap kept as in the reference: in 1997 an ICD-10 code is also
        # checked against ICD-9 patterns, so V560 (ICD-10 transport accident)
        # matches ICD-9 renal "V56". From 1998 it does not.
        renal[["11"]] == 1L, renal[["12"]] == 0L,

        # Only diagnoses with discharge strictly before the index date count.
        mi[["13"]] == 0L, mi[["14"]] == 1L,
        mi[["15"]] == 1L,

        # Liver: mild alone; mild + liver special -> severe; severe alone;
        # liver special alone gives nothing.
        mild_liver[["16"]] == 1L, severe_liver[["16"]] == 0L, weighted[["16"]] == 1,
        mild_liver[["17"]] == 0L, severe_liver[["17"]] == 1L, weighted[["17"]] == 3,
        mild_liver[["18"]] == 0L, severe_liver[["18"]] == 1L, weighted[["18"]] == 3,
        mild_liver[["19"]] == 0L, severe_liver[["19"]] == 0L, weighted[["19"]] == 0,

        # Diabetes with complication suppresses diabetes without.
        diabetes_without[["20"]] == 0L, diabetes_with[["20"]] == 1L,
        unweighted[["20"]] == 1, weighted[["20"]] == 2,

        # Metastatic tumour suppresses malignancy; malignancy alone scores 2.
        malignancy[["21"]] == 0L, metastatic[["21"]] == 1L, weighted[["21"]] == 6,
        malignancy[["22"]] == 1L, metastatic[["22"]] == 0L, weighted[["22"]] == 2,

        # Flags before the hierarchy keep the codes the hierarchy removes,
        # without changing the scores checked above.
        any_mild_liver[["16"]] == 1L, any_severe_liver[["16"]] == 0L,
        # Mild + ascites: severe after the hierarchy, but the severe any flag
        # counts severe-liver codes only.
        any_mild_liver[["17"]] == 1L, any_severe_liver[["17"]] == 0L,
        any_mild_liver[["18"]] == 0L, any_severe_liver[["18"]] == 1L,
        # Mild and severe liver codes: mild is 0 after the hierarchy, 1 before;
        # the score counts severe liver disease only.
        mild_liver[["31"]] == 0L, severe_liver[["31"]] == 1L, weighted[["31"]] == 3,
        any_mild_liver[["31"]] == 1L, any_severe_liver[["31"]] == 1L,
        any_mild_liver[["19"]] == 0L, any_severe_liver[["19"]] == 0L,
        any_diabetes_without[["20"]] == 1L,
        any_malignancy[["21"]] == 1L, any_malignancy[["22"]] == 1L,
        any_mild_liver[["26"]] == 0L, any_malignancy[["26"]] == 0L,

        # MI (1) + CHF (1) + hemiplegia (2); a repeated MI counts once.
        mi[["23"]] == 1L, chf[["23"]] == 1L, hemiplegia[["23"]] == 1L,
        unweighted[["23"]] == 3, weighted[["23"]] == 4,
        # Duplicate cohort rows for the same person and index date agree.
        weighted[["27"]] == 4, weighted[["28"]] == 4,

        # Missing or unparseable discharge dates are ignored, not counted.
        mi[["24"]] == 0L, mi[["25"]] == 0L,
        # No PAR rows at all: zero flags and scores, not NA.
        mi[["26"]] == 0L, unweighted[["26"]] == 0, weighted[["26"]] == 0,

        # Same person, two index dates: the 2018 CHF only precedes the later one.
        mi[["29"]] == 1L, chf[["29"]] == 0L, weighted[["29"]] == 1,
        mi[["30"]] == 1L, chf[["30"]] == 1L, weighted[["30"]] == 2
    )
}

check_charlson <- function() {
    con <- get_duckdb_con()
    on.exit(disconnect_duckdb(con), add = TRUE)

    for (date_type in c("text", "integer")) {
        check_every_code_alternative(con, date_type)
        check_charlson_scenarios(con, date_type)
    }
}

check_charlson()
message("Synthetic Charlson checks passed")
