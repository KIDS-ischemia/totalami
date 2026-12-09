# check_masking_in_data.R
#
# Checks whether the delivered PAR, DORS and LMR files are masked as a
# masking rules file says (resources/code_masking_v4.csv, from Socialstyrelsen
# specification 29065_2020). check_code_masking.R checks the definitions
# against the rules; this script checks the rules against the data. Run it on
# the data machine; it reads only distinct codes with counts.
#
# The delivered files may come from a later extract than the specification
# (the manifest has ut_r_*_42340_2024), so the rules may not hold for all
# years. Codes are therefore counted by period: before 1987, 1987-2020 (the
# years the specification covers) and after 2020.
#
# For each source and period the summary gives:
#   rows, codes            code occurrences and distinct codes
#   blanked_rows/codes     codes the rules say are blanked (should be 0)
#   longer_rows/codes      codes longer than the rules keep, e.g. N185 where
#                          the rules keep N18 (should be 0)
#   marker_rows            masking markers such as [BLANKAD]
# Further tables: the markers, the 3-character categories with the most codes
# the rules do not allow (per source), and rows by code length and first
# character, which shows what the delivery actually keeps.
#
# Usage (data machine):
#   source("R/ingest/check_masking_in_data.R")
#   check_masking_in_data()
# Writes resources/metadata/masking_in_data.txt.

library(here)

source(here::here("R/subprojects/helpers.R"))
source(here::here("R/utils/db_connect.R"))

# Status of each code under the masking rules, for many codes at once.
# Rules are tried in order of precedence; the first rule that applies decides
# (same semantics as classify_masked_code() in check_code_masking.R).
classify_codes <- function(codes, code_system, rules) {
  status <- rep("blanked", length(codes))
  decided <- rep(FALSE, length(codes))
  system_rules <- rules[rules$code_system == code_system, ]
  for (r in seq_len(nrow(system_rules))) {
    rule <- system_rules[r, ]
    if (rule$match == "prefix") {
      applies <- startsWith(codes, rule$from)
    } else {
      n <- nchar(rule$from)
      lead <- substr(codes, 1, n)
      applies <- nchar(codes) >= n & lead >= rule$from & lead <= rule$to
    }
    applies <- applies & !decided
    if (rule$level == "full") {
      status[applies] <- "ok"
    } else {
      status[applies] <- ifelse(nchar(codes[applies]) <= as.integer(rule$level), "ok", "longer")
    }
    decided <- decided | applies
  }
  status
}

# ICD-10 codes are a letter and two digits; Swedish ICD-9 V-codes (V42A) and
# codes of digits only are ICD-9 or ICD-8, which share the rules.
icd_system <- function(codes) {
  ifelse(grepl("^[A-Z][0-9]{2}", codes) & !grepl("^V[0-9]{2}[A-Z]", codes), "icd10", "icd9")
}

