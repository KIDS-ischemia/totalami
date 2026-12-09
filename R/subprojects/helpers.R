# helpers.R
#
# Shared helpers for subproject pipelines.

library(here)
library(yaml)

load_cfg <- function() {
  yaml::read_yaml(here::here("config.yaml"))
}

subproject_paths <- function(cfg, project_name) {
  root <- file.path(cfg$paths$derived, "subprojects", project_name)
  list(
    root = root,
    base = file.path(root, "base"),
    variables = file.path(root, "variables"),
    qc = file.path(root, "qc")
  )
}

ensure_subproject_dirs <- function(paths) {
  for (p in unlist(paths, use.names = FALSE)) {
    dir.create(p, recursive = TRUE, showWarnings = FALSE)
  }
}

write_qc_note <- function(paths, filename, lines) {
  out <- file.path(paths$qc, filename)
  writeLines(lines, out)
  invisible(out)
}
