# variables_rikshia.R
#
# Variables derived from raw RIKSHIA fields.
#
# Main entry point:
#   add_index_ami_flags(cohort_tbl)
#
# RIKSHIA holds every coronary care registration, not only myocardial
# infarctions. These flags mark whether the registration itself is an AMI,
# using the raw discharge diagnoses DIAG1-DIAG31 (ICD codes as delivered;
# DIAG1 is taken to be the main diagnosis). The UCR-derived d_AMI is not used.
#
#   IndexAMI_main   1 if DIAG1 is I21/I22 (ICD-9 410)
#   IndexAMI_any    1 if any of DIAG1-DIAG31 is I21/I22 (ICD-9 410)
#   IndexAMI_first  1 for the person's first registration with
#                   IndexAMI_any = 1 (all records of that admission date).
#                   Earlier AMIs outside RIKSHIA (PAR) are not considered;
#                   see kom_mi and CCI_myocardial_infarction.
#
# Requires columns LopNr, Datum (integer YYYYMMDD) and DIAG1-DIAG31.

library(dplyr)
library(dbplyr)

INDEX_AMI_PATTERN <- "I21|I22|410"

add_index_ami_flags <- function(cohort_tbl, id_col = "LopNr", date_col = "Datum") {
  all_diagnoses <- sprintf(
    "upper(concat_ws(' ', %s))",
    paste0("CAST(DIAG", 1:31, " AS VARCHAR)", collapse = ", ")
  )
  main_sql <- sprintf(
    "CASE WHEN regexp_matches(upper(coalesce(CAST(DIAG1 AS VARCHAR), '')), '^(%s)') THEN 1 ELSE 0 END",
    INDEX_AMI_PATTERN
  )
  any_sql <- sprintf(
    "CASE WHEN regexp_matches(%s, '(^| )(%s)') THEN 1 ELSE 0 END",
    all_diagnoses, INDEX_AMI_PATTERN
  )

  cohort_tbl |>
    mutate(
      IndexAMI_main = !!dbplyr::sql(main_sql),
      IndexAMI_any = !!dbplyr::sql(any_sql)
    ) |>
    group_by(across(all_of(id_col))) |>
    mutate(first_ami_date = min(if_else(IndexAMI_any == 1L, .data[[date_col]], NA), na.rm = TRUE)) |>
    ungroup() |>
    mutate(
      IndexAMI_first = if_else(
        IndexAMI_any == 1L & .data[[date_col]] == first_ami_date, 1L, 0L, missing = 0L
      )
    ) |>
    select(-first_ami_date)
}

# First creatinine of the registration and eGFR (CKD-EPI 2021: Inker LA et al.,
# N Engl J Med 2021;385:1737-49, doi:10.1056/NEJMoa2102953).
#
# D_S_CREATININ and D_CREATDATE are UCR's copies of the first creatinine
# sample from its laboratory table (MC_IC_LAB), not derivations: on the v4
# data the dated samples are almost all from the day of admission or the
# emergency visit before it, and undated values have the same median as
# dated ones in every year (docs/development_decisions.md, 2026-11-16).
# Creatinine is recorded from 2003; about half of the values have no date.
#
#   Creatinine_first  µmol/L; NA if missing or not positive
#   Creatinine_day    days from the admission date to the sample (negative:
#                     before admission, usually the emergency visit); NA
#                     when the sample has no date
#   eGFR_first        mL/min/1.73 m², CKD-EPI 2021 equation without race:
#                     142 × min(Scr/κ, 1)^α × max(Scr/κ, 1)^-1.200 ×
#                     0.9938^age × 1.012 [female], Scr in mg/dL
#                     (µmol/L ÷ 88.4), κ 0.7 (F) / 0.9 (M), α -0.241 (F) /
#                     -0.302 (M). Age is the index year minus the birth year
#                     and sex is SCB's Kon (1 man, 2 woman), both from
#                     tj_lev_grunduppg (view "grunduppg").
#
# Requires LopNr, Datum (integer YYYYMMDD), D_S_CREATININ and D_CREATDATE.
add_creatinine_egfr <- function(con, cohort_tbl) {
  person <- dplyr::tbl(con, "grunduppg") |>
    dplyr::select(LopNr, egfr_birth_year = FoddAr, egfr_sex = Kon)
  cohort_tbl |>
    dplyr::left_join(person, by = "LopNr") |>
    dplyr::mutate(
      Creatinine_first = sql("CASE WHEN TRY_CAST(D_S_CREATININ AS DOUBLE) > 0 THEN TRY_CAST(D_S_CREATININ AS DOUBLE) END"),
      Creatinine_day = sql("DATEDIFF('day', try_strptime(CAST(Datum AS VARCHAR), '%Y%m%d')::DATE, TRY_CAST(D_CREATDATE AS DATE))"),
      egfr_age = sql("TRY_CAST(LEFT(CAST(Datum AS VARCHAR), 4) AS INTEGER) - TRY_CAST(egfr_birth_year AS INTEGER)"),
      egfr_female = sql("CASE TRY_CAST(egfr_sex AS INTEGER) WHEN 2 THEN 1 WHEN 1 THEN 0 END")
    ) |>
    dplyr::mutate(
      eGFR_first = sql("CASE WHEN Creatinine_first IS NOT NULL AND egfr_age IS NOT NULL AND egfr_female IS NOT NULL THEN
        142
        * POWER(LEAST(Creatinine_first / 88.4 / CASE WHEN egfr_female = 1 THEN 0.7 ELSE 0.9 END, 1.0),
                CASE WHEN egfr_female = 1 THEN -0.241 ELSE -0.302 END)
        * POWER(GREATEST(Creatinine_first / 88.4 / CASE WHEN egfr_female = 1 THEN 0.7 ELSE 0.9 END, 1.0), -1.200)
        * POWER(0.9938, egfr_age)
        * CASE WHEN egfr_female = 1 THEN 1.012 ELSE 1.0 END
      END")
    ) |>
    dplyr::select(-egfr_birth_year, -egfr_sex, -egfr_age, -egfr_female)
}
