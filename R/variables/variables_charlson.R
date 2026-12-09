# Charlson flags and scores using the Swedish register-adapted code lists.
#
# Source of the code lists, weights and hierarchy rules
# (resources/variable_definitions_charlson.csv): Ludvigsson JF, Appelros P,
# Askling J, et al. Adaptation of the Charlson Comorbidity Index for
# register-based research in Sweden. Clin Epidemiol. 2021;13:21-41.
# doi:10.2147/CLEP.S282475 (a corrigendum has been published). The lists are
# transcribed from the authors' reference scripts, version 4:
# https://github.com/bjoroeKI/Charlson-comorbidity-index-revisited
# That repository declares no licence, so its script is not copied. Any
# difference between the CSV and the source is an error.
# Requires register_par_diag_long() from variables_par.R.
#
# Masking: a condition whose ICD-9 and ICD-10 codes are all truncated or
# blanked in the delivery (status "unavailable" in variable_availability(),
# from the rules named by code_masking in registry_manifest.yaml) cannot be
# identified. Its CCI_<condition> column (and CCI_any_<condition>, if there
# is one) is NA, because 0 would say that nobody has the condition. In v4
# this is CCI_hemiplegia. The condition counts as 0 in the hierarchy and in
# CCI_unweighted and CCI_weighted, so the scores are never NA because of
# masking (they are the index without that condition). masking_path = NA
# turns this off.

library(dplyr)
library(DBI)
library(here)

if (!exists("register_par_diag_long", mode = "function")) {
    source(here::here("R/variables/variables_par.R"))
}
if (!exists("definition_availability", mode = "function")) {
    source(here::here("R/ingest/check_code_masking.R"))
}

