# dataset_summary.R
#
# Approximate counts that describe each analysis dataset, for the
# documentation site. Run on the data machine after the subprojects; the
# result is written to resources/metadata/dataset_summary.yaml, which is
# committed and read by the site.
#
# The site is public, so the counts are rounded and small counts are left
# out:
#   - every count is rounded to 3 significant digits (123,456 -> 123,000)
#   - a count below 1,000 is written as "<1000"
# Only aggregate counts are produced; nothing per person.
#
# Counts by year list the years with at least 1,000 rows; the rest (a few
# implausible dates, placeholder dates and missing dates) are
# pooled as "other_or_missing". `years` is the first and last of the listed
# years, so it shows the period the data really cover.
#
# Usage (data machine):
#   source("R/ingest/dataset_summary.R")
#   write_dataset_summary()

library(here)
library(yaml)

source(here::here("R/subprojects/helpers.R"))
source(here::here("R/utils/db_connect.R"))

SUMMARY_MIN_COUNT <- 1000

# Round a count for publication: 3 significant digits; below the minimum,
# the text "<1000". Returns a list element ready for yaml.
round_count <- function(n) {
  n <- as.numeric(n)
  if (is.na(n)) return(NA)
  if (n < SUMMARY_MIN_COUNT) return(paste0("<", SUMMARY_MIN_COUNT))
  as.integer(signif(n, 3))
}

# Named list of rounded counts from a data.frame with a key and a count column.
rounded_by <- function(d, key, count = "n") {
  values <- lapply(d[[count]], round_count)
  names(values) <- as.character(d[[key]])
  values
}

# Counts by year: years with at least SUMMARY_MIN_COUNT rows (by `count`),
# the remaining rows pooled as other_or_missing, and the first and last
# listed year.
by_year_summary <- function(d, count = "n") {
  listed <- !is.na(d$year) & d[[count]] >= SUMMARY_MIN_COUNT
  values <- rounded_by(d[listed, ], "year", count)
  other <- sum(d[[count]][!listed])
  if (other > 0) values$other_or_missing <- round_count(other)
  list(years = range(as.integer(d$year[listed])), by_year = values)
}

output_path <- function(cfg, project, file) {
  file.path(cfg$paths$derived, "subprojects", project, "base", file)
}

