# variables_rtb.R
#
# Background variables from SCB's total population register (RTB). RTB is
# the population registered on 31 December of each year, so the year before
# the index date is the last snapshot before index; the index year's file
# describes the person after the event and leaves out everyone who died that
# year. Rules and reasons: docs/scb_background_variables_plan.md,
# docs/development_decisions.md.

library(dplyr)
library(DBI)
library(here)

source(here::here("R/utils/db_connect.R"))

# Civil status in four groups from RTB's Civil, which has digit codes to 1997
# and letter codes from 1998:
#   1 married or registered partner  digits 0, 2, 3, 7; letters G, RP
#   2 unmarried                      digit 1, and 8, 9 (children under 18);
#                                    letters OG
#   3 divorced                       digit 4; letters S, SP
#   4 widowed                        digit 5; letters Ä, EP
# Anything else (blank, 6) is NA.
civil_status_sql <- function(column = "Civil") {
  sprintf("CASE upper(trim(CAST(%s AS VARCHAR)))
      WHEN '0' THEN 1 WHEN '2' THEN 1 WHEN '3' THEN 1 WHEN '7' THEN 1
      WHEN 'G' THEN 1 WHEN 'RP' THEN 1
      WHEN '1' THEN 2 WHEN '8' THEN 2 WHEN '9' THEN 2 WHEN 'OG' THEN 2
      WHEN '4' THEN 3 WHEN 'S' THEN 3 WHEN 'SP' THEN 3
      WHEN '5' THEN 4 WHEN 'Ä' THEN 4 WHEN 'EP' THEN 4
    END", column)
}

# RTB values in the year before the index date, added to a cohort with one
# value per person and index date. Expects the view "rtb" (register_rtb()).
#
#   RTB_year   the year before index, capped at the latest RTB year in the
#              data; NA when it is before the first RTB year
#   Civil_cat  civil status in four groups (civil_status_sql())
#
# keep_raw = TRUE also returns RTB's Civil, Forsamling and Kommun.
add_rtb_baseline <- function(con, cohort_tbl, keep_raw = FALSE,
                             date_col = "Datum", id_col = "LopNr") {
  raw_sql <- if (keep_raw) ", r.Civil, r.Forsamling, r.Kommun" else ""
  keys_sql <- dbplyr::sql_render(cohort_tbl |> select(all_of(c(id_col, date_col))) |> distinct())
  DBI::dbExecute(con, sprintf("
    CREATE OR REPLACE TEMP TABLE rtb_baseline_by_key AS
    WITH years AS (SELECT MIN(Year) AS first_year, MAX(Year) AS last_year FROM rtb),
    keys AS (
      SELECT k.%1$s AS key_id, k.%2$s AS key_date,
             CASE
               WHEN TRY_CAST(LEFT(CAST(k.%2$s AS VARCHAR), 4) AS INTEGER) - 1 < y.first_year THEN NULL
               ELSE LEAST(TRY_CAST(LEFT(CAST(k.%2$s AS VARCHAR), 4) AS INTEGER) - 1, y.last_year)
             END AS RTB_year
      FROM (%3$s) k, years y
    )
    SELECT k.key_id AS %1$s, k.key_date AS %2$s, k.RTB_year%4$s,
           %5$s AS Civil_cat
    FROM keys k
    LEFT JOIN rtb r ON r.LopNr = k.key_id AND r.Year = k.RTB_year
  ", id_col, date_col, keys_sql, raw_sql, civil_status_sql("r.Civil")))

  cohort_tbl |>
    left_join(dplyr::tbl(con, "rtb_baseline_by_key"), by = c(id_col, date_col))
}
