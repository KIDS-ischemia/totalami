# run_ingest.R
#
# Runs the full ingestion pipeline: reads registry_manifest.yaml,
# iterates over all registries, and converts source files to Parquet.
#
# Usage:
#   source("R/ingest/run_ingest.R")
#   run_ingest()                           # all registries
#   run_ingest(only = c("swedeheart"))     # just one
#   run_ingest(only = c("swedeheart", "dors"))

library(yaml)
library(here)
library(cli)

source(here("R/ingest/convert_to_parquet.R"))
source(here("R/utils/read_manifest.R"))

run_ingest <- function(only = NULL, overwrite = FALSE) {
  cfg      <- yaml::read_yaml(here("config.yaml"))
  manifest <- read_manifest(here("registry_manifest.yaml"))

  clean_path <- function(path) gsub("/+", "/", path)

  regs <- names(manifest$registries)
  if (!is.null(only)) {
    unknown <- setdiff(only, regs)
    if (length(unknown) > 0) {
      stop("Unknown registries: ", paste(unknown, collapse = ", "))
    }
    regs <- only
  }

  cli_h1("Ingesting {length(regs)} registr{?y/ies}")

  for (i in seq_along(regs)) {
    reg   <- regs[i]
    entry <- manifest$registries[[reg]]
    source_dir  <- clean_path(file.path(cfg$paths$raw, entry$source_subdir))
    parquet_dir <- clean_path(file.path(cfg$paths$parquet, entry$source_subdir))

    # For large_file registries, use larger chunks to reduce overhead
    chunk_sz <- if (isTRUE(entry$large_file)) 10000000L else NULL

    # Encoding override for SAS files with non-UTF-8 text (e.g. Latin-1)
    enc <- entry$encoding  # NULL if not set

    cli_h2("[{i}/{length(regs)}] {entry$full_name} ({reg})")
    t0 <- Sys.time()
    convert_to_parquet(source_dir, parquet_dir, entry$source_format,
                       overwrite = overwrite, chunk_size = chunk_sz,
                       encoding = enc)
    elapsed <- as.numeric(difftime(Sys.time(), t0, units = "secs"))
    elapsed_fmt <- if (elapsed < 60) sprintf("%.1fs", elapsed)
                   else if (elapsed < 3600) sprintf("%.1fmin", elapsed / 60)
                   else sprintf("%.1fh", elapsed / 3600)
    cli_alert_info("{reg} finished in {elapsed_fmt}")
  }

  cli_alert_success("Ingestion complete")
}
