source("R/ingest/check_code_masking.R")

# Small synthetic definition files and masking rules in a temporary
# resources directory. Expected status per code:
#   I21    ok (ICD-10 I00-I99 kept in full)
#   G81    blanked (no rule)
#   N185   truncated to N18 (ICD-10 N00-N29 kept to 3 characters)
#   342    blanked (ICD-9 not in the list)
#   410    ok (ICD-9 410-436 kept in full)
#   C10AA  ok (ATC C kept in full)
#   L04AX  truncated to L04 (ATC L kept to 3 characters)
#   A02BC  ok (A02 kept to 5 characters; wins over other A, kept to 3)
#   A10BA  ok (A10 kept in full)
#   A01AA  truncated to A01
#   FNG02  ok (KVÅ F kept in full)
#   3080   ok (KOP 3080 kept in full)
#   V9200  blanked (no KOP rule)
check_code_masking_rules <- function() {
  resources_dir <- tempfile("masking_test_")
  dir.create(resources_dir)
  on.exit(unlink(resources_dir, recursive = TRUE), add = TRUE)

  write_csv <- function(df, file) {
    utils::write.csv(df, file.path(resources_dir, file), row.names = FALSE)
  }
  write_csv(data.frame(
    code_system = c("icd10", "icd10", "icd9", "atc", "atc", "atc", "atc", "atc", "kva", "kop"),
    from = c("I00", "N00", "410", "A", "A02", "A10", "C", "L", "F", "3080"),
    to = c("I99", "N29", "436", "A", "A02", "A10", "C", "L", "F", "3080"),
    match = c("range", "range", "range", "prefix", "prefix", "prefix", "prefix", "prefix",
              "prefix", "range"),
    level = c("full", "3", "full", "3", "5", "full", "full", "3", "full", "full"),
    precedence = c(1, 1, 1, 2, 1, 1, 1, 1, 1, 1),
    source = "test"
  ), "masking.csv")
  write_csv(data.frame(
    variable_name = c("kom_mi", "kom_ckd_any", "kom_pci"),
    source = c("par_diagnosis", "par_diagnosis", "par_operation"),
    pattern = c("I21|410", "N1[89]|N185", "FNG02|3080|V9200")
  ), "variable_definitions_kom.csv")
  write_csv(data.frame(
    variable_name = "hemiplegia",
    icd10_pattern = "G81", icd9_pattern = "342"
  ), "variable_definitions_charlson.csv")
  write_csv(data.frame(
    variable_name = c("statin", "immunosuppressant", "acid", "diabetes", "a01"),
    atc_pattern = c("C10AA", "L04AX", "A02BC", "A10BA", "A01AA")
  ), "variable_definitions_atc.csv")

  problems <- suppressMessages(check_code_masking(
    masking_path = file.path(resources_dir, "masking.csv"),
    resources_dir = resources_dir
  ))
  status <- function(code) problems$status[problems$code == code]
  kept_as <- function(code) problems$kept_as[problems$code == code]

  stopifnot(
    # Only codes that are not ok are reported.
    setequal(problems$code, c("G81", "N185", "342", "L04AX", "A01AA", "V9200")),
    status("G81") == "blanked", is.na(kept_as("G81")),
    status("N185") == "truncated", kept_as("N185") == "N18",
    status("342") == "blanked",
    problems$code_system[problems$code == "342"] == "icd9",
    status("L04AX") == "truncated", kept_as("L04AX") == "L04",
    status("A01AA") == "truncated", kept_as("A01AA") == "A01",
    problems$variable[problems$code == "N185"] == "kom_ckd_any",
    # Operation codes: FNG02 is KVÅ (ok), 3080 and V9200 are KOP; V9200 has
    # no KOP rule here.
    status("V9200") == "blanked",
    problems$code_system[problems$code == "V9200"] == "kop",
    # The report is written next to the definitions.
    file.exists(file.path(resources_dir, "metadata", "code_masking_check.csv"))
  )

  # Pattern expansion.
  stopifnot(
    identical(expand_code_pattern("E1[0-4]"), c("E10", "E11", "E12", "E13", "E14")),
    identical(expand_code_pattern("I42[05-7]"), c("I420", "I425", "I426", "I427")),
    identical(expand_code_pattern("V[C-E]|412,01"), c("VC", "VD", "VE", "41201")),
    identical(icd_version("V42A"), "icd9"), identical(icd_version("I21"), "icd10"),
    identical(icd_version("410"), "icd9"),
    identical(operation_code_system("FNG02"), "kva"),
    identical(operation_code_system("3065"), "kop"),
    identical(operation_code_system("V9200"), "kop"),
    identical(operation_code_system("VC"), "kva")
  )
}

check_code_masking_rules()
message("Code masking checks passed")
