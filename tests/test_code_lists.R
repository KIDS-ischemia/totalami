source("R/utils/db_connect.R")

# Single codes against the definition files, matched the way the modules
# match them: regular-expression patterns from the start of the code
# ('^(pattern)'), and for ATC match_type "exact" an exact code. Each row is a
# code whose classification has been checked against the source of the list,
# so a later edit of a pattern that changes it is caught here.
check_code_lists <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  matches <- function(code, pattern) {
    DBI::dbGetQuery(con, sprintf("SELECT regexp_matches('%s', '^(%s)') AS m", code, pattern))$m
  }
  charlson <- read.csv("resources/variable_definitions_charlson.csv", stringsAsFactors = FALSE)
  icd9 <- function(variable) charlson$icd9_pattern[charlson$variable_name == variable]
  atc <- read.csv("resources/variable_definitions_atc.csv", stringsAsFactors = FALSE)
  atc_matches <- function(code, variable) {
    row <- atc[atc$variable_name == variable, ]
    codes <- trimws(strsplit(row$atc_pattern, "\\|")[[1]])
    if (row$match_type == "exact") code %in% codes else matches(code, row$atc_pattern)
  }
  dm_htn <- read.csv("resources/variable_definitions_dm_htn.csv", stringsAsFactors = FALSE)
  htn_drug <- dm_htn[dm_htn$column_name == "HTN_drug", ]

  stopifnot(
    # Charlson, ICD-9 (Ludvigsson et al. 2021, reference script version 4):
    # malignancy is 140-172 and 174-208, metastatic tumour 196-198, 199A, 199B.
    matches("176A", icd9("malignancy")),   # Kaposi sarcoma
    matches("175", icd9("malignancy")),    # male breast
    matches("179", icd9("malignancy")),    # uterus, unspecified
    !matches("173", icd9("malignancy")),   # skin, not melanoma: not included
    matches("198F", icd9("metastatic_solid_tumor")),
    matches("199A", icd9("metastatic_solid_tumor")),
    !matches("199C", icd9("metastatic_solid_tumor")),

    # Antihypertensive drugs: thiazide with a potassium-sparing agent counts;
    # the exclusion (sacubitril/valsartan) still applies.
    matches("C03EA01", htn_drug$pattern),
    !matches("C03EB01", htn_drug$pattern),
    matches("C09DX04", htn_drug$pattern), htn_drug$exclude_pattern == "C09DX04",

    # Bile acid sequestrants: colestyramine, colestipol, colesevelam.
    atc_matches("C10AC01", "bile_acid_sequestrants"),
    atc_matches("C10AC02", "bile_acid_sequestrants"),
    atc_matches("C10AC04", "bile_acid_sequestrants"),
    !atc_matches("C10AA01", "bile_acid_sequestrants")
  )
}

check_code_lists()
message("Code list checks passed")
