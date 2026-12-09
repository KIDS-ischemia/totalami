# rikshia/run_project.R
#
# Assembles the RIKSHIA analysis dataset. RIKSHIA is the base population;
# no comparator population is used.
#
# One row per RIKSHIA record. RIKSHIA can contain several records for the
# same admission (same LopNr and ADMISSION_DATE); all are kept, and
# n_rikshia_rows_same_admission shows how many there are, so each study can
# choose how to handle them.
#
# All heavy joins run inside DuckDB (out-of-memory, reads parquet directly)
# so the pipeline can run on machines with limited RAM.
#
# RIKSHIA has ~860 columns. The derived variables are computed on a narrow
# table with one row per RIKSHIA record (keys, discharge date and DIAG1-31),
# and the wide columns are read once at the end and joined on each record's
# file name and row number. Carrying the wide rows through the joins and
# window functions ran out of memory on the full delivery.
#
# Pipeline:
#   1. Register parquet sources as DuckDB views
#   2. Build base cohort from RIKSHIA (all records, narrow keys, Datum from ADMISSION_DATE)
#   2b. Flag whether each registration is an AMI (raw DIAG1-DIAG31)
#   2c. Add personnummer flags and country of birth from tj_lev_grunduppg
#   2d. Add first creatinine and eGFR (CKD-EPI 2021)
#   3. Join death dates from DORS and first emigration after index (tj_lev_senutv)
#   3a. Add education and disposable income (LISA) and civil status (RTB), year before index
#   3b. Add outcome dates: subsequent AMI, stroke, HF hospitalisation, MACE, MACE + HF
#   4. Add comorbidity (kom) flags from PAR (via variable_definitions_kom.csv)
#   4b. Add Charlson flags and scores from PAR
#   5. Add LMR medication flags (via variable_definitions_atc.csv)
#   5a. Add composite diabetes and hypertension variables (PAR + LMR)
#   5b. Add SCAAR procedure flags (angio/PCI during hospital stay)
#   5c. Add SCAAR treatment delays for the first PCI during the stay
#   6. Compute follow-up time in DuckDB (narrow table)
#   7. Join the wide RIKSHIA columns per record and write to derived/subprojects/rikshia/base/

library(arrow)
library(duckdb)
library(DBI)
library(dbplyr)
library(dplyr)
library(here)
library(cli)

source(here::here("R/subprojects/helpers.R"))
source(here::here("R/utils/db_connect.R"))
source(here::here("R/variables/variables_dors.R"))
source(here::here("R/variables/variables_rikshia.R"))
source(here::here("R/variables/variables_kom.R"))
source(here::here("R/variables/variables_charlson.R"))
source(here::here("R/variables/variables_lmr.R"))
source(here::here("R/variables/variables_dm_htn.R"))
source(here::here("R/variables/variables_outcomes.R"))
source(here::here("R/variables/variables_scaar.R"))
source(here::here("R/variables/variables_scaar_delays.R"))
source(here::here("R/variables/variables_scb.R"))
source(here::here("R/variables/variables_rtb.R"))

