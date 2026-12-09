# care_trajectory/run_project.R
#
# Writes the care-trajectory tables to derived/subprojects/care_trajectory/base/:
#   TAMI4_care_events.parquet        one row per care contact or event
#   TAMI4_registry_presence.parquet  one row per person, per-source counts
#                                    and first/last dates
# Definitions: R/variables/variables_care_trajectory.R.

library(duckdb)
library(DBI)
library(dplyr)
library(here)
library(cli)

source(here::here("R/subprojects/helpers.R"))
source(here::here("R/utils/db_connect.R"))
source(here::here("R/variables/variables_care_trajectory.R"))

run_care_trajectory_project <- function(overwrite = FALSE, include_outpatient = FALSE, cfg = load_cfg()) {
  paths <- subproject_paths(cfg, "care_trajectory")
  paths <- lapply(paths, function(p) normalizePath(p, winslash = "/", mustWork = FALSE))
  ensure_subproject_dirs(paths)

  events_path <- file.path(paths$base, "TAMI4_care_events.parquet")
  presence_path <- file.path(paths$base, "TAMI4_registry_presence.parquet")
  if (file.exists(events_path) && !overwrite) {
    cli_alert_warning("TAMI4_care_events.parquet already exists; skipping (overwrite = FALSE)")
    return(invisible(list(project = "care_trajectory", paths = paths,
                          events_path = events_path, presence_path = presence_path)))
  }

  cli_h2("Running subproject: care_trajectory")
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  # Sources are ordered within a day: admission and stay before procedures,
  # procedures before death and emigration.
  events <- build_care_events(con, cfg$paths$parquet, include_outpatient = include_outpatient)
  write_parquet_local(con, sprintf(
    "%s
     ORDER BY LopNr, event_date,
       CASE source WHEN 'rikshia' THEN 1 WHEN 'par_sv' THEN 2 WHEN 'par_ov' THEN 3
                   WHEN 'scaar_ct' THEN 4 WHEN 'scaar' THEN 5 WHEN 'senutv' THEN 6
                   WHEN 'dors' THEN 7 END",
    dbplyr::sql_render(events)
  ), events_path)
  cli_alert_success("Wrote care events → {events_path}")

  presence <- build_registry_presence(con, cfg$paths$parquet)
  write_parquet_local(con, sprintf("%s ORDER BY LopNr", dbplyr::sql_render(presence)), presence_path)
  cli_alert_success("Wrote registry presence → {presence_path}")

  by_source <- DBI::dbGetQuery(con, sprintf(
    "SELECT source, event_type, COUNT(*) AS n, COUNT(DISTINCT LopNr) AS persons
     FROM read_parquet('%s') GROUP BY ALL ORDER BY ALL", events_path
  ))
  n_persons <- DBI::dbGetQuery(con, sprintf("SELECT COUNT(*) AS n FROM read_parquet('%s')", presence_path))$n

  write_qc_note(paths, "summary.txt", c(
    paste0("created_at:         ", format(Sys.time(), "%Y-%m-%d %H:%M:%S")),
    paste0("include_outpatient: ", include_outpatient),
    paste0("n_persons:          ", n_persons),
    "events (source, event_type, n, persons):",
    sprintf("  %-8s %-24s %10d %10d", by_source$source, by_source$event_type, by_source$n, by_source$persons),
    paste0("events:             ", events_path),
    paste0("presence:           ", presence_path)
  ))
  cli_alert_success("Done. Persons: {n_persons}  Events: {sum(by_source$n)}")

  invisible(list(project = "care_trajectory", paths = paths,
                 events_path = events_path, presence_path = presence_path))
}
