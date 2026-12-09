source("R/variables/variables_lmr.R")

# Each person has one dispensation; the flags show which substance variables
# that product counts towards. Index date 2015-07-01, 180-day lookback:
# dispensations on 2015-01-03 .. 2015-06-30 count.
check_atc_flags <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  dispensations <- data.frame(
    LopNr = 1:12,
    ATC = c(
      "C10AA05",  # 1  atorvastatin
      "C10BA02",  # 2  simvastatin + ezetimibe
      "C10BA10",  # 3  bempedoic acid + ezetimibe (no statin)
      "C10BX06",  # 4  atorvastatin + ASA + ramipril
      "C10BX22",  # 5  rosuvastatin + nebivolol
      "C10BA16",  # 6  atorvastatin + fenofibrate
      "C10AX16",  # 7  inclisiran
      "B01AC56",  # 8  ASA + proton pump inhibitor
      "C10AA05",  # 9  atorvastatin, 180 days before index (outside)
      "C10AA05",  # 10 atorvastatin, 179 days before index (inside)
      "C10AA05",  # 11 atorvastatin on the index date (outside)
      "C07AB07"   # 12 bisoprolol
    ),
    EDATUM = c(rep("2015-06-01", 8), "2015-01-02", "2015-01-03", "2015-07-01", "2015-06-01")
  )
  DBI::dbWriteTable(con, "lmr", dispensations)

  cohort <- dplyr::copy_to(
    con, data.frame(LopNr = 1:13, Datum = 20150701L), "cohort", temporary = TRUE
  )
  result <- add_atc_flags(
    con, cohort, "resources/variable_definitions_atc.csv",
    parquet_base = "unused", lookback_days = 180, col_suffix = "_6m"
  ) |>
    dplyr::collect()
  result <- result[order(result$LopNr), ]
  flag <- function(name) as.integer(result[[paste0("LMR_", name, "_6m")]])

  stopifnot(
    nrow(result) == 13L,
    identical(flag("statin"),         c(1L, 1L, 0L, 1L, 1L, 1L, 0L, 0L, 0L, 1L, 0L, 0L, 0L)),
    identical(flag("ezetimibe"),      c(0L, 1L, 1L, 0L, 0L, 0L, 0L, 0L, 0L, 0L, 0L, 0L, 0L)),
    identical(flag("bempedoic_acid"), c(0L, 0L, 1L, 0L, 0L, 0L, 0L, 0L, 0L, 0L, 0L, 0L, 0L)),
    identical(flag("fibrates"),       c(0L, 0L, 0L, 0L, 0L, 1L, 0L, 0L, 0L, 0L, 0L, 0L, 0L)),
    identical(flag("pcsk9_inhibitor"), c(0L, 0L, 0L, 0L, 0L, 0L, 1L, 0L, 0L, 0L, 0L, 0L, 0L)),
    identical(flag("aspirin"),        c(0L, 0L, 0L, 1L, 0L, 0L, 0L, 1L, 0L, 0L, 0L, 0L, 0L)),
    identical(flag("acei_arb"),       c(0L, 0L, 0L, 1L, 0L, 0L, 0L, 0L, 0L, 0L, 0L, 0L, 0L)),
    identical(flag("beta_blocker"),   c(0L, 0L, 0L, 0L, 1L, 0L, 0L, 0L, 0L, 0L, 0L, 1L, 0L)),
    identical(flag("non_lipid_lld"),  c(0L, 1L, 1L, 0L, 0L, 1L, 1L, 0L, 0L, 0L, 0L, 0L, 0L)),
    identical(flag("lipid_lowering"), c(1L, 1L, 1L, 1L, 1L, 1L, 1L, 0L, 0L, 1L, 0L, 0L, 0L))
  )
}

check_atc_flags()
message("Synthetic ATC flag checks passed")