# SQL for the period of a year column.
period_sql <- function(year_sql) {
  sprintf("CASE WHEN %s < 1987 THEN 'before 1987' WHEN %s <= 2020 THEN '1987-2020'
                WHEN %s > 2020 THEN 'after 2020' ELSE 'no date' END", year_sql, year_sql, year_sql)
}

# Year from a date stored as DATE, 'YYYY-MM-DD' or 'YYYYMMDD'.
year_sql <- function(column) {
  sprintf("TRY_CAST(left(CAST(%s AS VARCHAR), 4) AS INTEGER)", column)
}

parquet_source <- function(path) {
  if (grepl("\\.parquet$", path)) path else file.path(path, "*.parquet")
}

# Distinct codes with counts per period for one source. `codes_sql` must
# return columns code and period.
code_counts <- function(con, source_name, codes_sql) {
  counts <- DBI::dbGetQuery(con, sprintf("
    SELECT period, upper(replace(replace(trim(CAST(code AS VARCHAR)), '.', ''), ' ', '')) AS code,
           COUNT(*) AS n
    FROM (%s) c
    WHERE code IS NOT NULL AND trim(CAST(code AS VARCHAR)) != ''
    GROUP BY ALL", codes_sql))
  if (nrow(counts) == 0) return(NULL)
  counts$source <- source_name
  counts
}

check_masking_in_data <- function(
  cfg = load_cfg(),
  masking_path = here::here("resources/code_masking_v4.csv"),
  output_path = here::here("resources/metadata/masking_in_data.txt")
) {
  rules <- utils::read.csv(masking_path, colClasses = "character", na.strings = character())
  rules <- rules[order(as.integer(rules$precedence)), ]
  pq <- cfg$paths$parquet

  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  par_sv <- parquet_source(registry_table_path(pq, "par_sv", "main"))
  par_ov <- parquet_source(registry_table_path(pq, "par_ov", "main"))
  dors <- parquet_source(registry_table_path(pq, "dors", "main"))
  lmr <- parquet_source(registry_table_path(pq, "lmr", "main"))

  # Diagnoses: HDIA and DIA1-DIA30 in both PAR tables.
  par_diagnoses <- function(path) sprintf("
    SELECT diag AS code, %s AS period
    FROM (SELECT INDATUMA, COLUMNS('(?i)^(HDIA|DIA[0-9]+)$') FROM read_parquet('%s', union_by_name = true))
    UNPIVOT (diag FOR position IN (COLUMNS(* EXCLUDE (INDATUMA))))",
    period_sql(year_sql("INDATUMA")), path)

  # Operations: op1-op30 (or a single OP column); a value can hold several
  # codes separated by spaces.
  par_operations <- function(path) sprintf("
    SELECT unnest(string_split(trim(CAST(op AS VARCHAR)), ' ')) AS code, %s AS period
    FROM (SELECT INDATUMA, COLUMNS('(?i)^op[0-9]*$') FROM read_parquet('%s', union_by_name = true))
    UNPIVOT (op FOR position IN (COLUMNS(* EXCLUDE (INDATUMA))))",
    period_sql(year_sql("INDATUMA")), path)

  # Causes of death: ULORSAK and MORSAK1-MORSAK48.
  dors_causes <- sprintf("
    SELECT cause AS code, %s AS period
    FROM (SELECT DODSDAT, COLUMNS('(?i)^(ULORSAK|MORSAK[0-9]+)$') FROM read_parquet('%s', union_by_name = true))
    UNPIVOT (cause FOR position IN (COLUMNS(* EXCLUDE (DODSDAT))))",
    period_sql(year_sql("DODSDAT")), dors)

  lmr_atc <- sprintf("SELECT ATC AS code, %s AS period FROM read_parquet('%s', union_by_name = true)",
                     period_sql(year_sql("EDATUM")), lmr)

  counts <- rbind(
    code_counts(con, "par_sv diagnoses", par_diagnoses(par_sv)),
    code_counts(con, "par_ov diagnoses", par_diagnoses(par_ov)),
    code_counts(con, "dors causes", dors_causes),
    code_counts(con, "par_sv operations", par_operations(par_sv)),
    code_counts(con, "par_ov operations", par_operations(par_ov)),
    code_counts(con, "lmr atc", lmr_atc)
  )

  # Code system per source: ICD by code shape; operations are KVÅ (letters)
  # or KOP (digits, and V9xxx); drugs are ATC.
  counts$code_system <- ifelse(
    grepl("diagnoses|causes", counts$source), icd_system(counts$code),
    ifelse(grepl("operations", counts$source),
           ifelse(grepl("^[0-9]", counts$code) | grepl("^V9[0-9]{3}$", counts$code), "kop", "kva"),
           "atc")
  )
  counts$status <- NA_character_
  for (system in unique(counts$code_system)) {
    in_system <- counts$code_system == system
    counts$status[in_system] <- classify_codes(counts$code[in_system], system, rules)
  }
  # Socialstyrelsen writes a marker such as [BLANKAD] where a code was
  # masked. Markers are counted separately; they show masking was applied.
  counts$status[startsWith(counts$code, "[")] <- "marker"

  summary <- do.call(rbind, lapply(split(counts, list(counts$source, counts$period), drop = TRUE), function(d) {
    data.frame(
      source = d$source[1], period = d$period[1],
      rows = sum(d$n), codes = nrow(d),
      marker_rows = sum(d$n[d$status == "marker"]),
      blanked_rows = sum(d$n[d$status == "blanked"]), blanked_codes = sum(d$status == "blanked"),
      longer_rows = sum(d$n[d$status == "longer"]), longer_codes = sum(d$status == "longer")
    )
  }))
  summary <- summary[order(summary$source, summary$period), ]
  rownames(summary) <- NULL

  marker_counts <- counts[counts$status == "marker", ]
  markers <- if (nrow(marker_counts) > 0) {
    stats::aggregate(n ~ source + code, marker_counts, sum)
  } else {
    data.frame(source = character(), code = character(), n = numeric())
  }

  # The 10 categories with the most codes the rules do not allow, per source
  # (categories with fewer than 10 rows left out).
  unexpected <- counts[counts$status %in% c("blanked", "longer"), ]
  unexpected$category <- substr(unexpected$code, 1, 3)
  by_category <- if (nrow(unexpected) > 0) {
    stats::aggregate(n ~ source + code_system + status + category, unexpected, sum)
  } else {
    data.frame(source = character(), code_system = character(), status = character(),
               category = character(), n = numeric())
  }
  by_category <- by_category[by_category$n >= 10, ]
  by_category <- do.call(rbind, lapply(split(by_category, by_category$source), function(d) {
    utils::head(d[order(-d$n), ], 10)
  }))
  rownames(by_category) <- NULL

  # Code length by first character, 1987 onwards: shows how many characters
  # the delivery actually keeps (e.g. ATC N05 with 7 characters = not
  # truncated). Rows are summed over codes; lengths of 8 or more are pooled.
  coded <- counts[counts$status != "marker" & counts$period %in% c("1987-2020", "after 2020"), ]
  coded$first <- substr(coded$code, 1, 1)
  coded$length <- pmin(nchar(coded$code), 8)
  lengths <- stats::aggregate(n ~ source + code_system + first + length, coded, sum)
  lengths <- stats::reshape(lengths, idvar = c("source", "code_system", "first"),
                            timevar = "length", direction = "wide")
  names(lengths) <- sub("^n\\.", "len_", names(lengths))
  lengths <- lengths[order(lengths$source, lengths$code_system, lengths$first),
                     c("source", "code_system", "first", sort(grep("^len_", names(lengths), value = TRUE)))]
  lengths[is.na(lengths)] <- 0
  rownames(lengths) <- NULL

  lines <- c(
    paste("Masking in the delivered data", format(Sys.time(), "%Y-%m-%d %H:%M")),
    paste("Rules:", masking_path),
    "",
    "== Summary by source and period (blanked/longer should be 0 if the rules hold)",
    utils::capture.output(print(summary, row.names = FALSE)),
    "",
    "== Masking markers",
    utils::capture.output(print(markers, row.names = FALSE)),
    "",
    "== Per source: categories with the most codes the rules do not allow (at least 10 rows)",
    utils::capture.output(print(by_category, row.names = FALSE)),
    "",
    "== Rows by code length and first character, 1987 onwards",
    utils::capture.output(print(lengths, row.names = FALSE))
  )
  dir.create(dirname(output_path), recursive = TRUE, showWarnings = FALSE)
  writeLines(lines, output_path)
  cat(lines, sep = "\n")
  invisible(list(summary = summary, markers = markers, by_category = by_category, lengths = lengths))
}
