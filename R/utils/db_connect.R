# db_connect.R
#
# DuckDB connection helpers.
# Provides functions to create an in-memory DuckDB connection and
# register Parquet files/directories as virtual tables.

library(duckdb)
library(DBI)
library(here)
library(yaml)

source(here::here("R/utils/registry_paths.R"))

#' Create a DuckDB connection with resource limits. Every connection in this
#' repository is opened here.
#'
#' DuckDB sizes itself from the whole machine, not from the user's share of
#' it: by default it targets about 80% of system RAM and uses every core. On a
#' shared server with a per-user memory cgroup that makes the process hit the
#' cgroup limit and swap before DuckDB's own spilling to disk starts, which
#' can stall the whole machine. The limits are therefore always set here.
#'
#' Each setting is taken from, in order: the environment variable, the
#' `duckdb:` section of config.yaml (machine-specific, not committed), or a
#' conservative default that works on any machine:
#'
#'   memory_limit    DUCKDB_MEMORY_LIMIT / duckdb$memory_limit, default "8GB".
#'                   Keep it well below the memory available to you: R,
#'                   results pulled into R and the editor share it.
#'   threads         DUCKDB_THREADS / duckdb$threads, default 4. Use your
#'                   share of the machine, not parallel::detectCores(), which
#'                   counts all cores whoever is using them.
#'   temp_directory  DUCKDB_TEMP_DIR / duckdb$temp_dir, default a folder in
#'                   R's session temp directory. Where DuckDB spills to disk;
#'                   it should be fast local disk with room to spare.
#'   refused prefixes  duckdb$refuse_temp_under: paths (e.g. network mounts)
#'                   the temp directory may not be under; spilling to a
#'                   network mount under memory pressure can hang a machine.
#'
#' Each connection spills to its own subfolder (user, process id, time),
#' because DuckDB names its spill files the same way in every process: two
#' runs sharing one folder overwrite each other's files. disconnect_duckdb()
#' removes the subfolder.
duckdb_config <- function(config_path = here::here("config.yaml")) {
  if (!file.exists(config_path)) return(list())
  section <- yaml::read_yaml(config_path)$duckdb
  if (is.null(section)) list() else section
}

duckdb_setting <- function(env_var, config_key, default) {
  value <- Sys.getenv(env_var, "")
  if (nzchar(value)) return(value)
  value <- duckdb_config()[[config_key]]
  if (!is.null(value)) return(as.character(value))
  default
}

get_duckdb_con <- function(dbdir = ":memory:",
                           memory_limit = duckdb_setting("DUCKDB_MEMORY_LIMIT", "memory_limit", "8GB"),
                           threads = as.integer(duckdb_setting("DUCKDB_THREADS", "threads", "4")),
                           temp_dir = duckdb_setting("DUCKDB_TEMP_DIR", "temp_dir",
                                                     file.path(tempdir(), "duckdb_tmp")),
                           refuse_temp_under = unlist(duckdb_config()$refuse_temp_under)) {
  normalized_temp <- normalizePath(temp_dir, winslash = "/", mustWork = FALSE)
  for (prefix in refuse_temp_under) {
    if (startsWith(normalized_temp, prefix)) {
      stop("The DuckDB temp directory must be on local disk, not under ", prefix, ": ", temp_dir)
    }
  }
  dir.create(temp_dir, recursive = TRUE, showWarnings = FALSE)
  if (!dir.exists(temp_dir)) {
    stop("Cannot create the DuckDB temp directory ", temp_dir,
         "; set DUCKDB_TEMP_DIR or duckdb$temp_dir in config.yaml to a writable local directory")
  }
  if (is.na(threads) || threads < 1) {
    stop("DuckDB threads must be a positive integer")
  }

  session_dir <- file.path(temp_dir, sprintf(
    "%s_pid%d_%s", Sys.info()[["user"]], Sys.getpid(), format(Sys.time(), "%Y%m%d%H%M%OS3")
  ))
  dir.create(session_dir, showWarnings = FALSE)

  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = dbdir)
  DBI::dbExecute(con, sprintf("SET memory_limit = '%s'", memory_limit))
  DBI::dbExecute(con, sprintf("SET threads = %d", threads))
  DBI::dbExecute(con, sprintf("SET temp_directory = '%s'", session_dir))
  # Rows need not keep their read order unless a query sorts them; this
  # lowers memory use for large exports. Outputs that need an order use
  # ORDER BY.
  DBI::dbExecute(con, "SET preserve_insertion_order = false")
  con
}

