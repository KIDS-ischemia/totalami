source("R/variables/variables_scb.R")
source("R/variables/variables_rtb.R")
source("R/utils/category_labels.R")

check_education <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  # The LISA view as register_lisa() gives it: Sun2000niva_old up to 2018,
  # Sun2020Niva_Old from 2019.
  DBI::dbWriteTable(con, "lisa", data.frame(
    LopNr = c(1, 1, 2, 2, 3, 4, 5, 5),
    Year = c(2018L, 2019L, 2017L, 2019L, 2018L, 2018L, 2010L, 2018L),
    Sun2000niva_old = c("3", NA, "6", NA, "*", " 1", "2", NA),
    Sun2020Niva_Old = c(NA, "4", NA, "*", NA, NA, NA, NA)
  ))
  cohort <- dplyr::copy_to(con, data.frame(
    LopNr = c(1, 1, 2, 3, 4, 5, 6),
    Datum = c(20200115L, 20190301L, 20210601L, 20190101L, 19690101L, 20190101L, 20190101L)
  ), "cohort", temporary = TRUE)

  out <- add_education(con, cohort) |> dplyr::collect()
  out <- out[order(out$LopNr, out$Datum), ]
  stopifnot(
    nrow(out) == 7L,
    # Person 1: index 2019 uses LISA 2018 (old column); index 2020 uses 2019
    # (new column). Person 2: "*" in 2019, so 2017 is used. Person 3: only
    # "*", so not known. Person 4: index 1969, before any LISA year. Person
    # 5: no level in 2018, so 2010. Person 6: not in LISA.
    identical(as.integer(out$Education_level), c(3L, 4L, 6L, NA, NA, 2L, NA)),
    identical(as.integer(out$Education_year), c(2018L, 2019L, 2017L, NA, NA, 2010L, NA)),
    identical(as.integer(out$Education_3cat), c(2L, 2L, 3L, NA, NA, 1L, NA))
  )
}

check_income <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  # Column sets as delivered: old definitions to 2004, new from 2004.
  # Income per consumption unit: DispInkKE from 1998 in every year,
  # DispInkKE04 (another scale) from 2005, not used.
  DBI::dbWriteTable(con, "lisa", data.frame(
    LopNr = c(1, 2, 3, 4),
    Year = c(1997L, 2003L, 2004L, 2005L),
    DispInk = c(10, 20, 30, NA),
    DispInk04 = c(NA, NA, 31, 41),
    DispInkFam = c(100, 200, 300, NA),
    DispInkFam04 = c(NA, NA, 301, 401),
    DispInkKE = c(NA, 2, 3, 4),
    DispInkKE04 = c(NA, NA, NA, 5)
  ))
  cohort <- dplyr::copy_to(con, data.frame(
    LopNr = c(1, 2, 3, 4, 4, 5),
    # Person 4: index 2006 uses 2005; index 2030 uses the latest year (2005).
    # Person 5: index 1969, before the first LISA year.
    Datum = c(19980101L, 20040601L, 20050101L, 20060101L, 20300101L, 19690101L)
  ), "cohort", temporary = TRUE)

  out <- add_lisa_income(con, cohort) |> dplyr::collect()
  out <- out[order(out$LopNr, out$Datum), ]
  stopifnot(
    nrow(out) == 6L,
    identical(as.integer(out$LISA_year), c(1997L, 2003L, 2004L, 2005L, 2005L, NA)),
    # The new definition where it exists (2004 has both), else the old one;
    # per consumption unit always DispInkKE.
    identical(out$DispInk_harm, c(10, 20, 31, 41, 41, NA)),
    identical(out$DispInkFam_harm, c(100, 200, 301, 401, 401, NA)),
    identical(out$DispInkKE_harm, c(NA, 2, 3, 4, 4, NA)),
    !"DispInk04" %in% names(out)
  )

  raw <- add_lisa_income(con, cohort, keep_raw = TRUE) |> dplyr::collect()
  stopifnot(all(c("DispInk", "DispInk04", "DispInkKE04") %in% names(raw)))
}

