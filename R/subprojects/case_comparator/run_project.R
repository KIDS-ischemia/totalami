# case_comparator/run_project.R
#
# Assembles the case-comparator analysis dataset from the Socialstyrelsen
# delivered matching files (tj_lev_* tables).
#
# Everything runs inside DuckDB, which reads Parquet directly, works within
# the memory limit set in get_duckdb_con() and spills to disk when needed.
# Nothing is collected into R: the dataset is written by DuckDB and only
# QC counts are read back.
#
# Pipeline:
#   1. Register parquet sources as DuckDB views
#   2. Pivot to long format: one row per person (case or comparator)
#   3. Join emigration date (tj_lev_senutv) — secondary censoring
#   4. Join death date from DORS
#   4b. Add outcome dates: subsequent AMI, stroke, HF hospitalisation, MACE, MACE + HF
#   5. Join extra baseline variables from tj_lev_grunduppg
#   5b. Join RTB baseline variables (Civil, Forsamling, Kommun) from the year before index
#   5c. Join LISA baseline variables (income, education) from the year before index
#   6. Add comorbidity (kom) flags from PAR (via variable_definitions_kom.csv)
#   6b. Add Charlson flags and scores from PAR
#   7. Add LMR medication flags (via variable_definitions_atc.csv)
#   7b. Add composite diabetes and hypertension variables (PAR + LMR)
#   8. Compute follow-up time and event indicators in DuckDB
#   8b. Choose one RIKSHIA record per case admission
#   9. Write to derived/subprojects/case_comparator/base/:
#        TAMI4_case_control_analysis_set.parquet  one row per person and matched set
#        TAMI4_case_control_rikshia.parquet       RIKSHIA columns, one row per case
#                                                 admission (join on LopNr + Datum)

library(duckdb)
library(DBI)
library(dbplyr)
library(dplyr)
library(here)
library(cli)

source(here::here("R/subprojects/helpers.R"))
source(here::here("R/utils/db_connect.R"))
source(here::here("R/variables/variables_dors.R"))
source(here::here("R/variables/variables_kom.R"))
source(here::here("R/variables/variables_charlson.R"))
source(here::here("R/variables/variables_lmr.R"))
source(here::here("R/variables/variables_dm_htn.R"))
source(here::here("R/variables/variables_outcomes.R"))
source(here::here("R/variables/variables_scb.R"))
source(here::here("R/variables/variables_rtb.R"))

