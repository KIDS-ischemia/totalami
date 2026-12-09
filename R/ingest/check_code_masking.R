# check_code_masking.R
#
# Checks the code lists in resources/variable_definitions_*.csv against the
# codes Socialstyrelsen masked in the delivery. For v4 (specification
# 29065_2020) diagnosis, drug and operation codes in PAR, DORS and LMR were
# kept in full, truncated to fewer characters, or blanked, depending on the
# code. The v4 rules are in resources/code_masking_v4.csv; the next delivery
# needs its own file.
#
# Each code in a definition is classified as
#   ok         the delivery keeps enough of the code for it to match
#   truncated  the delivery keeps fewer characters than the code has, so the
#              code can never match (N185 is delivered as N18)
#   blanked    the delivery blanks the code (no rule keeps it)
#
# Masking rules (one row per rule): code_system (icd10, icd9, atc, kva,
# kop), from, to, match, level, precedence, source. match "prefix": the code
# starts with `from`. match "range": the code's first nchar(from) characters
# lie between `from` and `to` (inclusive). level: "full" or the number of
# characters kept. Rules are tried in order of precedence (1 before 2), so
# the most specific rule wins (ATC A02 and A10 before other A). The ICD-9
# rules also apply to ICD-8.
#
# Patterns are expanded into concrete codes: alternatives separated by |,
# character classes like [0-4], [89], [02-7] and [C-L]; commas, dots and
# spaces are removed. Other regex syntax stops the check.
#
# Only ICD-9 and ICD-10 are checked: PAR inpatient starts in 1987 in v4, so
# the ICD-7 and ICD-8 patterns (Charlson) are never used.
#
# The rules file in use is named by `code_masking` in registry_manifest.yaml
# (active_masking_path() in R/utils/code_masking.R).
#
# Usage:
#   source("R/ingest/check_code_masking.R")
#   problems <- check_code_masking()
#   availability <- variable_availability()   # status per kom/Charlson flag
#
# Writes resources/metadata/code_masking_check.csv with one row per code
# that is truncated or blanked: file, variable, pattern, code, code_system,
# status, kept_as (what the delivery keeps of a truncated code). Also writes
# resources/metadata/variable_availability.csv (see variable_availability()
# below). The file can be sourced as a library: the check only runs when the
# file is run as a script.

library(here)

if (!exists("active_masking_path", mode = "function")) {
  source(here::here("R/utils/code_masking.R"))
}

# Expand a character class such as "02-7" into c("0", "2", ..., "7").
expand_character_class <- function(class_text) {
  chars <- strsplit(class_text, "")[[1]]
  out <- character(0)
  i <- 1
  while (i <= length(chars)) {
    if (i + 2 <= length(chars) && chars[i + 1] == "-") {
      range_codes <- seq(utf8ToInt(chars[i]), utf8ToInt(chars[i + 2]))
      out <- c(out, intToUtf8(range_codes, multiple = TRUE))
      i <- i + 3
    } else {
      out <- c(out, chars[i])
      i <- i + 1
    }
  }
  out
}

# Expand one alternative ("C4[5-9]") into concrete codes, one class at a time.
expand_alternative <- function(alternative) {
  class_position <- regexpr("\\[[^]]*\\]", alternative)
  if (class_position == -1) {
    return(alternative)
  }
  class_end <- class_position + attr(class_position, "match.length") - 1
  before <- substr(alternative, 1, class_position - 1)
  inside <- substr(alternative, class_position + 1, class_end - 1)
  after <- substr(alternative, class_end + 1, nchar(alternative))
  expanded <- paste0(before, expand_character_class(inside), after)
  unlist(lapply(expanded, expand_alternative))
}

# Expand a pattern ("E1[0-4]|O244") into concrete codes.
expand_code_pattern <- function(pattern) {
  pattern <- toupper(gsub("[,. ]", "", pattern))
  codes <- unlist(lapply(strsplit(pattern, "|", fixed = TRUE)[[1]], expand_alternative))
  codes <- codes[codes != ""]
  unsupported <- codes[grepl("[^A-Z0-9]", codes)]
  if (length(unsupported) > 0) {
    stop("Pattern not supported by check_code_masking(): ", pattern)
  }
  codes
}

