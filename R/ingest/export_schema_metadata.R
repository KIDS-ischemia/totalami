# Export source and Parquet schemas without reading data rows.
#
# Usage:
#   Rscript R/ingest/export_schema_metadata.R
#   source("R/ingest/export_schema_metadata.R")
#   export_registry_schema(only = c("rikshia", "par_sv"))

relative_file_path <- function(root, file) {
  normalized_root <- normalizePath(root, winslash = "/", mustWork = TRUE)
  normalized_file <- normalizePath(file, winslash = "/", mustWork = TRUE)
  substring(normalized_file, nchar(normalized_root) + 2L)
}

schema_rows <- function(registry, full_name, source_format, source_dir,
                        source_file, encoding = NULL) {
  if (source_format == "sas") {
    columns <- haven::read_sas(source_file, n_max = 0L, encoding = encoding)
    column_names <- names(columns)
    storage_types <- vapply(columns, typeof, character(1))
    r_classes <- vapply(
      columns, function(x) paste(class(x), collapse = "/"),
      character(1)
    )
    column_labels <- vapply(columns, function(x) {
      label <- attr(x, "label", exact = TRUE)
      if (is.null(label)) "" else as.character(label)[1]
    }, character(1))
    value_labels <- vapply(columns, function(x) {
      labels <- attr(x, "labels", exact = TRUE)
      if (is.null(labels)) "" else paste(capture.output(dput(labels)), collapse = "")
    }, character(1))
  } else {
    header <- utils::read.csv(source_file,
      nrows = 0L, check.names = FALSE,
      stringsAsFactors = FALSE
    )
    column_names <- names(header)
    storage_types <- rep(NA_character_, length(column_names))
    r_classes <- rep(NA_character_, length(column_names))
    column_labels <- rep("", length(column_names))
    value_labels <- rep("", length(column_names))
  }

  data.frame(
    stage = "source",
    registry = registry,
    registry_name = full_name,
    source_format = source_format,
    source_file = relative_file_path(source_dir, source_file),
    table_name = tools::file_path_sans_ext(basename(source_file)),
    column_name = column_names,
    storage_type = storage_types,
    r_class = r_classes,
    column_label = column_labels,
    value_labels = value_labels,
    stringsAsFactors = FALSE,
    check.names = FALSE
  )
}

parquet_schema_rows <- function(registry, full_name, parquet_dir,
                                parquet_file) {
  reader <- arrow::ParquetFileReader$create(parquet_file)
  parquet_schema <- reader$GetSchema()
  fields <- parquet_schema$fields
  column_names <- vapply(fields, function(field) field$name, character(1))
  storage_types <- vapply(
    fields,
    function(field) field$type$ToString(),
    character(1)
  )

  basename_no_ext <- tools::file_path_sans_ext(basename(parquet_file))
  is_chunk <- grepl("^part-[0-9]+$", basename_no_ext)
  table_name <- if (is_chunk) basename(dirname(parquet_file)) else basename_no_ext

  data.frame(
    stage = "parquet",
    registry = registry,
    registry_name = full_name,
    source_format = "parquet",
    source_file = relative_file_path(parquet_dir, parquet_file),
    table_name = table_name,
    column_name = column_names,
    storage_type = storage_types,
    r_class = NA_character_,
    column_label = "",
    value_labels = "",
    stringsAsFactors = FALSE,
    check.names = FALSE
  )
}

