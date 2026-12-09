# run_pipelines.R
#
# Runs subprojects from the command line, e.g. to measure peak memory:
#
#   /usr/bin/time -v Rscript R/run_pipelines.R rikshia case_comparator 2>&1 | grep "Maximum resident"
#
# Without arguments it runs rikshia, case_comparator, scaar_procedures and
# care_trajectory, in that order, with overwrite = TRUE. The DuckDB limits in
# effect (DUCKDB_MEMORY_LIMIT, DUCKDB_THREADS, DUCKDB_TEMP_DIR) are printed
# first.

source(here::here("R/subprojects/run_subproject.R"))

projects <- commandArgs(trailingOnly = TRUE)
if (length(projects) == 0) {
  projects <- c("rikshia", "case_comparator", "scaar_procedures", "care_trajectory")
}

con <- get_duckdb_con()
message("DuckDB limits:")
print(duckdb_settings(con))
disconnect_duckdb(con)

# Each subproject prints its steps with the time each took
# (cli_progress_step()); a heading shows which subproject is running.
all_started <- Sys.time()
for (i in seq_along(projects)) {
  project <- projects[i]
  cli::cli_h1(sprintf("[%d/%d] %s", i, length(projects), project))
  started <- Sys.time()
  run_subproject(project, overwrite = TRUE)
  cli::cli_alert_success(sprintf("%s finished in %.1f min", project,
                                 as.numeric(difftime(Sys.time(), started, units = "mins"))))
}
cli::cli_alert_success(sprintf("All done in %.1f min",
                               as.numeric(difftime(Sys.time(), all_started, units = "mins"))))