# ICD version of a code in a column that mixes ICD-9 and ICD-10. ICD-10 is a
# letter and two digits; codes of digits only are ICD-9 (or ICD-8). Swedish
# ICD-9 V-codes (V42A) are a V, two digits and a letter.
icd_version <- function(code) {
  if (grepl("^V[0-9]{2}[A-Z]", code)) {
    return("icd9")
  }
  if (grepl("^[A-Z][0-9]{2}", code)) {
    return("icd10")
  }
  "icd9"
}

# Code system of an operation code in a column that mixes KVÅ (from 1997)
# and the older KOP codes. KOP codes are digits only (3065) or a V and four
# digits (V9200); KVÅ codes start with letters (FNG02, and VC.. in chapter V).
operation_code_system <- function(code) {
  if (grepl("^V?[0-9]+$", code)) {
    return("kop")
  }
  "kva"
}

# Status of one code under the masking rules (sorted by precedence).
classify_masked_code <- function(code, code_system, rules) {
  system_rules <- rules[rules$code_system == code_system, ]
  for (r in seq_len(nrow(system_rules))) {
    rule <- system_rules[r, ]
    if (rule$match == "prefix") {
      applies <- startsWith(code, rule$from)
    } else {
      n <- nchar(rule$from)
      lead <- substr(code, 1, n)
      applies <- nchar(code) >= n && lead >= rule$from && lead <= rule$to
    }
    if (!applies) next

    if (rule$level == "full" || nchar(code) <= as.integer(rule$level)) {
      return(list(status = "ok", kept_as = code))
    }
    return(list(status = "truncated", kept_as = substr(code, 1, as.integer(rule$level))))
  }
  list(status = "blanked", kept_as = NA_character_)
}

read_definition_file <- function(resources_dir, file) {
  path <- file.path(resources_dir, file)
  if (!file.exists(path)) {
    return(NULL)
  }
  utils::read.csv(path, colClasses = "character", na.strings = character())
}

# Patterns of the comorbidity (kom) definitions. A variable can have several
# rows (diagnosis and operation codes).
kom_patterns <- function(defs, file) {
  data.frame(
    file = file, variable = defs$variable_name, pattern = defs$pattern,
    code_system = ifelse(defs$source == "par_operation", "operation", "icd")
  )
}

# Patterns of the Charlson definitions. Only ICD-9 and ICD-10: PAR inpatient
# starts in 1987, so the ICD-7 and ICD-8 lists are never used. Empty
# patterns (read as "" or NA) are dropped.
charlson_patterns <- function(defs, file) {
  patterns <- rbind(
    data.frame(file = file, variable = defs$variable_name,
               pattern = defs$icd10_pattern, code_system = "icd10"),
    data.frame(file = file, variable = defs$variable_name,
               pattern = defs$icd9_pattern, code_system = "icd9")
  )
  patterns[!is.na(patterns$pattern) & patterns$pattern != "", ]
}

