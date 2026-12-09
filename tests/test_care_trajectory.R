source("R/subprojects/care_trajectory/run_project.R")
source("tests/synthetic_registries.R")

# End-to-end run on the synthetic registries (see tests/synthetic_registries.R).
check_care_trajectory <- function() {
  root <- tempfile("care_trajectory_test_")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  cfg <- synthetic_cfg(root)
  write_synthetic_registries(cfg$paths$parquet)

  run <- suppressMessages(run_care_trajectory_project(cfg = cfg, overwrite = TRUE))
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)
  events <- DBI::dbGetQuery(con, sprintf("SELECT * FROM read_parquet('%s')", run$events_path))
  presence <- DBI::dbGetQuery(con, sprintf("SELECT * FROM read_parquet('%s')", run$presence_path))
  person <- function(lopnr) events[events$LopNr == lopnr, ]
  p <- function(lopnr) presence[presence$LopNr == lopnr, ]

  stopifnot(
    # 6 RIKSHIA + 3 SCAAR + 1 CT + 6 inpatient + 2 deaths + 3 emigrations;
    # outpatient visits are left out by default.
    nrow(events) == 21L,
    !("par_ov" %in% events$source),

    # Person 2 in order: admission, angiography, second admission (before the
    # inpatient stay of the same day), death.
    identical(person(2)$event_type, c(
      "coronary_care_admission", "angio", "coronary_care_admission", "inpatient_stay", "death"
    )),
    identical(person(2)$code, c("I210", "2", "I200", "I214", "I21")),
    person(2)$event_end_date[1] == as.Date("2015-06-05"),
    identical(person(1)$event_type[3], "angio_pci"),
    any(person(101)$event_type == "coronary_ct"),
    identical(person(102)$event_type, c("inpatient_stay", "emigration")),

    # Registry presence: one row per person in any source.
    nrow(presence) == 7L,
    p(1)$n_rikshia == 2, p(1)$n_scaar == 1, p(1)$n_lmr == 1, p(1)$n_dors == 0,
    p(101)$n_scaar_ct == 1, p(101)$n_par_sv == 2,
    p(101)$first_par_sv == as.Date("2012-01-01"),
    p(4)$n_par_ov == 1, p(201)$n_dors == 1
  )

  # Outpatient visits on request.
  run <- suppressMessages(run_care_trajectory_project(cfg = cfg, overwrite = TRUE, include_outpatient = TRUE))
  events <- DBI::dbGetQuery(con, sprintf("SELECT * FROM read_parquet('%s')", run$events_path))
  stopifnot(nrow(events) == 22L, sum(events$source == "par_ov") == 1L)
}

check_care_trajectory()
message("Synthetic care trajectory checks passed")
