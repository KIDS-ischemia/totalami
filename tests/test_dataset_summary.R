source("R/ingest/dataset_summary.R")
source("R/subprojects/rikshia/run_project.R")
source("R/subprojects/case_comparator/run_project.R")
source("R/subprojects/scaar_procedures/run_project.R")
source("R/subprojects/care_trajectory/run_project.R")
source("tests/synthetic_registries.R")

# Rounding rules, then a run on the outputs of all four subprojects built
# from the synthetic registries (all counts there are below 1,000).
check_dataset_summary <- function() {
  pooled <- by_year_summary(data.frame(year = c(1800, 2000, 2001, NA), n = c(1, 5000, 2500, 4320)))
  stopifnot(
    identical(pooled$years, c(2000L, 2001L)),
    identical(names(pooled$by_year), c("2000", "2001", "other_or_missing")),
    identical(pooled$by_year$other_or_missing, 4320L),
    identical(round_count(123456), 123000L),
    identical(round_count(1234567), 1230000L),
    identical(round_count(1000), 1000L),
    identical(round_count(999), "<1000"),
    is.na(round_count(NA))
  )

  root <- tempfile("dataset_summary_test_")
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  cfg <- synthetic_cfg(root)
  write_synthetic_registries(cfg$paths$parquet)
  suppressWarnings(suppressMessages({
    run_rikshia_project(overwrite = TRUE, cfg = cfg)
    run_case_comparator_project(overwrite = TRUE, cfg = cfg)
    run_scaar_procedures_project(overwrite = TRUE, cfg = cfg)
    run_care_trajectory_project(overwrite = TRUE, cfg = cfg)
  }))

  output <- file.path(root, "dataset_summary.yaml")
  s <- suppressMessages(write_dataset_summary(cfg = cfg, output_file = output))
  back <- yaml::read_yaml(output)
  stopifnot(
    file.exists(output),
    identical(names(back)[3:7], c("sources", "rikshia", "case_comparator", "scaar", "care_trajectory")),
    back$rikshia$registrations == "<1000",
    back$case_comparator$cases == "<1000",
    back$case_comparator$comparators_per_case > 0,
    length(back$rikshia$years) == 2,
    # Every year has fewer than 1,000 rows, so all are pooled.
    identical(names(back$rikshia$registrations_by_year), "other_or_missing"),
    length(back$care_trajectory$events_by_type) > 0
  )
}

check_dataset_summary()
message("Dataset summary checks passed")