# One row per (file, variable, pattern) with the code system of the
# pattern's column. "icd" means ICD-9 and ICD-10 mixed, "operation" means
# KVÅ and KOP mixed (both decided per code).
definition_patterns <- function(resources_dir) {
  rows <- list()
  add <- function(file, variable, pattern, code_system) {
    rows[[length(rows) + 1]] <<- data.frame(
      file = file, variable = variable, pattern = pattern, code_system = code_system
    )
  }

  defs <- read_definition_file(resources_dir, "variable_definitions_kom.csv")
  if (!is.null(defs)) rows[[length(rows) + 1]] <- kom_patterns(defs, "variable_definitions_kom.csv")

  defs <- read_definition_file(resources_dir, "variable_definitions_charlson.csv")
  if (!is.null(defs)) {
    rows[[length(rows) + 1]] <- charlson_patterns(defs, "variable_definitions_charlson.csv")
  }

  defs <- read_definition_file(resources_dir, "variable_definitions_atc.csv")
  if (!is.null(defs)) add("variable_definitions_atc.csv", defs$variable_name, defs$atc_pattern, "atc")

  defs <- read_definition_file(resources_dir, "variable_definitions_dm_htn.csv")
  if (!is.null(defs)) {
    add("variable_definitions_dm_htn.csv", defs$column_name, defs$pattern,
        ifelse(defs$source == "lmr", "atc", "icd"))
  }

  defs <- read_definition_file(resources_dir, "variable_definitions_outcomes.csv")
  if (!is.null(defs)) add("variable_definitions_outcomes.csv", defs$column_name, defs$pattern, "icd")

  defs <- read_definition_file(resources_dir, "variable_definitions_prior_coronary.csv")
  if (!is.null(defs)) {
    add("variable_definitions_prior_coronary.csv", defs$variable_name, defs$pattern,
        ifelse(defs$source == "par_operation", "kva", "icd"))
  }

  patterns <- do.call(rbind, rows)
  patterns[patterns$pattern != "", ]
}

# Masking rules sorted by precedence, or NULL when masking_path is NULL or NA
# (no masking: every code counts as ok).
read_masking_rules <- function(masking_path) {
  if (is.null(masking_path) || is.na(masking_path)) {
    return(NULL)
  }
  rules <- utils::read.csv(masking_path, colClasses = "character", na.strings = character())
  rules[order(as.integer(rules$precedence)), ]
}

# Every code of every pattern with its status: one row per (pattern, code).
classify_pattern_codes <- function(patterns, rules) {
  results <- list()
  for (i in seq_len(nrow(patterns))) {
    for (code in expand_code_pattern(patterns$pattern[i])) {
      code_system <- patterns$code_system[i]
      if (code_system == "icd") code_system <- icd_version(code)
      if (code_system == "operation") code_system <- operation_code_system(code)
      if (is.null(rules)) {
        masked <- list(status = "ok", kept_as = code)
      } else {
        masked <- classify_masked_code(code, code_system, rules)
      }
      results[[length(results) + 1]] <- data.frame(
        file = patterns$file[i], variable = patterns$variable[i],
        pattern = patterns$pattern[i], code = code, code_system = code_system,
        status = masked$status, kept_as = masked$kept_as
      )
    }
  }
  do.call(rbind, results)
}

check_code_masking <- function(
  masking_path = active_masking_path(),
  resources_dir = here::here("resources"),
  output_path = file.path(resources_dir, "metadata", "code_masking_check.csv"),
  availability_path = file.path(resources_dir, "metadata", "variable_availability.csv")
) {
  if (is.null(masking_path) || is.na(masking_path)) {
    stop("No masking rules: set code_masking in registry_manifest.yaml or pass masking_path")
  }
  rules <- read_masking_rules(masking_path)
  patterns <- definition_patterns(resources_dir)

  results <- classify_pattern_codes(patterns, rules)
  problems <- results[results$status != "ok", ]
  rownames(problems) <- NULL

  dir.create(dirname(output_path), recursive = TRUE, showWarnings = FALSE)
  utils::write.csv(problems, output_path, row.names = FALSE, na = "")

  # Per-variable status of the comorbidity and Charlson flags.
  availability <- variable_availability(masking_path = masking_path, resources_dir = resources_dir)
  dir.create(dirname(availability_path), recursive = TRUE, showWarnings = FALSE)
  utils::write.csv(availability, availability_path, row.names = FALSE, na = "")

  message(sprintf(
    "Checked %d codes in %d patterns against %s: %d ok, %d truncated, %d blanked.",
    nrow(results), nrow(patterns), basename(masking_path),
    sum(results$status == "ok"), sum(results$status == "truncated"),
    sum(results$status == "blanked")
  ))
  message("ICD-7 and ICD-8 patterns are not checked: PAR inpatient starts in 1987 in v4.")
  message("Report: ", output_path)
  message("Variable availability: ", availability_path)

  invisible(problems)
}