export_registry_schema <- function(
  only = NULL,
  config_path = here::here("config.yaml"),
  manifest_path = here::here("registry_manifest.yaml"),
  output_path = here::here("resources/metadata/registry_schema.csv"),
  include_parquet = TRUE
) {
  cfg <- yaml::read_yaml(config_path)
  manifest <- yaml::read_yaml(manifest_path)
  if (is.null(manifest$registries)) {
    stop("Manifest has no 'registries' key: ", manifest_path)
  }
  registry_names <- names(manifest$registries)
  valid_formats <- vapply(manifest$registries, function(entry) {
    !is.null(entry$source_format) && entry$source_format %in% c("sas", "csv")
  }, logical(1))
  if (any(!valid_formats)) {
    stop(
      "Manifest contains registries with missing or unsupported source_format: ",
      paste(names(valid_formats)[!valid_formats], collapse = ", ")
    )
  }

  if (!is.null(only)) {
    unknown <- setdiff(only, registry_names)
    if (length(unknown) > 0L) {
      stop("Unknown registries: ", paste(unknown, collapse = ", "))
    }
    registry_names <- only
  }

  all_rows <- list()
  for (registry_i in seq_along(registry_names)) {
    registry <- registry_names[registry_i]
    entry <- manifest$registries[[registry]]
    message(sprintf(
      "\nRegistry %d/%d: %s", registry_i,
      length(registry_names), registry
    ))
    source_dir <- normalizePath(
      file.path(cfg$paths$raw, entry$source_subdir),
      winslash = "/", mustWork = FALSE
    )

    if (!dir.exists(source_dir)) {
      warning("Source directory not found for registry '", registry,
        "'; skipping source schemas.",
        call. = FALSE
      )
    } else {
      pattern <- if (entry$source_format == "sas") "\\.sas7bdat$" else "\\.csv$"
      source_files <- list.files(source_dir,
        pattern = pattern, full.names = TRUE,
        recursive = TRUE, ignore.case = TRUE
      )

      if (length(source_files) == 0L) {
        warning("No source files found for registry '", registry,
          "'; skipping source schemas.",
          call. = FALSE
        )
      } else {
        for (source_i in seq_along(source_files)) {
          source_file <- source_files[source_i]
          message(sprintf(
            "  Source schema %d/%d: %s", source_i,
            length(source_files), basename(source_file)
          ))
          all_rows[[length(all_rows) + 1L]] <- schema_rows(
            registry = registry,
            full_name = entry$full_name,
            source_format = entry$source_format,
            source_dir = source_dir,
            source_file = source_file,
            encoding = entry$encoding
          )
        }
      }
    }

    if (include_parquet) {
      parquet_dir <- normalizePath(
        file.path(cfg$paths$parquet, entry$source_subdir),
        winslash = "/", mustWork = FALSE
      )

      if (!dir.exists(parquet_dir)) {
        warning("Parquet directory not found for registry '", registry,
          "'; skipping Parquet schemas.",
          call. = FALSE
        )
      } else {
        parquet_files <- list.files(
          parquet_dir,
          pattern = "\\.parquet$",
          full.names = TRUE,
          recursive = TRUE,
          ignore.case = TRUE
        )

        if (length(parquet_files) == 0L) {
          warning("No Parquet files found for registry '", registry,
            "'; skipping Parquet schemas.",
            call. = FALSE
          )
        } else {
          for (parquet_i in seq_along(parquet_files)) {
            parquet_file <- parquet_files[parquet_i]
            message(sprintf(
              "  Parquet schema %d/%d: %s", parquet_i,
              length(parquet_files), basename(parquet_file)
            ))
            all_rows[[length(all_rows) + 1L]] <- parquet_schema_rows(
              registry = registry,
              full_name = entry$full_name,
              parquet_dir = parquet_dir,
              parquet_file = parquet_file
            )
          }
        }
      }
    }
  }

  if (length(all_rows) == 0L) {
    stop("No source schemas were found; no catalog was written.")
  }

  dir.create(dirname(output_path), recursive = TRUE, showWarnings = FALSE)
  schema <- do.call(rbind, all_rows)
  utils::write.csv(schema, output_path,
    row.names = FALSE, na = "",
    fileEncoding = "UTF-8"
  )
  message(
    "Wrote schema catalog: ", output_path,
    " (", nrow(schema), " columns)"
  )
  invisible(schema)
}

if (sys.nframe() == 0L) {
  export_registry_schema()
}