#' Write the result of a SELECT to a Parquet file.
#'
#' DuckDB writes to a file on local disk first (the connection's
#' temp_directory) and the finished file is then copied to out_path, so
#' DuckDB never writes directly to a network mount. Row groups are kept small (DUCKDB_ROW_GROUP_SIZE, default 20000
#' rows): DuckDB builds each row group in memory, one per thread, and with
#' wide tables (RIKSHIA has ~860 columns) the default of ~120000 rows per
#' group does not fit under the memory limit.
write_parquet_local <- function(con, select_sql, out_path,
                                row_group_size = as.integer(Sys.getenv("DUCKDB_ROW_GROUP_SIZE", "20000"))) {
  local_dir <- DBI::dbGetQuery(con, "SELECT current_setting('temp_directory') AS d")$d
  local_path <- file.path(local_dir, paste0(basename(out_path), ".", Sys.getpid(), ".writing"))
  on.exit(unlink(local_path), add = TRUE)

  DBI::dbExecute(con, sprintf(
    "COPY (%s) TO '%s' (FORMAT PARQUET, ROW_GROUP_SIZE %d)",
    select_sql, local_path, as.integer(row_group_size)
  ))

  # Copy next to the target, then rename, so a reader never sees half a file.
  partial_path <- paste0(out_path, ".partial")
  if (!file.copy(local_path, partial_path, overwrite = TRUE)) {
    stop("Could not copy ", local_path, " to ", partial_path)
  }
  if (!file.rename(partial_path, out_path)) {
    unlink(partial_path)
    stop("Could not move ", partial_path, " to ", out_path)
  }
  invisible(out_path)
}