run_case_comparator_project <- function(
  end_of_study = NULL,
  overwrite = FALSE,
  cfg = load_cfg()
) {
  if (is.null(end_of_study)) {
    end_of_study <- as.Date(cfg$paths$end_of_followup)
  }
  paths <- subproject_paths(cfg, "case_comparator")
  paths <- lapply(paths, function(p) normalizePath(p, winslash = "/", mustWork = FALSE))
  ensure_subproject_dirs(paths)

  cli_h2("Running subproject: case_comparator")

  # ── 1. Connect to DuckDB and register parquet sources ────────────────────
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  cli_progress_step("Registering parquet sources in DuckDB")
  register_parquet(con, "koppl", registry_table_path(cfg$paths$parquet, "totalami", "kopplkontroller"))
  register_parquet(con, "senutv", registry_table_path(cfg$paths$parquet, "totalami", "senutv"))
  register_grunduppg(con, registry_table_path(cfg$paths$parquet, "totalami", "grunduppg"))
  register_rikshia(con, registry_table_path(cfg$paths$parquet, "rikshia", "main"))
  register_rtb(con, registry_dir(cfg$paths$parquet, "rtb"))

  koppl_tbl <- tbl(con, "koppl") |>
    mutate(Datum = as.integer(Datum))
  senutv_tbl <- tbl(con, "senutv") |>
    mutate(SenUtvDatum = as.integer(SenUtvDatum))
  grunduppg_tbl <- tbl(con, "grunduppg")
  rikshia_tbl <- tbl(con, "rikshia")

  # ── 2. Pivot to long format ──────────────────────────────────────────────
  # Cases — one row per (LopNr, Datum) pair
  case_rows <- koppl_tbl |>
    mutate(MatchId = paste0(as.integer(LopNr), "_", Datum)) |>
    select(MatchId, LopNr, Datum, Sekvens, FoddAr, Kon, Lan) |>
    group_by(MatchId) |>
    filter(row_number() == 1L) |>
    ungroup() |>
    mutate(Fall = 1L, Sekvens = NA_integer_)

  # Comparators — rename LopNrKontroll → LopNr
  ctrl_rows <- koppl_tbl |>
    mutate(MatchId = paste0(as.integer(LopNr), "_", Datum)) |>
    select(MatchId, LopNr = LopNrKontroll, Datum, Sekvens, FoddAr, Kon, Lan) |>
    mutate(Fall = 0L)

  long <- union_all(case_rows, ctrl_rows)

  # ── 3. Join emigration date ──────────────────────────────────────────────
  # For each (LopNr, Datum), get the first EmigDate after Datum.
  # Integer comparison works correctly for YYYYMMDD format.
  senutv_filtered <- long |>
    select(LopNr, Datum) |>
    distinct() |>
    left_join(senutv_tbl, by = "LopNr") |>
    filter(SenUtvDatum > Datum) |>
    group_by(LopNr, Datum) |>
    summarise(EmigDate = min(SenUtvDatum, na.rm = TRUE), .groups = "drop")

  long <- long |>
    left_join(senutv_filtered, by = c("LopNr", "Datum"))

  # ── 4. Add all-cause and cardiovascular death dates from DORS ────────────
  long <- add_dors_death_dates(
    con, long,
    parquet_base = cfg$paths$parquet
  )

  # ── 4b. Outcome dates after index ────────────────────────────────────────
  cli_progress_step("Adding outcome dates (AMI, stroke, HF hospitalisation)")
  long <- add_outcome_dates(con, long, parquet_base = cfg$paths$parquet) |>
    add_mace_dates()

  # ── 5. Join extra baseline variables from grunduppg ─────────────────────
  grunduppg_cols <- colnames(grunduppg_tbl)
  extra_col_names <- setdiff(
    grunduppg_cols,
    c("LopNr", "FoddAr", "Kon", "Fall")
  )
  extra_vars <- grunduppg_tbl |>
    select(LopNr, all_of(extra_col_names)) %>%
    rename(is_comparator_at_any_time = Kontroll)

  long <- long |>
    left_join(extra_vars, by = "LopNr")

  # Country of birth grouped (add_birth_region(), R/variables/variables_scb.R).
  long <- add_birth_region(con, long)

  # ── 5b. Join RTB baseline variables ─────────────────────────────────────
  # RTB is one snapshot per year (year extracted from filename): the
  # population registered on 31 December. The index year's file describes
  # the person after the index date and leaves out everyone who died during
  # that year (cases more often than comparators), so the year before the
  # index date is used: the last snapshot before index. When that year is
  # later than the latest RTB year in the data (2021 in this delivery, so
  # it does not bind for index dates up to 2022), the latest RTB year is
  # used, as for LISA. When it is earlier than the first RTB year in the
  # data (placeholder index dates such as 1969-01-01) there is no RTB year
  # and RTB_year is NA. RTB_year is the year used.
  # add_rtb_baseline() (R/variables/variables_rtb.R) also adds Civil_cat.
  long <- add_rtb_baseline(con, long, keep_raw = TRUE)

  # ── 6. Add comorbidity (kom) flags from PAR ──────────────────────────────
  # The index stay does not count for any kom flag here, unlike in the
  # RIKSHIA cohort: cases have a hospital stay on the index date and
  # comparators do not. The chronic-disease flags that count the index stay
  # in RIKSHIA are therefore renamed: kom_copd_before_index,
  # kom_dementia_before_index, kom_diabetes_before_index.
  cli_progress_step("Adding comorbidity (kom) flags from PAR (index stay not counted)")
  long <- add_kom_flags(con, long,
    parquet_base = cfg$paths$parquet,
    date_col = "Datum", id_col = "LopNr",
    index_stay_counts = FALSE
  )
  kom_renamed <- paste0(
    kom_index_stay_variables(read_kom_definitions(here::here("resources/variable_definitions_kom.csv"))),
    "_before_index"
  )

  # ── 6b. Add Charlson comorbidity flags and scores from PAR ───────────────
  cli_progress_step("Adding Charlson comorbidity index from PAR")
  long <- add_charlson_index(con, long,
    date_col = "Datum", id_col = "LopNr",
    parquet_base = cfg$paths$parquet
  )

  # Comorbidity and Charlson flags whose codes are all masked in this
  # delivery are NA (variable_availability() in R/ingest/check_code_masking.R);
  # they are listed in the QC note.
  unavailable_in_delivery <- "none"
  unavailable <- unavailable_variables()
  if (length(unavailable) > 0) {
    unavailable_in_delivery <- paste(unavailable, collapse = ", ")
    cli_alert_warning("Set to NA (all codes masked in this delivery): {unavailable_in_delivery}")
  }

  # ── 7. Add LMR medication flags ──────────────────────────────────────────
  cli_progress_step("Adding medication flags from LMR")
  long <- add_atc_flags(con, long, here::here("resources/variable_definitions_atc.csv"),
    date_col = "Datum", id_col = "LopNr",
    parquet_base = cfg$paths$parquet,
    lookback_days = 180, col_suffix = "_6m"
  )

  # ── 7b. Composite diabetes and hypertension ──────────────────────────────
  cli_progress_step("Adding diabetes and hypertension variables")
  long <- add_dm_htn_flags(con, long,
    parquet_base = cfg$paths$parquet, lookback_days = 180
  )

  # ── 5c. Join LISA baseline variables ────────────────────────────────────
  # Done here (after kom/LMR flags) but logically a step-5 baseline join.
  # LISA is one snapshot per year (year extracted from filename).
  # Income and education from the year before index (add_lisa_income(),
  # add_education() in R/variables/variables_scb.R): harmonised income
  # columns plus the raw DispInk* columns of LISA_year.
  register_lisa(con, registry_dir(cfg$paths$parquet, "lisa"))
  long <- add_lisa_income(con, long, keep_raw = TRUE)

  # Education: latest known level up to the year before index (LISA).
  long <- add_education(con, long)

  out_path <- file.path(paths$base, "TAMI4_case_control_analysis_set.parquet")
  if (file.exists(out_path) && !overwrite) {
    cli_alert_warning("TAMI4_case_control_analysis_set.parquet already exists; skipping write (overwrite = FALSE)")
    return(invisible(list(project = "case_comparator", paths = paths, out_path = out_path)))
  }

  # ── 8. Follow-up time and event indicators ───────────────────────────────
  # The rows so far are materialised as a DuckDB table (not in R), so the
  # final query does not re-run every join. Dates are YYYYMMDD integers up to
  # here and become DATEs; a value that is not a valid date becomes NULL and
  # is counted in the QC note.
  cli_progress_step("Computing follow-up in DuckDB")
  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE TEMP TABLE cc_dated AS
     SELECT *,
       try_strptime(CAST(Datum AS VARCHAR), '%%Y%%m%%d')::DATE       AS Datum_d,
       try_strptime(CAST(DeathDate AS VARCHAR), '%%Y%%m%%d')::DATE   AS DeathDate_d,
       try_strptime(CAST(CVDeathDate AS VARCHAR), '%%Y%%m%%d')::DATE AS CVDeathDate_date,
       try_strptime(CAST(EmigDate AS VARCHAR), '%%Y%%m%%d')::DATE    AS EmigDate_d
     FROM (%s) q",
    dbplyr::sql_render(long)
  ))
  n_rows_unparsed_dates <- DBI::dbGetQuery(con, "
    SELECT COUNT(*) AS n FROM cc_dated
    WHERE (Datum IS NOT NULL AND Datum_d IS NULL)
       OR (DeathDate IS NOT NULL AND DeathDate_d IS NULL)
       OR (EmigDate IS NOT NULL AND EmigDate_d IS NULL)")$n

  eos <- format(end_of_study, "%Y-%m-%d")
  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE TEMP TABLE cc_followup AS
     SELECT
       * EXCLUDE (Datum, DeathDate, EmigDate, Datum_d, DeathDate_d, EmigDate_d),
       Datum_d AS Datum,
       DeathDate_d AS DeathDate,
       EmigDate_d AS EmigDate,
       CASE WHEN DeathDate_d IS NOT NULL AND DeathDate_d <= CensorDate THEN 1 ELSE 0 END AS Death_event,
       CASE WHEN CVDeathDate_date IS NOT NULL AND CVDeathDate_date <= CensorDate THEN 1 ELSE 0 END AS CVDeath_event,
       DATEDIFF('day', Datum_d, CensorDate) AS FollowUpDays,
       DATEDIFF('day', Datum_d, CensorDate) / 365.25 AS FollowUpYears,
       %s
     FROM (
       SELECT *, LEAST(DeathDate_d, EmigDate_d, DATE '%s') AS CensorDate FROM cc_dated
     ) q",
    outcome_followup_sql(datum_date = "Datum_d", censor_date = "CensorDate"), eos
  ))
  DBI::dbExecute(con, "DROP TABLE cc_dated")

  # ── 8b. RIKSHIA records for the cases ────────────────────────────────────
  # The RIKSHIA columns (~860) are written to a separate file with one row
  # per case admission, TAMI4_case_control_rikshia.parquet, joined to the
  # analysis set on LopNr + Datum. Joining them onto every row of the analysis
  # set, where they are empty for all comparators, made the final write stall
  # on the full delivery.
  #
  # RIKSHIA can hold several records for the same admission. One is kept (the
  # first in file order) and n_rikshia_rows_same_admission shows how many
  # there were; the rikshia subproject keeps all records. The record is chosen
  # on narrow keys (file name and row number) so the wide rows are never
  # sorted, and the wide columns are then read once for the chosen records.
  cli_progress_step("Selecting RIKSHIA records for the cases")
  rikshia_read <- read_parquet_with_row_ids(registry_table_path(cfg$paths$parquet, "rikshia", "main"))

  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE TEMP TABLE rikshia_case_keys AS
     WITH case_admissions AS (
       SELECT DISTINCT LopNr, Datum FROM cc_followup WHERE Fall = 1
     ),
     records AS (
       SELECT r.LopNr, CAST(r.ADMISSION_DATE AS DATE) AS admission_date,
              r.filename AS source_file, r.file_row_number AS source_row
       FROM %s r
       JOIN case_admissions c
         ON r.LopNr = c.LopNr AND CAST(r.ADMISSION_DATE AS DATE) = c.Datum
     )
     SELECT LopNr, admission_date, source_file, source_row,
            COUNT(*) OVER (PARTITION BY LopNr, admission_date) AS n_rikshia_rows_same_admission
     FROM records
     QUALIFY row_number() OVER (PARTITION BY LopNr, admission_date ORDER BY source_file, source_row) = 1",
    rikshia_read
  ))

  # Matched sets whose case has no RIKSHIA registration on the index date.
  # In v4 most of these cases have the index date 1969-01-01, a placeholder
  # in the matching file (docs/delivery_v4.md). The flag is set on every row
  # of the set, so a study can drop the case and its comparators together.
  DBI::dbExecute(con, "
    CREATE OR REPLACE TEMP TABLE matchsets_without_rikshia AS
    SELECT DISTINCT f.MatchId
    FROM cc_followup f
    ANTI JOIN rikshia_case_keys k ON k.LopNr = f.LopNr AND k.admission_date = f.Datum
    WHERE f.Fall = 1")

  # ── 9. Write output ──────────────────────────────────────────────────────
  cli_progress_step("Writing analysis set")
  write_parquet_local(con, "
    SELECT
      f.MatchId, f.LopNr, f.Fall, f.Sekvens, f.Datum,
      f.* EXCLUDE (MatchId, LopNr, Fall, Sekvens, Datum),
      k.n_rikshia_rows_same_admission,
      CASE WHEN m.MatchId IS NULL THEN 0 ELSE 1 END AS case_without_rikshia
    FROM cc_followup f
    LEFT JOIN rikshia_case_keys k
      ON f.Fall = 1 AND k.LopNr = f.LopNr AND k.admission_date = f.Datum
    LEFT JOIN matchsets_without_rikshia m ON m.MatchId = f.MatchId",
    out_path
  )
  cli_alert_success("Wrote analysis set → {out_path}")

  rikshia_out_path <- file.path(paths$base, "TAMI4_case_control_rikshia.parquet")
  cli_progress_step("Writing RIKSHIA records for the cases")
  write_parquet_local(con, sprintf(
    "SELECT k.LopNr, k.admission_date AS Datum, k.n_rikshia_rows_same_admission,
            r.* EXCLUDE (LopNr, filename, file_row_number)
     FROM %s r
     JOIN rikshia_case_keys k
       ON r.filename = k.source_file AND r.file_row_number = k.source_row",
    rikshia_read
  ), rikshia_out_path)
  cli_alert_success("Wrote RIKSHIA records → {rikshia_out_path}")

  # ── QC note (counts read from the written file) ──────────────────────────
  # One row per person in each matched set; a join that multiplies rows is a
  # bug, so the run stops.
  n_duplicate_keys <- DBI::dbGetQuery(con, sprintf(
    "SELECT COUNT(*) AS n FROM (SELECT MatchId, LopNr FROM read_parquet('%s')
     GROUP BY ALL HAVING COUNT(*) > 1)", out_path))$n
  if (n_duplicate_keys > 0) {
    stop(n_duplicate_keys, " (MatchId, LopNr) keys have more than one row in ", out_path)
  }

  qc <- DBI::dbGetQuery(con, sprintf("
    SELECT
      SUM(CASE WHEN Fall = 1 THEN 1 ELSE 0 END) AS n_cases,
      SUM(CASE WHEN Fall = 0 THEN 1 ELSE 0 END) AS n_comparators,
      SUM(Death_event) AS n_events,
      SUM(CASE WHEN DeathDate_imputed = 1 THEN 1 ELSE 0 END) AS n_death_date_imputed,
      SUM(CASE WHEN DeathBeforeIndex = 1 THEN 1 ELSE 0 END) AS n_death_before_index,
      SUM(CASE WHEN Fall = 1 AND n_rikshia_rows_same_admission IS NULL THEN 1 ELSE 0 END)
        AS n_cases_without_rikshia
    FROM read_parquet('%s')", out_path))
  n_rikshia_rows <- DBI::dbGetQuery(con, sprintf(
    "SELECT COUNT(*) AS n FROM read_parquet('%s')", rikshia_out_path))$n
  settings <- duckdb_settings(con)

  write_qc_note(
    paths,
    "summary.txt",
    c(
      paste0("created_at:       ", format(Sys.time(), "%Y-%m-%d %H:%M:%S")),
      paste0("end_of_study:     ", end_of_study),
      paste0("n_cases:          ", qc$n_cases),
      paste0("n_comparators:    ", qc$n_comparators),
      paste0("n_events_death:   ", qc$n_events),
      paste0("n_death_date_imputed: ", qc$n_death_date_imputed),
      paste0("n_death_before_index: ", qc$n_death_before_index),
      paste0("n_rows_unparsed_dates: ", n_rows_unparsed_dates),
      paste0("n_cases_without_rikshia: ", qc$n_cases_without_rikshia),
      paste0("n_rikshia_rows:   ", n_rikshia_rows),
      paste0("duckdb:           memory_limit=", settings$memory_limit,
             " threads=", settings$threads, " temp_directory=", settings$temp_directory),
      paste0("unavailable_in_delivery: ", unavailable_in_delivery),
      "kom_date_rule:    discharged before the index date for every kom flag (index stay not counted)",
      paste0("kom_renamed:      ", paste(kom_renamed, collapse = ", "),
             " (count the index stay in the RIKSHIA cohort, under names without _before_index)"),
      paste0("output:           ", out_path),
      paste0("rikshia_output:   ", rikshia_out_path)
    )
  )

  cli_alert_success(
    "Done. Cases: {qc$n_cases}  Comparators: {qc$n_comparators}  Deaths: {qc$n_events}"
  )

  invisible(list(project = "case_comparator", paths = paths, out_path = out_path,
                 rikshia_out_path = rikshia_out_path))
}
