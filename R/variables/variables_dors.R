# variables_dors.R
#
# Death variables derived from Dödsorsaksregistret (DORS).

library(dplyr)
library(DBI)
library(here)

source(here::here("R/utils/db_connect.R"))

# Add the earliest all-cause and cardiovascular death dates on or after the
# index date to a cohort.
# Cardiovascular death is defined as ULORSAK beginning with ICD-10 chapter I.
#
# Incomplete DORS dates: when only the month is known (day 00) the date is set
# to the 15th; when only the year is known (month and day 0000) to 1 July.
# If that midpoint falls on or before the index date but the possible interval
# (the month or year) extends past it, the death is placed on the day after
# the index date, so that a death in the index month is not lost; if the
# interval ends on the index date the death is placed on the index date.
# DeathBeforeIndex = 1 when DORS has a death dated before the index date
# (possible after a reused or changed personnummer or a wrong index date);
# such a row is followed as if alive, so studies may want to exclude it.
# DeathDate_imputed = 1 when the date used came from an incomplete DODSDAT.
# A death on the index date counts (DODSDAT >= Datum); its follow-up time is
# 0 days. Models on a log-time scale need an offset, chosen per study.
add_dors_death_dates <- function(con, cohort_tbl, parquet_base,
                                 date_col = "Datum", id_col = "LopNr") {
    if (!DBI::dbExistsTable(con, "dors")) {
        dors_path <- registry_table_path(parquet_base, "dors", "main")
        register_parquet(con, "dors", dors_path)
    }

    cohort_keys_sql <- dbplyr::sql_render(
        cohort_tbl |>
            select(all_of(c(id_col, date_col))) |>
            distinct()
    )

    DBI::dbExecute(con, sprintf(
        "CREATE OR REPLACE TEMP TABLE dors_death_dates AS
         WITH dors_raw AS (
           SELECT LopNr, ULORSAK, CAST(TRY_CAST(DODSDAT AS INTEGER) AS VARCHAR) AS raw_date
           FROM dors
         ),
         dors_dates AS (
           SELECT
             LopNr,
             ULORSAK,
             substr(raw_date, 5, 4) = '0000' OR substr(raw_date, 7, 2) = '00' AS imputed,
             CAST(CASE
               WHEN substr(raw_date, 5, 4) = '0000' THEN substr(raw_date, 1, 4) || '0701'
               WHEN substr(raw_date, 7, 2) = '00'   THEN substr(raw_date, 1, 6) || '15'
               ELSE raw_date
             END AS INTEGER) AS midpoint_date,
             CAST(CASE
               WHEN substr(raw_date, 5, 4) = '0000' THEN substr(raw_date, 1, 4) || '1231'
               WHEN substr(raw_date, 7, 2) = '00'
                 THEN strftime(last_day(strptime(substr(raw_date, 1, 6) || '01', '%%Y%%m%%d')), '%%Y%%m%%d')
               ELSE raw_date
             END AS INTEGER) AS interval_end
           FROM dors_raw
           WHERE length(raw_date) = 8
         ),
         keys AS (
           SELECT %s AS key_id, %s AS key_date, TRY_CAST(%s AS INTEGER) AS index_int
           FROM (%s) c
         ),
         candidates AS (
           SELECT
             k.key_id, k.key_date, k.index_int, d.ULORSAK, d.imputed,
             CASE
               WHEN d.imputed AND d.midpoint_date <= k.index_int AND d.interval_end > k.index_int
                 THEN CAST(strftime(strptime(CAST(k.index_int AS VARCHAR), '%%Y%%m%%d')::DATE + 1, '%%Y%%m%%d') AS INTEGER)
               -- The month or year ends on the index date: the person was
               -- alive at index, so the death is on the index date.
               WHEN d.imputed AND d.midpoint_date <= k.index_int AND d.interval_end = k.index_int
                 THEN k.index_int
               ELSE d.midpoint_date
             END AS death_date
           FROM keys k
           LEFT JOIN dors_dates d ON k.key_id = d.LopNr
         ),
         first_deaths AS (
           SELECT
             key_id, key_date,
             MIN(CASE WHEN death_date >= index_int THEN death_date END) AS DeathDate,
             MIN(CASE WHEN death_date >= index_int AND regexp_matches(upper(trim(ULORSAK)), '^I')
                      THEN death_date END) AS CVDeathDate,
             MAX(CASE WHEN death_date < index_int THEN 1 ELSE 0 END) AS DeathBeforeIndex
           FROM candidates
           GROUP BY key_id, key_date
         )
         SELECT
           f.key_id AS %s,
           f.key_date AS %s,
           f.DeathDate,
           f.CVDeathDate,
           f.DeathBeforeIndex,
           CASE WHEN EXISTS (
             SELECT 1 FROM candidates c
             WHERE c.key_id = f.key_id AND c.key_date = f.key_date
               AND c.death_date = f.DeathDate AND c.imputed
           ) THEN 1 ELSE 0 END AS DeathDate_imputed
         FROM first_deaths f",
        id_col, date_col, date_col,
        cohort_keys_sql,
        id_col, date_col
    ))

    cohort_tbl |>
        left_join(
            dplyr::tbl(con, "dors_death_dates"),
            by = c(id_col, date_col)
        )
}
