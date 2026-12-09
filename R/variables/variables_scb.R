# variables_scb.R
#
# Background variables from SCB's LISA files. Each value is taken from the
# year before the index date: LISA describes a whole calendar year, so the
# index year would describe the person after the event. Rules and reasons:
# docs/scb_background_variables_plan.md, docs/development_decisions.md.

library(dplyr)
library(DBI)
library(here)

source(here::here("R/utils/db_connect.R"))

# Education level from LISA, added to a cohort with one value per person and
# index date. Expects the view "lisa" (register_lisa()).
#
# The level is Sun2000niva_old up to LISA 2018 and Sun2020Niva_Old from 2019,
# which use the same seven levels. It is taken from the latest LISA year up
# to the year before the index date that has a known level, so a year without
# one, or an index date after the last LISA year, uses an earlier year;
# education seldom changes in adults. "*" (not known) counts as missing.
#
#   Education_level  1 compulsory < 9 years, 2 compulsory 9 years,
#                    3 upper secondary <= 2 years, 4 upper secondary 3 years,
#                    5 post-secondary < 3 years, 6 post-secondary >= 3 years,
#                    7 doctoral; NA if not known
#   Education_3cat   1 compulsory (levels 1-2), 2 upper secondary (3-4),
#                    3 post-secondary (5-7); NA if not known
#   Education_year   the LISA year the level comes from
add_education <- function(con, cohort_tbl, date_col = "Datum", id_col = "LopNr") {
  level_columns <- intersect(c("Sun2020Niva_Old", "Sun2000niva_old"), DBI::dbListFields(con, "lisa"))
  if (length(level_columns) == 0) {
    stop("LISA has neither Sun2000niva_old nor Sun2020Niva_Old")
  }
  level_sql <- sprintf(
    "TRY_CAST(trim(COALESCE(%s)) AS INTEGER)",
    paste(sprintf("CAST(%s AS VARCHAR)", level_columns), collapse = ", ")
  )

  keys_sql <- dbplyr::sql_render(cohort_tbl |> select(all_of(c(id_col, date_col))) |> distinct())
  DBI::dbExecute(con, sprintf("
    CREATE OR REPLACE TEMP TABLE education_by_key AS
    WITH keys AS (
      SELECT %1$s AS key_id, %2$s AS key_date,
             TRY_CAST(LEFT(CAST(%2$s AS VARCHAR), 4) AS INTEGER) - 1 AS year_before_index
      FROM (%3$s) k
    ),
    levels AS (
      SELECT LopNr, Year, %4$s AS level FROM lisa
    )
    SELECT k.key_id AS %1$s, k.key_date AS %2$s,
           arg_max(l.level, l.Year) AS Education_level,
           MAX(l.Year) AS Education_year
    FROM keys k
    LEFT JOIN levels l
      ON l.LopNr = k.key_id
     AND l.level BETWEEN 1 AND 7
     AND l.Year <= k.year_before_index
    GROUP BY k.key_id, k.key_date
  ", id_col, date_col, keys_sql, level_sql))

  cohort_tbl |>
    left_join(dplyr::tbl(con, "education_by_key"), by = c(id_col, date_col)) |>
    mutate(Education_3cat = case_when(
      Education_level <= 2L ~ 1L,
      Education_level <= 4L ~ 2L,
      Education_level <= 7L ~ 3L,
      TRUE ~ NA_integer_
    ))
}

# Disposable income from LISA in the year before the index date, added to a
# cohort with one value per person and index date. Expects the view "lisa"
# (register_lisa()).
#
# Income for a year is final only after the year has ended, so the year
# before index is the last complete year at index. LISA_year is that year,
# capped at the latest LISA year in the data, and NA when it is before the
# first LISA year.
#
# SCB changed the definition of disposable income in 2004 and added new
# columns. The individual and family measures take the new column where it
# exists and the old one before (in 2004, when both exist, the new one is
# about 1-2 % lower):
#   DispInk_harm     individual: DispInk04 (from 2004), else DispInk
#   DispInkFam_harm  family: DispInkFam04 (from 2004), else DispInkFam
#   DispInkKE_harm   family income per consumption unit (adjusted for
#                    household size): DispInkKE, delivered for every year
#                    from 1998 on one scale; NA before 1998. DispInkKE04
#                    (from 2005) uses other consumption-unit weights and is
#                    about a quarter higher, so it is not mixed in.
# Values are as delivered (SCB's units); negative values (deficits) are kept.
# No categories: cut-offs depend on the study population, so studies make
# their own.
#
# keep_raw = TRUE also returns every raw DispInk* column of LISA_year.
add_lisa_income <- function(con, cohort_tbl, keep_raw = FALSE,
                            date_col = "Datum", id_col = "LopNr") {
  lisa_columns <- DBI::dbListFields(con, "lisa")
  harmonised_sql <- function(...) {
    present <- intersect(c(...), lisa_columns)
    if (length(present) == 0) return("CAST(NULL AS DOUBLE)")
    sprintf("COALESCE(%s)", paste(sprintf("TRY_CAST(l.%s AS DOUBLE)", present), collapse = ", "))
  }
  raw_columns <- if (keep_raw) grep("^DispInk", lisa_columns, value = TRUE) else character(0)
  raw_sql <- if (length(raw_columns) > 0) paste0(", ", paste(sprintf("l.%s", raw_columns), collapse = ", ")) else ""

  keys_sql <- dbplyr::sql_render(cohort_tbl |> select(all_of(c(id_col, date_col))) |> distinct())
  DBI::dbExecute(con, sprintf("
    CREATE OR REPLACE TEMP TABLE lisa_income_by_key AS
    WITH years AS (SELECT MIN(Year) AS first_year, MAX(Year) AS last_year FROM lisa),
    keys AS (
      SELECT k.%1$s AS key_id, k.%2$s AS key_date,
             CASE
               WHEN TRY_CAST(LEFT(CAST(k.%2$s AS VARCHAR), 4) AS INTEGER) - 1 < y.first_year THEN NULL
               ELSE LEAST(TRY_CAST(LEFT(CAST(k.%2$s AS VARCHAR), 4) AS INTEGER) - 1, y.last_year)
             END AS LISA_year
      FROM (%3$s) k, years y
    )
    SELECT k.key_id AS %1$s, k.key_date AS %2$s, k.LISA_year,
           %4$s AS DispInk_harm,
           %5$s AS DispInkFam_harm,
           %6$s AS DispInkKE_harm%7$s
    FROM keys k
    LEFT JOIN lisa l ON l.LopNr = k.key_id AND l.Year = k.LISA_year
  ", id_col, date_col, keys_sql,
     harmonised_sql("DispInk04", "DispInk"),
     harmonised_sql("DispInkFam04", "DispInkFam"),
     harmonised_sql("DispInkKE"),
     raw_sql))

  cohort_tbl |>
    left_join(dplyr::tbl(con, "lisa_income_by_key"), by = c(id_col, date_col))
}

# Country of birth from SCB's background table (tj_lev_grunduppg, one row per
# person), added to a cohort by person. Expects the view "grunduppg"
# (register_grunduppg()). The values do not depend on the index date.
#
#   Born_abroad   1 if UtlSvBakg = 11 (born abroad), 0 if born in Sweden
#                 (12, 21, 22: by the parents' country of birth), NA if blank
#   Birth_region  from FodelselandGrp:
#                   1 Sweden
#                   2 Nordic countries except Sweden
#                   3 rest of Europe (EU and non-EU, which SCB separates by
#                     today's membership, and the former Soviet Union)
#                   4 outside Europe (Africa, Asia, the Americas, Oceania)
#                 NA for Okänt (unknown), Statslös (stateless) and blank
#   Birth_country_group  SCB's own groups, in the order 1 Sweden, 2 Nordic
#                 countries except Sweden, 3 EU except Nordic, 4 Europe
#                 except EU and Nordic, 5 former Soviet Union, 6 Africa,
#                 7 Asia, 8 North America, 9 South America, 10 Oceania,
#                 11 stateless; NA for Okänt and blank
# The codes are integers; label_categories() (R/utils/category_labels.R)
# turns them into factors with these labels.
add_birth_region <- function(con, cohort_tbl, id_col = "LopNr") {
  DBI::dbExecute(con, "
    CREATE OR REPLACE TEMP TABLE birth_region_by_person AS
    SELECT LopNr,
           CASE trim(CAST(UtlSvBakg AS VARCHAR))
             WHEN '11' THEN 1 WHEN '12' THEN 0 WHEN '21' THEN 0 WHEN '22' THEN 0
           END AS Born_abroad,
           CASE trim(CAST(FodelselandGrp AS VARCHAR))
             WHEN 'Sverige' THEN 1
             WHEN 'Norden utom Sverige' THEN 2
             WHEN 'EU utom Norden' THEN 3
             WHEN 'Europa utom EU och Norden' THEN 3
             WHEN 'Sovjetunionen' THEN 3
             WHEN 'Afrika' THEN 4
             WHEN 'Asien' THEN 4
             WHEN 'Nordamerika' THEN 4
             WHEN 'Sydamerika' THEN 4
             WHEN 'Oceanien' THEN 4
           END AS Birth_region,
           CASE trim(CAST(FodelselandGrp AS VARCHAR))
             WHEN 'Sverige' THEN 1
             WHEN 'Norden utom Sverige' THEN 2
             WHEN 'EU utom Norden' THEN 3
             WHEN 'Europa utom EU och Norden' THEN 4
             WHEN 'Sovjetunionen' THEN 5
             WHEN 'Afrika' THEN 6
             WHEN 'Asien' THEN 7
             WHEN 'Nordamerika' THEN 8
             WHEN 'Sydamerika' THEN 9
             WHEN 'Oceanien' THEN 10
             WHEN 'Statslös' THEN 11
           END AS Birth_country_group
    FROM grunduppg
  ")
  cohort_tbl |>
    left_join(dplyr::tbl(con, "birth_region_by_person") |> dplyr::rename(!!id_col := LopNr), by = id_col)
}