#' The limits a connection is running with, for logs and QC notes.
duckdb_settings <- function(con) {
  DBI::dbGetQuery(con, "
    SELECT current_setting('memory_limit') AS memory_limit,
           current_setting('threads') AS threads,
           current_setting('temp_directory') AS temp_directory")
}

#' read_parquet() call for a Parquet file or directory that adds each row's
#' file name and row number (columns filename, file_row_number). Used to
#' compute on narrow keys and read the wide columns once at the end.
read_parquet_with_row_ids <- function(parquet_path) {
  src <- if (grepl("\\.parquet$", parquet_path)) parquet_path else file.path(parquet_path, "*.parquet")
  sprintf("read_parquet('%s', filename = true, file_row_number = true, union_by_name = true)", src)
}

# Notes that a view was registered. Printed through cli, so the note does not
# run into a pipeline's progress line.
report_view <- function(...) {
  text <- paste0(...)
  cli::cli_alert("{text}")
}

# RIKSHIA starts in 1991. An admission date before that is a typing error
# and is treated as missing.
RIKSHIA_FIRST_ADMISSION_DATE <- "1991-01-01"

# SQL for a RIKSHIA admission date column with dates before the start of the
# register set to NULL.
rikshia_admission_date_sql <- function(column = "ADMISSION_DATE") {
  sprintf("CASE WHEN CAST(%1$s AS DATE) >= DATE '%2$s' THEN %1$s END", column, RIKSHIA_FIRST_ADMISSION_DATE)
}

#' Register RIKSHIA as the view "rikshia", with admission dates before the
#' start of the register set to NULL (rikshia_admission_date_sql()). Every
#' module reads RIKSHIA through this view.
register_rikshia <- function(con, parquet_path) {
  src <- if (grepl("\\.parquet$", parquet_path)) parquet_path else paste0(parquet_path, "/*.parquet")
  DBI::dbExecute(con, sprintf(
    "CREATE OR REPLACE VIEW rikshia AS
     SELECT * REPLACE (%s AS ADMISSION_DATE) FROM read_parquet('%s')",
    rikshia_admission_date_sql(), src
  ))
  report_view("Registered view: rikshia (admission dates before ", RIKSHIA_FIRST_ADMISSION_DATE, " set to NULL)")
}

#' Register a Parquet file or directory as a DuckDB view
register_parquet <- function(con, view_name, parquet_path) {
  if (grepl("\\.parquet$", parquet_path) && file.exists(parquet_path)) {
    # Single parquet file
    src <- parquet_path
  } else {
    # Directory of parquet files
    src <- paste0(parquet_path, "/*.parquet")
  }
  query <- sprintf(
    "CREATE OR REPLACE VIEW %s AS SELECT * FROM read_parquet('%s')",
    view_name, src
  )
  DBI::dbExecute(con, query)
  report_view("Registered view: ", view_name)
}

#' Register a directory of year-per-file Parquet files as a DuckDB view,
#' adding an integer `Year` column extracted from the filename.
#'
#' Expects filenames to contain a 4-digit year, e.g. tj_lev_rtb_1995.parquet.
#' The year is taken from the file name only, so digits in the directory path
#' (e.g. a delivery date folder) cannot be mistaken for the year. The same
#' rule applies to register_rtb() and register_lisa().
#' The resulting view has all original columns plus `Year`.
register_parquet_with_year <- function(con, view_name, parquet_dir) {
  src <- paste0(parquet_dir, "/*.parquet")
  query <- sprintf(
    "CREATE OR REPLACE VIEW %s AS
     SELECT *, CAST(regexp_extract(parse_filename(filename), '(\\d{4})', 1) AS INTEGER) AS Year
     FROM read_parquet('%s', filename = true, union_by_name = true)",
    view_name, src
  )
  DBI::dbExecute(con, query)
  report_view("Registered view (with Year): ", view_name)
}

#' SELECT giving one row per key from a source with possible duplicates.
#'
#' SCB's delivery keeps duplicate rows for some persons (mainly after a change
#' of personnummer; SCB technical report 254 985/898 768-7, section 2.3.3).
#' Joining such rows multiplies the cohort rows. For each key, a column keeps
#' its value when the rows agree (missing values ignored) and is set to NA
#' when they disagree, as SCB suggests for conflicting values.
one_row_per_key_sql <- function(source_sql, keys) {
  key_list <- paste(keys, collapse = ", ")
  # Only keys with several rows are aggregated; the rest pass through, so a
  # large table (LISA, all years) is not grouped as a whole.
  sprintf(
    "WITH src AS (%s),
     duplicate_keys AS (SELECT %s FROM src GROUP BY %s HAVING COUNT(*) > 1)
     SELECT * FROM src ANTI JOIN duplicate_keys USING (%s)
     UNION ALL BY NAME
     SELECT %s,
       CASE WHEN MIN(COLUMNS(* EXCLUDE (%s))) IS DISTINCT FROM MAX(COLUMNS(* EXCLUDE (%s)))
            THEN NULL ELSE MIN(COLUMNS(* EXCLUDE (%s))) END
     FROM src SEMI JOIN duplicate_keys USING (%s)
     GROUP BY %s",
    source_sql, key_list, key_list, key_list,
    key_list, key_list, key_list, key_list, key_list, key_list
  )
}

#' Register RTB parquet files as a DuckDB view with a unified Age column.
#'
#' Older RTB files use "Alder", newer ones "Alderslut". This view coalesces
#' both into a single "Alder" column so downstream code never needs to handle
#' the split. Year is extracted from the filename. One row per LopNr and Year
#' (see one_row_per_key_sql()).
register_rtb <- function(con, parquet_dir) {
  src <- paste0(parquet_dir, "/*.parquet")
  rows <- sprintf(
    "SELECT
       LopNr,
       COALESCE(Alderslut, Alder) AS Alder,
       Kon, Civil, Forsamling, Kommun, Lan,
       CAST(regexp_extract(parse_filename(filename), '(\\d{4})', 1) AS INTEGER) AS Year
     FROM read_parquet('%s', filename = true, union_by_name = true)",
    src
  )
  DBI::dbExecute(con, paste("CREATE OR REPLACE VIEW rtb AS", one_row_per_key_sql(rows, c("LopNr", "Year"))))
  report_view("Registered view: rtb (Alder unified from Alder/Alderslut)")
}

#' Register LISA parquet files as a DuckDB view with Year extracted from filename.
#'
#' LISA columns change across years (e.g. DispInk → DispInk04); union_by_name
#' aligns them and fills missing columns with NULL. All original columns are
#' preserved so subprojects can select what they need. One row per LopNr and
#' Year (see one_row_per_key_sql()).
register_lisa <- function(con, parquet_dir) {
  src <- paste0(parquet_dir, "/*.parquet")
  rows <- sprintf(
    "SELECT * EXCLUDE (filename),
            CAST(regexp_extract(parse_filename(filename), '(\\d{4})', 1) AS INTEGER) AS Year
     FROM read_parquet('%s', filename = true, union_by_name = true)",
    src
  )
  DBI::dbExecute(con, paste("CREATE OR REPLACE VIEW lisa AS", one_row_per_key_sql(rows, c("LopNr", "Year"))))
  report_view("Registered view: lisa")
}

#' Register SCB's background table (tj_lev_grunduppg) with one row per LopNr.
#'
#' A person who changed personnummer can have two rows: SenPNr = 1 for the
#' latest personnummer and SenPNr = 0 for the earlier one. The SenPNr = 1 row
#' is used, as SCB suggests; any remaining duplicates follow
#' one_row_per_key_sql(). n_grunduppg_rows is the number of rows the person
#' had. AterPNr (reused personnummer) and FelSenPNr (latest personnummer
#' incorrect or incomplete) are kept so studies can exclude these persons.
register_grunduppg <- function(con, parquet_path) {
  src <- if (grepl("\\.parquet$", parquet_path)) parquet_path else file.path(parquet_path, "*.parquet")
  columns <- DBI::dbGetQuery(con, sprintf("DESCRIBE SELECT * FROM read_parquet('%s')", src))$column_name
  pnr_order <- if ("SenPNr" %in% columns) "SenPNr DESC NULLS LAST" else "LopNr"
  rows <- sprintf(
    "SELECT * EXCLUDE (pnr_rank) FROM (
       SELECT *,
              COUNT(*) OVER (PARTITION BY LopNr) AS n_grunduppg_rows,
              rank() OVER (PARTITION BY LopNr ORDER BY %s) AS pnr_rank
       FROM read_parquet('%s')
     ) WHERE pnr_rank = 1",
    pnr_order, src
  )
  DBI::dbExecute(con, paste("CREATE OR REPLACE VIEW grunduppg AS", one_row_per_key_sql(rows, "LopNr")))
  report_view("Registered view: grunduppg (one row per LopNr)")
}

#' Register LMR (Läkemedelsregistret) parquet directory as a DuckDB view.
#' Selects only the columns needed for drug flag derivation.
register_lmr <- function(con, parquet_dir) {
  src <- paste0(parquet_dir, "/*.parquet")
  query <- sprintf(
    "CREATE OR REPLACE VIEW lmr AS
     SELECT LopNr, ATC, EDATUM
     FROM read_parquet('%s', union_by_name = true)
     WHERE ATC IS NOT NULL AND ATC != ''",
    src
  )
  DBI::dbExecute(con, query)
  report_view("Registered view: lmr")
}

#' Disconnect DuckDB and remove the connection's own spill subfolder.
disconnect_duckdb <- function(con) {
  session_dir <- tryCatch(
    DBI::dbGetQuery(con, "SELECT current_setting('temp_directory') AS d")$d,
    error = function(e) NA_character_
  )
  DBI::dbDisconnect(con, shutdown = TRUE)
  if (!is.na(session_dir) && grepl("_pid[0-9]+_[0-9.]+$", basename(session_dir))) {
    unlink(session_dir, recursive = TRUE)
  }
}