add_charlson_index <- function(con, cohort_tbl,
                               variable_defs_path = here::here("resources/variable_definitions_charlson.csv"),
                               date_col = "Datum", id_col = "LopNr",
                               parquet_base, n_sample = NULL,
                               masking_path = active_masking_path()) {
    defs <- read.csv(variable_defs_path, stringsAsFactors = FALSE, na.strings = "")
    required_columns <- c(
        "variable_name", "icd7_pattern", "icd8_pattern", "icd9_pattern",
        "icd10_pattern", "score_weight"
    )
    if (!all(required_columns %in% names(defs))) {
        stop("Charlson definitions are missing required columns")
    }
    if (anyDuplicated(defs$variable_name) ||
        any(!grepl("^[a-z][a-z0-9_]*$", defs$variable_name))) {
        stop("Charlson variable_name values must be unique snake_case identifiers")
    }
    if (anyNA(defs$score_weight) || any(defs$score_weight < 0)) {
        stop("Charlson score weights must be non-negative numbers")
    }

    availability <- definition_availability("charlson", variable_defs_path, masking_path)
    unavailable_conditions <- sub(
        "^CCI_", "", availability$variable[availability$status == "unavailable"]
    )

    if (!DBI::dbExistsTable(con, "par_diag_long")) {
        register_par_diag_long(con, parquet_base)
    }

    if (!is.null(n_sample)) {
        cohort_tbl <- cohort_tbl |> head(n_sample)
    }

    cohort_keys <- cohort_tbl |>
        select(all_of(c(id_col, date_col))) |>
        distinct()

    DBI::dbExecute(con, sprintf(
        "CREATE OR REPLACE TEMP TABLE charlson_diagnoses AS
     SELECT
       c.%s,
       c.%s,
       TRY_CAST(p.UTDATUMA AS INTEGER) AS diagnosis_date,
       upper(trim(p.diag_code)) AS diag_code
     FROM (%s) c
     LEFT JOIN par_diag_long p
       ON c.%s = p.LopNr
      AND TRY_CAST(p.UTDATUMA AS INTEGER) < TRY_CAST(c.%s AS INTEGER)",
        id_col, date_col,
        dbplyr::sql_render(cohort_keys),
        id_col, date_col
    ))

    version_windows <- list(
        icd7_pattern = "dx.diagnosis_date < 19690000",
        icd8_pattern = paste(
            "dx.diagnosis_date >= 19690000",
            "dx.diagnosis_date < 19870000",
            sep = " AND "
        ),
        icd9_pattern = paste(
            "dx.diagnosis_date >= 19870000",
            "dx.diagnosis_date < 19980000",
            sep = " AND "
        ),
        icd10_pattern = "dx.diagnosis_date >= 19970000"
    )

    raw_flag_expressions <- vapply(seq_len(nrow(defs)), function(i) {
        version_matches <- character()
        for (version_column in names(version_windows)) {
            pattern <- defs[[version_column]][i]
            if (!is.na(pattern) && nzchar(pattern)) {
                pattern <- gsub("'", "''", pattern, fixed = TRUE)
                version_matches <- c(version_matches, sprintf(
                    "(%s AND regexp_matches(dx.diag_code, '^(%s)'))",
                    version_windows[[version_column]], pattern
                ))
            }
        }
        if (length(version_matches) == 0L) {
            stop("No ICD patterns supplied for Charlson variable: ", defs$variable_name[i])
        }

        sprintf(
            "MAX(CASE WHEN %s THEN 1 ELSE 0 END) AS CCI_raw_%s",
            paste(version_matches, collapse = " OR "),
            defs$variable_name[i]
        )
    }, character(1))

    DBI::dbExecute(con, sprintf(
        "CREATE OR REPLACE TEMP TABLE charlson_raw_flags AS
     SELECT %s, %s, %s
     FROM charlson_diagnoses dx
     GROUP BY %s, %s",
        id_col, date_col,
        paste(raw_flag_expressions, collapse = ",\n"),
        id_col, date_col
    ))

    raw_names <- paste0("CCI_raw_", defs$variable_name)
    flag_names <- paste0("CCI_", defs$variable_name)
    rename_map <- stats::setNames(raw_names, flag_names)

    # Flags before the hierarchy below: 1 if the person has a code for the
    # condition, whatever else they have. Kept in the output but not used in
    # the scores. CCI_any_severe_liver_disease is severe-liver codes only,
    # without the mild + liver_special rule.
    any_flag_names <- c(
        "CCI_any_mild_liver_disease",
        "CCI_any_severe_liver_disease",
        "CCI_any_diabetes_without_chronic_complication",
        "CCI_any_malignancy"
    )

    # Conditions that cannot be identified in this delivery count as 0 in
    # the hierarchy and the scores; their columns are set to NA further down.
    flags <- dplyr::tbl(con, "charlson_raw_flags")
    for (condition in unavailable_conditions) {
        flags <- flags |>
            mutate(!!paste0("CCI_raw_", condition) := 0L)
    }

    flags <- flags |>
        mutate(
            CCI_any_mild_liver_disease = CCI_raw_mild_liver_disease,
            CCI_any_severe_liver_disease = CCI_raw_severe_liver_disease,
            CCI_any_diabetes_without_chronic_complication =
                CCI_raw_diabetes_without_chronic_complication,
            CCI_any_malignancy = CCI_raw_malignancy
        ) |>
        rename(!!!rename_map) |>
        mutate(
            CCI_severe_liver_disease = if_else(
                CCI_severe_liver_disease == 1L |
                    (CCI_mild_liver_disease == 1L & CCI_liver_special == 1L),
                1L, 0L
            )
        ) |>
        mutate(
            CCI_mild_liver_disease = if_else(
                CCI_severe_liver_disease == 1L, 0L, CCI_mild_liver_disease
            ),
            CCI_diabetes_without_chronic_complication = if_else(
                CCI_diabetes_with_chronic_complication == 1L,
                0L, CCI_diabetes_without_chronic_complication
            ),
            CCI_malignancy = if_else(
                CCI_metastatic_solid_tumor == 1L, 0L, CCI_malignancy
            )
        )

    score_variables <- setdiff(flag_names, "CCI_liver_special")
    weighted_variables <- defs[defs$variable_name != "liver_special", ]
    unweighted_sql <- paste(score_variables, collapse = " + ")
    weighted_sql <- paste(
        sprintf(
            "%s * CCI_%s", weighted_variables$score_weight,
            weighted_variables$variable_name
        ),
        collapse = " + "
    )

    flags <- flags |>
        mutate(
            CCI_unweighted = !!dbplyr::sql(unweighted_sql),
            CCI_weighted = !!dbplyr::sql(weighted_sql)
        )

    # NA, not 0, for conditions whose codes are all masked.
    for (condition in unavailable_conditions) {
        for (column in intersect(
            paste0(c("CCI_", "CCI_any_"), condition),
            c(score_variables, any_flag_names)
        )) {
            flags <- flags |>
                mutate(!!column := NA_integer_)
        }
    }

    flags <- flags |>
        select(
            all_of(c(id_col, date_col, score_variables)),
            CCI_unweighted, CCI_weighted,
            all_of(any_flag_names)
        )

    cohort_tbl |>
        left_join(flags, by = c(id_col, date_col))
}
