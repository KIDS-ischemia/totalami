# registry_paths.R
#
# Resolves Parquet locations from registry_manifest.yaml, so that file names
# live in one place. A new delivery with new file names only needs the
# manifest's `tables` stems updated.
#
#   registry_dir(parquet_base, "rtb")                     <parquet>/rtb
#   registry_table_path(parquet_base, "par_sv", "main")   <parquet>/par_sv/<stem>
#                                                         or <stem>.parquet

library(here)

if (!exists("read_manifest", mode = "function")) {
  source(here::here("R/utils/read_manifest.R"))
}

registry_entry <- function(registry, manifest_path = here::here("registry_manifest.yaml")) {
  manifest <- read_manifest(manifest_path)
  entry <- manifest$registries[[registry]]
  if (is.null(entry)) {
    stop("Registry '", registry, "' is not in ", manifest_path)
  }
  entry
}

registry_dir <- function(parquet_base, registry,
                         manifest_path = here::here("registry_manifest.yaml")) {
  file.path(parquet_base, registry_entry(registry, manifest_path)$source_subdir)
}

# File stem of a table, e.g. "ut_r_par_sv_42340_2024".
registry_table_stem <- function(registry, table,
                                manifest_path = here::here("registry_manifest.yaml")) {
  stem <- registry_entry(registry, manifest_path)$tables[[table]]
  if (is.null(stem)) {
    stop("Registry '", registry, "' has no table '", table, "' in ", manifest_path)
  }
  stem
}

# Ingest writes chunked files to <stem>/part-*.parquet and small files to
# <stem>.parquet. Returns whichever exists (the directory if both do), or
# NA when neither exists so callers can decide whether that is an error.
registry_table_path <- function(parquet_base, registry, table,
                                manifest_path = here::here("registry_manifest.yaml"),
                                must_exist = TRUE) {
  stem_path <- file.path(
    registry_dir(parquet_base, registry, manifest_path),
    registry_table_stem(registry, table, manifest_path)
  )
  file_path <- paste0(stem_path, ".parquet")

  if (dir.exists(stem_path)) {
    return(stem_path)
  }
  if (file.exists(file_path)) {
    return(file_path)
  }
  if (must_exist) {
    stop("Parquet table not found for ", registry, "$", table, ": ",
         stem_path, "/ or ", file_path)
  }
  NA_character_
}
