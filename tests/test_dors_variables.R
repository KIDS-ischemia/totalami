source("R/variables/variables_dors.R")

check_dors_cv_death <- function() {
    con <- get_duckdb_con()
    on.exit(disconnect_duckdb(con), add = TRUE)

    DBI::dbWriteTable(con, "dors", data.frame(
        LopNr = c(1, 1, 1, 2, 2, 3, 4, 5, 7),
        DODSDAT = c(
            "20191231", "20200201", "20200301", "20200101", "20200201",
            "20210203", "20210204", "invalid", "20210101"
        ),
        ULORSAK = c(
            "I10", "E11", "i21", "I10", "E11", " I50", "E11", "I21", "I25"
        )
    ))

    # Person 2 dies on the index date: that death counts.
    expected_death <- c(
        "20200201", "20200101", "20210203", "20210204", NA, NA, "20210101"
    )
    expected_cv_death <- c(
        "20200301", "20200101", "20210203", NA, NA, NA, "20210101"
    )

    for (date_type in c("text", "integer")) {
        index_dates <- rep("20200101", 7)
        if (date_type == "integer") index_dates <- as.integer(index_dates)
        cohort <- dplyr::copy_to(
            con,
            data.frame(LopNr = c(1, 2, 3, 4, 5, 6, 7), Datum = index_dates),
            paste0("cohort_", date_type),
            temporary = TRUE
        )
        result <- add_dors_death_dates(
            con, cohort,
            parquet_base = "unused"
        ) |>
            dplyr::collect()
        result <- result[order(result$LopNr), ]

        stopifnot(
            nrow(result) == 7L,
            identical(as.character(result$DeathDate), expected_death),
            identical(as.character(result$CVDeathDate), expected_cv_death)
        )

        death_date <- as.Date(as.character(result$DeathDate), format = "%Y%m%d")
        cv_death_date <- as.Date(as.character(result$CVDeathDate), format = "%Y%m%d")
        censor_date <- pmin(death_date, as.Date("2022-12-31"), na.rm = TRUE)
        emigration_date <- as.Date(c(
            NA, NA, NA, NA, NA, NA, "2020-06-01"
        ))
        censor_date <- pmin(censor_date, emigration_date, na.rm = TRUE)
        cv_death_event <- !is.na(cv_death_date) & cv_death_date <= censor_date
        stopifnot(identical(as.integer(cv_death_event), c(0L, 1L, 1L, 0L, 0L, 0L, 0L)))
    }
}

# Incomplete DORS dates: day 00 -> 15th, month and day 0000 -> 1 July; a
# midpoint on or before index moves to the day after index when the month or
# year extends past the index date.
check_dors_incomplete_dates <- function() {
    con <- get_duckdb_con()
    on.exit(disconnect_duckdb(con), add = TRUE)

    DBI::dbWriteTable(con, "dors", data.frame(
        LopNr = 1:9,
        DODSDAT = c(
            "20200500",  # 1 month known -> 2020-05-15
            "20210000",  # 2 year known -> 2021-07-01
            "20200100",  # 3 index month, midpoint after index -> 2020-01-15
            "20200100",  # 4 index month, midpoint before index -> day after index
            "20191200",  # 5 whole month before index -> not a death after index
            "20200000",  # 6 index year, midpoint after index -> 2020-07-01
            "20200301",  # 7 complete date
            "2020",      # 8 unusable
            "20200100"   # 9 index on the last day of the month -> the index date
        ),
        ULORSAK = c("I21", "C34", "I50", "I21", "I21", "C34", "I21", "I21", "I21")
    ))
    cohort <- dplyr::copy_to(con, data.frame(
        LopNr = 1:9,
        Datum = c(20200110L, 20200110L, 20200110L, 20200120L, 20200110L, 20200110L, 20200110L, 20200110L, 20200131L)
    ), "cohort", temporary = TRUE)

    result <- add_dors_death_dates(con, cohort, parquet_base = "unused") |>
        dplyr::collect()
    result <- result[order(result$LopNr), ]

    stopifnot(
        identical(
            as.integer(result$DeathDate),
            c(20200515L, 20210701L, 20200115L, 20200121L, NA, 20200701L, 20200301L, NA, 20200131L)
        ),
        identical(
            as.integer(result$CVDeathDate),
            c(20200515L, NA, 20200115L, 20200121L, NA, NA, 20200301L, NA, 20200131L)
        ),
        identical(as.integer(result$DeathDate_imputed), c(1L, 1L, 1L, 1L, 0L, 1L, 0L, 0L, 1L)),
        # Person 5 died in the month before the index date.
        identical(as.integer(result$DeathBeforeIndex), c(0L, 0L, 0L, 0L, 1L, 0L, 0L, 0L, 0L))
    )
}

check_dors_cv_death()
check_dors_incomplete_dates()
message("Synthetic DORS CV-death checks passed")
