# read_manifest.R
#
# Loads and validates registry_manifest.yaml.
# Returns the parsed manifest list. Stops with an error if required fields
# are missing from any registry entry.

library(yaml)

read_manifest <- function(path) {
  manifest <- yaml::read_yaml(path)

  if (is.null(manifest$registries)) {
    stop("Manifest has no 'registries' key: ", path)
  }

  required_fields <- c("full_name", "source_format", "source_subdir", "id_var")

  for (reg in names(manifest$registries)) {
    entry <- manifest$registries[[reg]]
    missing <- setdiff(required_fields, names(entry))
    if (length(missing) > 0) {
      stop("Registry '", reg, "' is missing fields: ",
           paste(missing, collapse = ", "))
    }
    if (!entry$source_format %in% c("sas", "csv")) {
      stop("Registry '", reg, "' has invalid source_format: ",
           entry$source_format)
    }
  }

  manifest
}
