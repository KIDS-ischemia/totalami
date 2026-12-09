# convert_to_parquet.R
#
# Generic SAS/CSV → Parquet converter.
# Reads source files using haven (SAS) or readr (CSV) and writes Parquet
# via arrow::write_parquet(). Handles single files and multi-file directories.
#
# Large SAS files are read in chunks to avoid blowing up memory.
# Existing parquet files are skipped unless overwrite = TRUE.
#
# Usage:
#   convert_to_parquet(source_dir, parquet_dir, format = "sas")

library(arrow)
library(haven)
library(here)
library(cli)

normalize_path <- function(path) {
  gsub("/+", "/", path)
}

#' Format elapsed time as human-readable string
format_elapsed <- function(start) {
  secs <- as.numeric(difftime(Sys.time(), start, units = "secs"))
  if (secs < 60) return(sprintf("%.1fs", secs))
  if (secs < 3600) return(sprintf("%.1fmin", secs / 60))
  sprintf("%.1fh", secs / 3600)
}

#' Strip haven labelled attributes so Arrow gets plain R types
strip_haven_labels <- function(df) {
  for (col in names(df)) {
    if (inherits(df[[col]], "haven_labelled")) {
      df[[col]] <- as.vector(df[[col]])
    }
  }
  df
}

#' Convert a single SAS file to Parquet, reading in chunks for large files.
#' Each chunk is written as a separate parquet file in out_dir/.
convert_sas_chunked <- function(sas_path, out_dir, chunk_size = 500000L,
                                encoding = NULL) {
  t0 <- Sys.time()
  chunk_i  <- 1L
  offset   <- 0L
  total    <- 0L

  repeat {
    t_chunk <- Sys.time()
    chunk <- haven::read_sas(sas_path, skip = offset, n_max = chunk_size,
                             encoding = encoding)
    if (nrow(chunk) == 0L) break

    chunk <- strip_haven_labels(chunk)
    chunk_name <- sprintf("part-%04d.parquet", chunk_i)
    arrow::write_parquet(chunk, file.path(out_dir, chunk_name))

    total   <- total + nrow(chunk)
    offset  <- offset + nrow(chunk)
    chunk_elapsed <- format_elapsed(t_chunk)
    total_elapsed <- format_elapsed(t0)
    cli_alert_info("Chunk {chunk_i}: {nrow(chunk)} rows ({chunk_elapsed}) | cumulative: {total} rows ({total_elapsed})")
    chunk_i <- chunk_i + 1L
  }

  elapsed <- format_elapsed(t0)
  cli_alert_success("{.file {basename(sas_path)}}: {total} rows in {chunk_i - 1L} chunk(s) [{elapsed}]")

  # Write success marker
  writeLines(format(Sys.time(), "%Y-%m-%d %H:%M:%S"), file.path(out_dir, ".ingest_complete"))
}

convert_to_parquet <- function(source_dir, parquet_dir, format = "sas",
                               overwrite = FALSE, chunk_size = NULL,
                               encoding = NULL) {
  source_dir <- normalize_path(source_dir)
  parquet_dir <- normalize_path(parquet_dir)

  # Use default chunk size if not provided
  if (is.null(chunk_size)) chunk_size <- 10000000L

  if (!dir.exists(source_dir)) {
    stop("Source directory does not exist: ", source_dir)
  }

  dir.create(parquet_dir, recursive = TRUE, showWarnings = FALSE)

  if (format == "sas") {
    files <- list.files(source_dir, pattern = "\\.sas7bdat$",
                        full.names = TRUE, recursive = TRUE)
    cli_alert_info("{length(files)} SAS file{?s} found")
    for (fi in seq_along(files)) {
      f    <- files[fi]
      stem     <- sub("\\.sas7bdat$", "", basename(f))
      out_file <- file.path(parquet_dir, paste0(stem, ".parquet"))
      out_subdir <- file.path(parquet_dir, stem)
      marker_file <- file.path(parquet_dir, paste0(stem, ".ingest_complete"))
      marker_subdir <- file.path(out_subdir, ".ingest_complete")

      # Skip if already successfully ingested (check for marker file)
      if (!overwrite && (file.exists(marker_file) || file.exists(marker_subdir))) {
        cli_alert_warning("[{fi}/{length(files)}] Skipping {.file {basename(f)}} (already ingested)")
        next
      }

      # Decide: chunk large files, read small ones in one go.
      # Some filesystems can return NA for file.size(); in that case,
      # default to chunked ingestion instead of skipping the file.
      file_mb <- file.size(f) / 1024^2
      use_chunked <- is.na(file_mb) || file_mb > 500

      t0 <- Sys.time()
      if (use_chunked) {
        if (is.na(file_mb)) {
          cli_alert_warning("[{fi}/{length(files)}] File size unavailable for {.file {basename(f)}}; using chunked read")
        } else {
          cli_alert_info("[{fi}/{length(files)}] Chunked read: {.file {basename(f)}} ({round(file_mb)} MB)")
        }
        dir.create(out_subdir, recursive = TRUE, showWarnings = FALSE)
        convert_sas_chunked(f, out_subdir, chunk_size = chunk_size,
                            encoding = encoding)
        # Also write a root-level marker so completion is easy to spot
        writeLines(format(Sys.time(), "%Y-%m-%d %H:%M:%S"), marker_file)
      } else {
        cli_alert_info("[{fi}/{length(files)}] Reading {.file {basename(f)}} ({round(file_mb)} MB)")
        df <- haven::read_sas(f, encoding = encoding)
        df <- strip_haven_labels(df)
        arrow::write_parquet(df, out_file)
        # Write success marker
        writeLines(format(Sys.time(), "%Y-%m-%d %H:%M:%S"), marker_file)
        elapsed <- format_elapsed(t0)
        cli_alert_success("Converted {.file {basename(f)}} [{elapsed}]")
      }
    }

  } else if (format == "csv") {
    files <- list.files(source_dir, pattern = "\\.csv$",
                        full.names = TRUE, recursive = TRUE)
    for (f in files) {
      out_name <- sub("\\.csv$", ".parquet", basename(f))
      out_file <- file.path(parquet_dir, out_name)
      marker_file <- file.path(parquet_dir, sub("\\.csv$", ".ingest_complete", basename(f)))

      if (!overwrite && file.exists(marker_file)) {
        cli_alert_warning("Skipping {.file {basename(f)}} (already ingested)")
        next
      }

      t0 <- Sys.time()
      df <- arrow::read_csv_arrow(f)
      arrow::write_parquet(df, out_file)
      # Write success marker
      writeLines(format(Sys.time(), "%Y-%m-%d %H:%M:%S"), marker_file)
      elapsed <- format_elapsed(t0)
      cli_alert_success("Converted {.file {basename(f)}} [{elapsed}]")
    }

  } else {
    stop("Unknown format: ", format, ". Use 'sas' or 'csv'.")
  }

  cli_alert_success("Done. Parquet files in {.path {parquet_dir}}")
}