# ── Availability of the comorbidity and Charlson flags ────────────────────
#
# A flag can only find the codes the delivery keeps. Per variable, over all
# its codes (all rows of a kom variable; the ICD-9 and ICD-10 lists of a
# Charlson condition):
#   available    every code ok
#   partial      some codes ok, some truncated or blanked: the flag is kept
#                as 0/1 but undercounts
#   unavailable  no code ok: the flag cannot be identified in this delivery
#                and is set to NA by add_kom_flags() and add_charlson_index()
#                (0 would say that nobody has the condition)
# The status follows the masking rules of the delivery (registry_manifest.yaml,
# code_masking), so a less-masked delivery brings variables back without code
# changes.

# Short text of the lost codes: "E00, E01, N185 (as N18)", at most 12 codes.
lost_codes_text <- function(codes) {
  lost <- codes[codes$status != "ok", ]
  if (nrow(lost) == 0) {
    return("")
  }
  labels <- ifelse(lost$status == "truncated", paste0(lost$code, " (as ", lost$kept_as, ")"), lost$code)
  if (length(labels) > 12) {
    return(paste0(paste(labels[1:12], collapse = ", "), " and ", length(labels) - 12, " more"))
  }
  paste(labels, collapse = ", ")
}

# Availability of one definitions file. definition_set is "kom" or "charlson".
# variable is the output column: kom_* as defined, Charlson as CCI_<name>.
# role is "helper" for Charlson liver_special, which is used for severe liver
# disease but is not a column of its own.
definition_availability <- function(definition_set, defs_path, masking_path = active_masking_path()) {
  defs <- utils::read.csv(defs_path, colClasses = "character", na.strings = character())
  if (definition_set == "kom") {
    patterns <- kom_patterns(defs, basename(defs_path))
  } else if (definition_set == "charlson") {
    patterns <- charlson_patterns(defs, basename(defs_path))
  } else {
    stop("definition_set must be kom or charlson: ", definition_set)
  }
  codes <- classify_pattern_codes(patterns, read_masking_rules(masking_path))
  # A code listed twice for a variable counts once.
  codes <- codes[!duplicated(codes[c("variable", "code", "code_system")]), ]

  out <- list()
  for (variable in unique(patterns$variable)) {
    variable_codes <- codes[codes$variable == variable, ]
    n_codes <- nrow(variable_codes)
    n_lost <- sum(variable_codes$status != "ok")
    status <- "partial"
    if (n_lost == 0) status <- "available"
    if (n_codes > 0 && n_lost == n_codes) status <- "unavailable"

    column <- variable
    role <- "flag"
    if (definition_set == "charlson") {
      column <- paste0("CCI_", variable)
      if (variable == "liver_special") role <- "helper"
    }
    out[[length(out) + 1]] <- data.frame(
      definitions = definition_set, variable = column, role = role, status = status,
      n_codes = n_codes, n_lost = n_lost, lost_codes = lost_codes_text(variable_codes)
    )
  }
  do.call(rbind, out)
}

# Availability of every comorbidity and Charlson variable under the masking
# rules (default: the delivery named in registry_manifest.yaml). With
# masking_path NULL or NA every variable is available.
variable_availability <- function(definitions = c("kom", "charlson"),
                                  masking_path = active_masking_path(),
                                  resources_dir = here::here("resources")) {
  out <- lapply(definitions, function(definition_set) {
    defs_path <- file.path(resources_dir, paste0("variable_definitions_", definition_set, ".csv"))
    definition_availability(definition_set, defs_path, masking_path)
  })
  do.call(rbind, out)
}

# Output columns that are NA because all their codes are lost.
unavailable_variables <- function(masking_path = active_masking_path(),
                                  resources_dir = here::here("resources")) {
  availability <- variable_availability(masking_path = masking_path, resources_dir = resources_dir)
  availability$variable[availability$status == "unavailable" & availability$role == "flag"]
}

if (sys.nframe() == 0L) {
  check_code_masking()
}