summarise_rikshia <- function(con, path) {
  totals <- DBI::dbGetQuery(con, sprintf("
    SELECT COUNT(*) AS registrations, COUNT(DISTINCT LopNr) AS persons,
           SUM(IndexAMI_any) AS ami_registrations,
           COUNT(DISTINCT CASE WHEN IndexAMI_any = 1 THEN LopNr END) AS ami_persons
    FROM read_parquet('%s')", path))
  by_year <- DBI::dbGetQuery(con, sprintf("
    SELECT Datum // 10000 AS year, COUNT(*) AS n, SUM(IndexAMI_any) AS ami
    FROM read_parquet('%s') GROUP BY ALL ORDER BY year", path))
  registrations <- by_year_summary(by_year)
  list(
    registrations = round_count(totals$registrations),
    persons = round_count(totals$persons),
    ami_registrations = round_count(totals$ami_registrations),
    ami_persons = round_count(totals$ami_persons),
    years = registrations$years,
    registrations_by_year = registrations$by_year,
    ami_registrations_by_year = by_year_summary(by_year, "ami")$by_year
  )
}

summarise_case_comparator <- function(con, path) {
  totals <- DBI::dbGetQuery(con, sprintf("
    SELECT SUM(CASE WHEN Fall = 1 THEN 1 ELSE 0 END) AS cases,
           SUM(CASE WHEN Fall = 0 THEN 1 ELSE 0 END) AS comparators,
           COUNT(DISTINCT LopNr) AS persons
    FROM read_parquet('%s')", path))
  by_year <- DBI::dbGetQuery(con, sprintf("
    SELECT year(Datum) AS year, COUNT(*) AS n
    FROM read_parquet('%s') WHERE Fall = 1 GROUP BY ALL ORDER BY year", path))
  cases <- by_year_summary(by_year)
  list(
    cases = round_count(totals$cases),
    comparators = round_count(totals$comparators),
    comparators_per_case = round(totals$comparators / totals$cases, 1),
    persons = round_count(totals$persons),
    years = cases$years,
    cases_by_year = cases$by_year
  )
}

summarise_scaar <- function(con, procedures_path, ct_path) {
  totals <- DBI::dbGetQuery(con, sprintf("
    SELECT COUNT(*) AS procedures, COUNT(DISTINCT LopNr) AS persons,
           SUM(CASE WHEN procedure_type = 1 THEN 1 ELSE 0 END) AS angio_only,
           SUM(CASE WHEN procedure_type = 3 THEN 1 ELSE 0 END) AS angio_and_pci
    FROM read_parquet('%s')", procedures_path))
  procedure_years <- DBI::dbGetQuery(con, sprintf("
    SELECT year(procedure_date) AS year, COUNT(*) AS n FROM read_parquet('%s') GROUP BY ALL", procedures_path))
  ct <- DBI::dbGetQuery(con, sprintf("
    SELECT COUNT(*) AS examinations, COUNT(DISTINCT LopNr) AS persons
    FROM read_parquet('%s')", ct_path))
  ct_years <- DBI::dbGetQuery(con, sprintf("
    SELECT year(examination_date) AS year, COUNT(*) AS n FROM read_parquet('%s') GROUP BY ALL", ct_path))
  list(
    procedures = round_count(totals$procedures),
    persons = round_count(totals$persons),
    angiography_only = round_count(totals$angio_only),
    angiography_and_pci = round_count(totals$angio_and_pci),
    years = by_year_summary(procedure_years)$years,
    ct_examinations = round_count(ct$examinations),
    ct_persons = round_count(ct$persons),
    ct_years = by_year_summary(ct_years)$years
  )
}

summarise_care_trajectory <- function(con, events_path, presence_path) {
  by_type <- DBI::dbGetQuery(con, sprintf("
    SELECT source || ': ' || event_type AS type, COUNT(*) AS n
    FROM read_parquet('%s') GROUP BY ALL ORDER BY n DESC", events_path))
  totals <- DBI::dbGetQuery(con, sprintf("SELECT COUNT(*) AS events FROM read_parquet('%s')", events_path))
  event_years <- DBI::dbGetQuery(con, sprintf("
    SELECT year(event_date) AS year, COUNT(*) AS n FROM read_parquet('%s') GROUP BY ALL", events_path))
  persons <- DBI::dbGetQuery(con, sprintf("SELECT COUNT(*) AS n FROM read_parquet('%s')", presence_path))$n
  list(
    events = round_count(totals$events),
    persons = round_count(persons),
    years = by_year_summary(event_years)$years,
    events_by_type = rounded_by(by_type, "type")
  )
}

# First and last year with at least SUMMARY_MIN_COUNT rows in each source
# register the cohorts use for baseline variables and follow-up.
summarise_sources <- function(con, cfg) {
  pq <- cfg$paths$parquet
  source_sql <- function(path) if (grepl("\\.parquet$", path)) path else file.path(path, "*.parquet")
  years_of <- function(registry, table, date_column) {
    path <- source_sql(registry_table_path(pq, registry, table))
    d <- DBI::dbGetQuery(con, sprintf("
      SELECT TRY_CAST(left(CAST(%s AS VARCHAR), 4) AS INTEGER) AS year, COUNT(*) AS n
      FROM read_parquet('%s', union_by_name = true) GROUP BY ALL", date_column, path))
    by_year_summary(d)$years
  }
  list(
    par_inpatient = years_of("par_sv", "main", "UTDATUMA"),
    par_outpatient = years_of("par_ov", "main", "INDATUMA"),
    dors = years_of("dors", "main", "DODSDAT"),
    lmr = years_of("lmr", "main", "EDATUM")
  )
}

write_dataset_summary <- function(
  cfg = load_cfg(),
  output_file = here::here("resources/metadata/dataset_summary.yaml")
) {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  summary <- list(
    created = format(Sys.Date()),
    rounding = paste0("Counts rounded to 3 significant digits; counts below ",
                      format(SUMMARY_MIN_COUNT, big.mark = ","), " shown as <", SUMMARY_MIN_COUNT, "."),
    sources = summarise_sources(con, cfg),
    rikshia = summarise_rikshia(con, output_path(cfg, "rikshia", "TAMI4_rikshia_analysis_set.parquet")),
    case_comparator = summarise_case_comparator(
      con, output_path(cfg, "case_comparator", "TAMI4_case_control_analysis_set.parquet")),
    scaar = summarise_scaar(
      con,
      output_path(cfg, "scaar_procedures", "TAMI4_scaar_procedures.parquet"),
      output_path(cfg, "scaar_procedures", "TAMI4_scaar_ct_examinations.parquet")),
    care_trajectory = summarise_care_trajectory(
      con,
      output_path(cfg, "care_trajectory", "TAMI4_care_events.parquet"),
      output_path(cfg, "care_trajectory", "TAMI4_registry_presence.parquet"))
  )

  dir.create(dirname(output_file), recursive = TRUE, showWarnings = FALSE)
  yaml::write_yaml(summary, output_file)
  message("Wrote ", output_file)
  invisible(summary)
}
