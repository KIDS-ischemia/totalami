# code_masking.R
#
# Which masking rules apply to the parquet files. Socialstyrelsen masks
# diagnosis, drug and operation codes differently in each delivery; the rules
# of the delivery in use are named by the top-level `code_masking` entry in
# registry_manifest.yaml (e.g. "resources/code_masking_v4.csv").
#
#   active_masking_path()   absolute path to the rules file, or NA when the
#                           manifest has no code_masking entry (then no code
#                           is treated as masked)

library(here)

if (!exists("read_manifest", mode = "function")) {
  source(here::here("R/utils/read_manifest.R"))
}

active_masking_path <- function(manifest_path = here::here("registry_manifest.yaml")) {
  manifest <- read_manifest(manifest_path)
  entry <- manifest$code_masking
  if (is.null(entry) || is.na(entry) || !nzchar(entry)) {
    return(NA_character_)
  }
  path <- here::here(entry)
  if (!file.exists(path)) {
    stop("code_masking in ", manifest_path, " names a file that does not exist: ", path)
  }
  path
}