run_rikshia_project <- function(
  end_of_study = NULL,
  overwrite = FALSE,
  cfg = load_cfg()
) {
  if (is.null(end_of_study)) {
    end_of_study <- as.Date(cfg$paths$end_of_followup)
  }
  paths <- subproject_paths(cfg, "rikshia")
  paths <- lapply(paths, function(p) normalizePath(p, winslash = "/", mustWork = FALSE))
  ensure_subproject_dirs(paths)

  rikshia_path <- registry_table_path(cfg$paths$parquet, "rikshia", "main")

  cli_h2("Running subproject: rikshia")

  # ── 1. Connect to DuckDB and register parquet sources ────────────────────
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  cli_progress_step("Registering parquet sources in DuckDB")
  register_rikshia(con, rikshia_path)
  register_parquet(con, "senutv", registry_table_path(cfg$paths$parquet, "totalami", "senutv"))
  register_grunduppg(con, registry_table_path(cfg$paths$parquet, "totalami", "grunduppg"))
  register_lisa(con, registry_dir(cfg$paths$parquet, "lisa"))
  register_rtb(con, registry_dir(cfg$paths$parquet, "rtb"))

  # ── 2. Build base cohort from RIKSHIA ────────────────────────────────────
  # One narrow row per RIKSHIA record: the record's file name and row number
  # (to join the wide columns back at the end), LopNr, Datum and the columns
  # the derivations use (DISCHARGE_DATE, DIAG1-DIAG31, sos_mceid).
  # Convert ADMISSION_DATE (DATE) to integer YYYYMMDD as Datum so downstream
  # PAR/LMR functions (which expect YYYYMMDD integers) work without changes.
  # All records are kept, including several records for the same admission.
  # An admission date before the start of RIKSHIA (1991) is a typing error
  # and treated as missing, like a registration without an admission date.
  rikshia_read <- read_parquet_with_row_ids(rikshia_path)
  diag_columns <- paste0("DIAG", 1:31)
  # sos_mceid (care-episode id) links SCAAR procedures to the registration.
  # D_S_CREATININ and D_CREATDATE: UCR's copy of the first creatinine.
  helper_columns <- c("DISCHARGE_DATE", diag_columns, "D_S_CREATININ", "D_CREATDATE",
                      intersect("sos_mceid", DBI::dbListFields(con, "rikshia")))
  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE TEMP TABLE rikshia_records AS
     SELECT filename AS source_file, file_row_number AS source_row,
            LopNr, CAST(strftime(%s, '%%Y%%m%%d') AS INTEGER) AS Datum,
            %s
     FROM %s",
    rikshia_admission_date_sql(), paste(helper_columns, collapse = ", "), rikshia_read
  ))

  long <- tbl(con, "rikshia_records") |>
    group_by(LopNr, Datum) |>
    mutate(n_rikshia_rows_same_admission = n()) |>
    ungroup() |>
    add_index_ami_flags()

  # ── 2c. Personnummer flags from SCB's background table ───────────────────
  # The grunduppg view has one row per LopNr (the SenPNr = 1 row), so the
  # join does not multiply rows. AterPNr = 1: personnummer judged reused by
  # more than one person; FelSenPNr = 1: latest personnummer incorrect or
  # incomplete; n_grunduppg_rows > 1: the person had several personnummer.
  # Only columns present in the delivered table are taken.
  pnr_flag_columns <- intersect(
    c("AterPNr", "SenPNr", "FelSenPNr", "n_grunduppg_rows"),
    colnames(tbl(con, "grunduppg"))
  )
  pnr_flags <- tbl(con, "grunduppg") |>
    select(LopNr, all_of(pnr_flag_columns))

  long <- long |>
    left_join(pnr_flags, by = "LopNr")

  # Country of birth grouped (add_birth_region(), R/variables/variables_scb.R);
  # it does not depend on the index date.
  long <- add_birth_region(con, long)

  # First creatinine of the registration and eGFR (CKD-EPI 2021).
  long <- add_creatinine_egfr(con, long)

  # ── 3. Add all-cause and cardiovascular death dates from DORS ────────────
  long <- add_dors_death_dates(
    con, long,
    parquet_base = cfg$paths$parquet
  )

  # First emigration after the index date (censoring), as in case_comparator.
  emigration <- long |>
    select(LopNr, Datum) |>
    distinct() |>
    inner_join(
      tbl(con, "senutv") |> mutate(SenUtvDatum = as.integer(SenUtvDatum)),
      by = "LopNr"
    ) |>
    filter(SenUtvDatum > Datum) |>
    group_by(LopNr, Datum) |>
    summarise(EmigDate = min(SenUtvDatum, na.rm = TRUE), .groups = "drop")

  long <- long |>
    left_join(emigration, by = c("LopNr", "Datum"))

  # ── 3a. Education and income from LISA (year before index) ─────────────
  long <- add_education(con, long)
  long <- add_lisa_income(con, long)
  # Civil status from RTB in the year before index.
  long <- add_rtb_baseline(con, long)

  # ── 3b. Outcome dates after index ────────────────────────────────────────
  cli_progress_step("Adding outcome dates (AMI, stroke, HF hospitalisation)")
  long <- add_outcome_dates(con, long, parquet_base = cfg$paths$parquet) |>
    add_mace_dates()

  # ── 4. Add comorbidity (kom) flags from PAR ──────────────────────────────
  cli_progress_step("Adding comorbidity (kom) flags from PAR")
  long <- add_kom_flags(con, long,
    parquet_base = cfg$paths$parquet,
    date_col = "Datum", id_col = "LopNr"
  )

  # ── 4b. Add Charlson comorbidity flags and scores from PAR ───────────────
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

  # ── 5. Add LMR medication flags ──────────────────────────────────────────
  cli_progress_step("Adding medication flags from LMR")
  long <- add_atc_flags(con, long, here::here("resources/variable_definitions_atc.csv"),
    date_col = "Datum", id_col = "LopNr",
    parquet_base = cfg$paths$parquet,
    lookback_days = 180, col_suffix = "_6m"
  )

  # ── 5a. Composite diabetes and hypertension ──────────────────────────────
  cli_progress_step("Adding diabetes and hypertension variables")
  long <- add_dm_htn_flags(con, long,
    parquet_base = cfg$paths$parquet, lookback_days = 180
  )

  # ── 5b. Add SCAAR procedure flags ───────────────────────────────────────────
  cli_progress_step("Adding SCAAR procedure flags")
  long <- add_scaar_flags(con, long,
    parquet_base = cfg$paths$parquet
  )

  # ── 5c. SCAAR treatment delays ──────────────────────────────────────────────
  cli_progress_step("Adding SCAAR treatment delays")
  long <- add_scaar_delay_times(con, long, parquet_base = cfg$paths$parquet)

  # ── 6. Compute follow-up time inside DuckDB and write to parquet ─────────
  # All date arithmetic stays in DuckDB — no collect() needed.
  # Dates are stored as integer YYYYMMDD; convert on the fly with
  # try_strptime(). A value that is not a valid date becomes NULL instead of
  # stopping the run; the QC note counts such values.
  # CensorDate = earliest of death, first emigration after index, and
  # end of study, as in case_comparator.
  eos <- format(end_of_study, "%Y-%m-%d")

  final_sql <- dbplyr::sql_render(long)

  out_path <- file.path(paths$base, "TAMI4_rikshia_analysis_set.parquet")
  if (file.exists(out_path) && !overwrite) {
    cli_alert_warning("TAMI4_rikshia_analysis_set.parquet already exists; skipping write (overwrite = FALSE)")
  } else {
    # The derived variables (narrow) are materialised first, then joined to
    # the wide RIKSHIA columns per record in the write.
    cli_progress_step("Computing derived variables")
    DBI::dbExecute(con, sprintf("
        CREATE OR REPLACE TEMP TABLE rikshia_derived AS
        SELECT
          *,
          CASE
            WHEN DeathDate_date IS NOT NULL AND DeathDate_date <= CensorDate
            THEN 1 ELSE 0
          END AS Death_event,
          CASE
            WHEN CVDeathDate_date IS NOT NULL AND CVDeathDate_date <= CensorDate
            THEN 1 ELSE 0
          END AS CVDeath_event,
          DATEDIFF('day', Datum_date, CensorDate) AS FollowUpDays,
          DATEDIFF('day', Datum_date, CensorDate) / 365.25 AS FollowUpYears,
          %s
        FROM (
          SELECT
            *,
            LEAST(DeathDate_date, EmigDate_date, DATE '%s') AS CensorDate
          FROM (
            SELECT
              *,
              try_strptime(CAST(Datum       AS VARCHAR), '%%Y%%m%%d')::DATE AS Datum_date,
              try_strptime(CAST(DeathDate   AS VARCHAR), '%%Y%%m%%d')::DATE AS DeathDate_date,
              try_strptime(CAST(CVDeathDate AS VARCHAR), '%%Y%%m%%d')::DATE AS CVDeathDate_date,
              try_strptime(CAST(EmigDate    AS VARCHAR), '%%Y%%m%%d')::DATE AS EmigDate_date
            FROM (%s) q
          ) dated
        ) censored
    ", outcome_followup_sql(), eos, final_sql))

    # Registrations without an admission date have no index date, so nothing
    # measured from it can be known: comorbidity, drug, SCAAR, outcome, death
    # and follow-up columns are set to NA instead of the 0 the modules would
    # give, and they are not grouped together as one admission. The record
    # itself, its RIKSHIA columns, the AMI flags from its diagnoses, the
    # personnummer flags and the country of birth are kept.
    kept_columns <- c("source_file", "source_row", "LopNr", "Datum", helper_columns,
                      "IndexAMI_main", "IndexAMI_any", "IndexAMI_first", pnr_flag_columns,
                      "Born_abroad", "Birth_region", "Birth_country_group")
    unknown_columns <- setdiff(DBI::dbListFields(con, "rikshia_derived"), kept_columns)
    DBI::dbExecute(con, sprintf(
      "UPDATE rikshia_derived SET %s WHERE Datum IS NULL",
      paste(sprintf("%s = NULL", DBI::dbQuoteIdentifier(con, unknown_columns)), collapse = ", ")
    ))

    cli_progress_step("Writing parquet via DuckDB (no collect)")
    select_sql <- sprintf(
      "SELECT r.* EXCLUDE (filename, file_row_number, ADMISSION_DATE),
              d.* EXCLUDE (source_file, source_row, LopNr, %s)
       FROM %s r
       JOIN rikshia_derived d
         ON r.filename = d.source_file AND r.file_row_number = d.source_row",
      paste(helper_columns, collapse = ", "), rikshia_read
    )
    write_parquet_local(con, select_sql, out_path)
    cli_alert_success("Wrote analysis_set → {out_path}")
  }

  # ── QC note (counts read from the written file) ───────────────────────────
  cli_progress_step("Computing QC counts")
  qc <- DBI::dbGetQuery(con, sprintf("
    SELECT
      COUNT(*) AS n_rows,
      COUNT(DISTINCT LopNr) AS n_patients,
      SUM(CASE WHEN n_rikshia_rows_same_admission > 1 THEN 1 ELSE 0 END) AS n_rows_duplicated_admission,
      SUM(Death_event) AS n_events,
      SUM(CVDeath_event) AS n_events_cv_death,
      SUM(DeathDate_imputed) AS n_death_date_imputed,
      SUM(DeathBeforeIndex) AS n_death_before_index,
      SUM(CASE WHEN Datum IS NULL THEN 1 ELSE 0 END) AS n_rows_no_admission_date,
      SUM(CASE WHEN (Datum IS NOT NULL AND Datum_date IS NULL)
                 OR (DeathDate IS NOT NULL AND DeathDate_date IS NULL)
                 OR (EmigDate IS NOT NULL AND EmigDate_date IS NULL)
               THEN 1 ELSE 0 END) AS n_rows_unparsed_dates
    FROM read_parquet('%s')
  ", out_path))

  # Admission dates before the start of RIKSHIA, set to missing above; they
  # are part of n_rows_no_admission_date.
  qc$n_rows_admission_before_start <- DBI::dbGetQuery(con, sprintf(
    "SELECT COUNT(*) AS n FROM %s WHERE CAST(ADMISSION_DATE AS DATE) < DATE '%s'",
    rikshia_read, RIKSHIA_FIRST_ADMISSION_DATE
  ))$n

  n_rows <- qc$n_rows
  n_events <- qc$n_events
  n_events_cv_death <- qc$n_events_cv_death

  write_qc_note(
    paths,
    "summary.txt",
    c(
      paste0("created_at:       ", format(Sys.time(), "%Y-%m-%d %H:%M:%S")),
      paste0("end_of_study:     ", end_of_study),
      paste0("n_rows:           ", n_rows),
      paste0("n_patients:       ", qc$n_patients),
      paste0("n_rows_dup_admission: ", qc$n_rows_duplicated_admission),
      paste0("n_rows_no_admission_date: ", qc$n_rows_no_admission_date),
      paste0("n_rows_admission_before_start: ", qc$n_rows_admission_before_start),
      paste0("n_death_date_imputed: ", qc$n_death_date_imputed),
      paste0("n_death_before_index: ", qc$n_death_before_index),
      paste0("n_rows_unparsed_dates: ", qc$n_rows_unparsed_dates),
      paste0("n_events_death:   ", n_events),
      paste0("n_events_cv_death:", n_events_cv_death),
      paste0("unavailable_in_delivery: ", unavailable_in_delivery),
      paste0("output:           ", out_path)
    )
  )

  cli_alert_success(
    "Done. Rows: {n_rows}  Patients: {qc$n_patients}  Deaths: {n_events}  CV deaths: {n_events_cv_death}"
  )

  invisible(list(project = "rikshia", paths = paths, out_path = out_path))
}
