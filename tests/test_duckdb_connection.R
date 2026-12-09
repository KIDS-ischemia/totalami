source("R/utils/db_connect.R")

# Every connection gets the memory, thread and temp-directory limits, and the
# environment variables override the defaults.
check_duckdb_connection <- function() {
  temp_dir <- file.path(tempdir(), "duckdb_limits_test")
  old <- Sys.getenv(c("DUCKDB_MEMORY_LIMIT", "DUCKDB_THREADS", "DUCKDB_TEMP_DIR"), unset = NA)
  on.exit({
    for (name in names(old)) {
      if (is.na(old[[name]])) Sys.unsetenv(name) else do.call(Sys.setenv, stats::setNames(list(old[[name]]), name))
    }
  }, add = TRUE)
  Sys.setenv(DUCKDB_MEMORY_LIMIT = "3GB", DUCKDB_THREADS = "2", DUCKDB_TEMP_DIR = temp_dir)

  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)
  settings <- duckdb_settings(con)

  stopifnot(
    settings$memory_limit %in% c("2.7 GiB", "2.7GiB", "3.0 GB", "3GB"),
    settings$threads == "2",
    # Each connection spills to its own subfolder of DUCKDB_TEMP_DIR.
    normalizePath(dirname(settings$temp_directory)) == normalizePath(temp_dir),
    dir.exists(settings$temp_directory),
    settings$temp_directory != duckdb_settings(other <- get_duckdb_con())$temp_directory,
    { disconnect_duckdb(other); TRUE },
    inherits(try(get_duckdb_con(temp_dir = "/mnt/network/tmp", refuse_temp_under = "/mnt/network"), silent = TRUE), "try-error"),
    inherits(try(get_duckdb_con(threads = NA_integer_, temp_dir = temp_dir), silent = TRUE), "try-error")
  )
}

check_duckdb_connection()

# The spill subfolder is removed when the connection is closed.
check_spill_folder_removed <- function() {
  con <- get_duckdb_con(temp_dir = file.path(tempdir(), "duckdb_cleanup_test"))
  folder <- duckdb_settings(con)$temp_directory
  stopifnot(dir.exists(folder))
  disconnect_duckdb(con)
  stopifnot(!dir.exists(folder))
}

check_spill_folder_removed()

# The duckdb: section of a config file is read; a missing file gives no settings.
check_duckdb_config <- function() {
  path <- tempfile(fileext = ".yaml")
  writeLines(c(
    "paths:", "  parquet: /x",
    "duckdb:", "  memory_limit: \"20GB\"", "  threads: 12", "  refuse_temp_under: [\"/mnt/network\"]"
  ), path)
  config <- duckdb_config(path)
  stopifnot(
    identical(config$memory_limit, "20GB"),
    identical(as.integer(config$threads), 12L),
    identical(unlist(config$refuse_temp_under), "/mnt/network"),
    identical(duckdb_config(tempfile()), list())
  )
}

check_duckdb_config()
message("DuckDB connection limit checks passed")