check_civil_status <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  # Digit codes to 1997, letter codes from 1998.
  codes <- c("0", "1", "2", "3", "4", "5", "7", "8", "9", "6", " ",
             "G", "RP", "OG", "S", "SP", "\u00c4", "EP")
  years <- c(rep(1996L, 11), rep(2010L, 7))
  DBI::dbWriteTable(con, "rtb", data.frame(
    LopNr = seq_along(codes), Year = years, Civil = codes, Forsamling = 1, Kommun = 180
  ))
  cohort <- dplyr::copy_to(con, data.frame(
    LopNr = c(seq_along(codes), 1),
    Datum = c(ifelse(years == 1996L, 19970601L, 20110601L), 19690101L)
  ), "cohort", temporary = TRUE)

  out <- add_rtb_baseline(con, cohort) |> dplyr::collect()
  out <- out[order(out$LopNr, out$Datum), ]
  out <- out[!(out$LopNr == 1 & out$Datum == 19690101L), ]
  stopifnot(
    identical(as.integer(out$Civil_cat),
              c(1L, 2L, 1L, 1L, 3L, 4L, 1L, 2L, 2L, NA, NA, 1L, 1L, 2L, 3L, 3L, 4L, 4L)),
    !"Civil" %in% names(out)
  )
  placeholder <- add_rtb_baseline(con, cohort) |> dplyr::filter(Datum == 19690101L) |> dplyr::collect()
  stopifnot(is.na(placeholder$RTB_year), is.na(placeholder$Civil_cat))

  raw <- add_rtb_baseline(con, cohort, keep_raw = TRUE) |> dplyr::collect()
  stopifnot(all(c("Civil", "Forsamling", "Kommun") %in% names(raw)))
}

check_birth_region <- function() {
  con <- get_duckdb_con()
  on.exit(disconnect_duckdb(con), add = TRUE)

  groups <- c("Sverige", "Norden utom Sverige", "EU utom Norden", "Europa utom EU och Norden",
              "Sovjetunionen", "Afrika", "Asien", "Nordamerika", "Sydamerika", "Oceanien",
              "Ok\u00e4nt", "Statsl\u00f6s", "")
  DBI::dbWriteTable(con, "grunduppg", data.frame(
    LopNr = seq_along(groups), FodelselandGrp = groups,
    UtlSvBakg = c("22", rep("11", 9), "11", "11", "")
  ))
  cohort <- dplyr::copy_to(con, data.frame(LopNr = c(seq_along(groups), 99)), "cohort", temporary = TRUE)
  out <- add_birth_region(con, cohort) |> dplyr::collect()
  out <- out[order(out$LopNr), ]
  stopifnot(
    identical(as.integer(out$Birth_region), c(1L, 2L, 3L, 3L, 3L, 4L, 4L, 4L, 4L, 4L, NA, NA, NA, NA)),
    identical(as.integer(out$Born_abroad), c(0L, rep(1L, 11), NA, NA)),
    # SCB's own groups are kept as well; Okänt and blank are NA.
    identical(as.integer(out$Birth_country_group), c(1:10, NA, 11L, NA, NA))
  )

  # Labelled factors, in code order.
  labelled <- label_categories(out)
  stopifnot(
    is.factor(labelled$Birth_country_group), is.factor(labelled$Birth_region),
    levels(labelled$Birth_region)[1] == "Sweden",
    as.character(labelled$Birth_country_group[7]) == "Asia",
    nlevels(labelled$Birth_country_group) == 11L,
    # Every coded variable has a label for each code it can take.
    identical(sort(unique(category_labels()$variable)),
              sort(c("Birth_region", "Birth_country_group", "Civil_cat", "Education_level", "Education_3cat")))
  )
  bad <- tryCatch(label_categories(data.frame(Civil_cat = 9L)), error = function(e) "error")
  stopifnot(identical(bad, "error"))
}

check_education()
check_income()
check_civil_status()
check_birth_region()
message("Synthetic SCB variable checks passed")
