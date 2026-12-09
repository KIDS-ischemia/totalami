# registry_checks.R
#
# Aggregate checks on the delivered registries and the derived outputs: only
# counts and distributions, no individual-level rows. The output can be
# shared outside the data machine.
#
# Usage (after running the subprojects):
#   source("R/ingest/registry_checks.R"); run_registry_checks()
# Writes resources/metadata/registry_checks.txt (Git-ignored) and prints it.
#
# Checks:
#   A  UCR d_AMI against AMI codes in DIAG1 and in DIAG1-DIAG31 (RIKSHIA)
#   B  SCAAR REGTYP against UCR d_ANGIO / d_PCI
#   C  RIKSHIA registrations per care chain (sos_mceid)
#   D  care-chain ids shared between RIKSHIA and SCAAR
#   E  matching-file case dates against IndexAMI flags in the rikshia output
#   F  SCAAR delays (PCI procedures): distribution, negative and > 72 h
# A check whose columns or files are missing is reported as skipped.

library(DBI)
library(duckdb)
library(here)

source(here::here("R/utils/db_connect.R"))

run_registry_checks <- function(
  cfg = yaml::read_yaml(here::here("config.yaml")),
  output_path = here::here("resources/metadata/registry_checks.txt")
) {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  source_glob <- function(registry, table) {
    path <- registry_table_path(cfg$paths$parquet, registry, table, must_exist = FALSE)
    if (is.na(path)) return(NA_character_)
    if (grepl("\\.parquet$", path)) path else file.path(path, "*.parquet")
  }
  derived_file <- function(...) {
    path <- file.path(cfg$paths$derived, "subprojects", ...)
    if (file.exists(path)) path else NA_character_
  }
  columns_of <- function(glob) {
    if (is.na(glob)) return(character())
    toupper(DBI::dbGetQuery(con, sprintf(
      "DESCRIBE SELECT * FROM read_parquet('%s', union_by_name = true)", glob
    ))$column_name)
  }

  report <- character()
  section <- function(title, glob_or_file, needed, sql) {
    report <<- c(report, "", paste0("== ", title))
    available <- columns_of(glob_or_file)
    missing <- setdiff(toupper(needed), available)
    if (is.na(glob_or_file) || length(missing) > 0) {
      report <<- c(report, paste0("skipped: missing ",
        if (is.na(glob_or_file)) "file" else paste(missing, collapse = ", ")))
      return(invisible())
    }
    result <- tryCatch(DBI::dbGetQuery(con, sql), error = function(e) conditionMessage(e))
    report <<- c(report, if (is.character(result)) paste("error:", result) else
      utils::capture.output(print(result, row.names = FALSE)))
  }

  rikshia <- source_glob("rikshia", "main")
  scaar <- source_glob("scaar", "procedures")
  koppl <- source_glob("totalami", "kopplkontroller")
  rikshia_out <- derived_file("rikshia", "base", "TAMI4_rikshia_analysis_set.parquet")
  procedures_out <- derived_file("scaar_procedures", "base", "TAMI4_scaar_procedures.parquet")
  any_diag <- paste0("CAST(DIAG", 1:31, " AS VARCHAR)", collapse = ", ")

  section("A  d_AMI vs AMI codes (I21/I22) in DIAG1 and in any DIAG1-DIAG31", rikshia,
    c("d_AMI", paste0("DIAG", 1:31)), sprintf(
    "SELECT d_AMI,
            regexp_matches(upper(coalesce(CAST(DIAG1 AS VARCHAR), '')), '^(I21|I22)') AS ami_in_diag1,
            regexp_matches(upper(concat_ws(' ', %s)), '(^| )(I21|I22)') AS ami_in_any_diag,
            count(*) AS n
     FROM read_parquet('%s', union_by_name = true) GROUP BY ALL ORDER BY ALL", any_diag, rikshia))

  section("B  SCAAR REGTYP vs d_ANGIO / d_PCI", scaar, c("REGTYP", "d_ANGIO", "d_PCI"), sprintf(
    "SELECT REGTYP, d_ANGIO, d_PCI, count(*) AS n
     FROM read_parquet('%s', union_by_name = true) GROUP BY ALL ORDER BY ALL", scaar))

  section("C  RIKSHIA registrations per care chain (sos_mceid; NULL = no chain id)", rikshia, "sos_mceid", sprintf(
    "SELECT CASE WHEN n_registrations > 5 THEN '>5' ELSE CAST(n_registrations AS VARCHAR) END AS registrations_per_chain,
            sum(CASE WHEN has_id THEN 1 ELSE 0 END) AS chains,
            sum(CASE WHEN has_id THEN 0 ELSE n_registrations END) AS registrations_without_id
     FROM (SELECT sos_mceid IS NOT NULL AS has_id, count(*) AS n_registrations
           FROM read_parquet('%s', union_by_name = true) GROUP BY sos_mceid)
     GROUP BY ALL ORDER BY ALL", rikshia))

  section("D  care-chain ids shared between RIKSHIA and SCAAR", scaar, "sos_mceid", if (is.na(rikshia)) "" else sprintf(
    "WITH r AS (SELECT DISTINCT sos_mceid AS id, LopNr FROM read_parquet('%s', union_by_name = true) WHERE sos_mceid IS NOT NULL),
          s AS (SELECT DISTINCT sos_mceid AS id, LopNr FROM read_parquet('%s', union_by_name = true) WHERE sos_mceid IS NOT NULL)
     SELECT (SELECT count(DISTINCT id) FROM r) AS rikshia_chains,
            (SELECT count(DISTINCT id) FROM s) AS scaar_chains,
            (SELECT count(DISTINCT id) FROM r JOIN s USING (id)) AS shared_chains,
            (SELECT count(DISTINCT id) FROM r JOIN s USING (id) WHERE r.LopNr <> s.LopNr) AS shared_with_other_person",
    rikshia, scaar))

  section("E  matching-file cases vs IndexAMI flags in the rikshia output", rikshia_out,
    c("IndexAMI_first", "IndexAMI_any"), if (is.na(koppl)) "" else sprintf(
    "WITH cases AS (SELECT DISTINCT LopNr, TRY_CAST(Datum AS INTEGER) AS Datum FROM read_parquet('%s')),
          r AS (SELECT LopNr, Datum, max(IndexAMI_first) AS first_ami, max(IndexAMI_any) AS any_ami
                FROM read_parquet('%s') GROUP BY LopNr, Datum)
     SELECT CASE WHEN r.LopNr IS NULL THEN 'no RIKSHIA registration on the case date'
                 WHEN first_ami = 1 THEN 'first AMI in RIKSHIA'
                 WHEN any_ami = 1 THEN 'AMI, but not the first'
                 ELSE 'registration without AMI code' END AS case_status,
            count(*) AS n
     FROM cases c LEFT JOIN r USING (LopNr, Datum) GROUP BY ALL ORDER BY n DESC", koppl, rikshia_out))

  delay_sql <- function(column) sprintf(
    "SELECT '%s' AS delay, count(%s) AS n_with_value,
            quantile_cont(%s, [0.01, 0.25, 0.5, 0.75, 0.99]) AS q01_q25_q50_q75_q99,
            sum(CASE WHEN %s < 0 THEN 1 ELSE 0 END) AS negative,
            sum(CASE WHEN %s > 4320 THEN 1 ELSE 0 END) AS over_72h
     FROM read_parquet('%s') WHERE is_pci = 1", column, column, column, column, column, procedures_out)
  for (column in c("symptom_to_puncture_min", "ecg_to_puncture_min", "symptom_to_wire_min", "ecg_to_wire_min")) {
    section(paste("F  delay (PCI procedures):", column), procedures_out, c(column, "is_pci"), delay_sql(column))
  }

  report <- c(paste("Registry checks", format(Sys.time(), "%Y-%m-%d %H:%M")), report)
  dir.create(dirname(output_path), recursive = TRUE, showWarnings = FALSE)
  writeLines(report, output_path)
  cat(report, sep = "\n")
  message("\nWritten to ", output_path)
  invisible(report)
}
