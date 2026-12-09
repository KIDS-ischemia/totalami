# Helpers shared by the site pages. Code lists are read from ../resources so
# the site always shows the definitions the pipelines use.

resource <- function(name) {
  path <- file.path(project_root(), "resources", paste0("variable_definitions_", name, ".csv"))
  utils::read.csv(path, stringsAsFactors = FALSE, na.strings = "", check.names = FALSE)
}

# Whether each variable can be identified in the current delivery, from
# resources/metadata/variable_availability.csv (written by
# check_code_masking() from the delivery's masking rules):
# "Yes" (all codes delivered), "Partial" (some codes lost; the flag
# undercounts) or "No (NA)" (all codes lost; the column is NA).
in_current_delivery <- function(variable) {
  path <- file.path(project_root(), "resources", "metadata", "variable_availability.csv")
  availability <- utils::read.csv(path, stringsAsFactors = FALSE)
  status <- availability$status[match(variable, availability$variable)]
  labels <- c(available = "Yes", partial = "Partial", unavailable = "**No (NA)**")
  out <- unname(labels[status])
  out[is.na(out)] <- "–"
  out
}

project_root <- function() {
  # Pages render from site/ or site/cohorts/; the repository root holds .here.
  dir <- getwd()
  while (!file.exists(file.path(dir, ".here")) && dirname(dir) != dir) dir <- dirname(dir)
  dir
}

# "I21|I22|410" -> "`I21` `I22` `410`"; empty -> "–"
chips <- function(pattern) {
  vapply(pattern, function(p) {
    if (is.na(p) || !nzchar(p)) return("–")
    paste0("`", strsplit(p, "|", fixed = TRUE)[[1]], "`", collapse = " ")
  }, character(1), USE.NAMES = FALSE)
}

# "C10AA|C10BX" with startswith -> "`C10AA*` `C10BX*`"
prefix_chips <- function(pattern, match_type) {
  vapply(seq_along(pattern), function(i) {
    codes <- strsplit(pattern[i], "|", fixed = TRUE)[[1]]
    if (match_type[i] == "startswith") codes <- paste0(codes, "*")
    paste0("`", codes, "`", collapse = " ")
  }, character(1))
}

md_table <- function(df) {
  knitr::kable(df, format = "pipe", escape = FALSE, row.names = FALSE)
}

# Include a docs/ page without its first-level title (the site page has its own).
include_doc <- function(name) {
  lines <- readLines(file.path(project_root(), "docs", name), warn = FALSE)
  if (length(lines) && grepl("^# ", lines[1])) lines <- lines[-1]
  cat(lines, sep = "\n")
}

# ── Dataset counts (resources/metadata/dataset_summary.yaml) ─────────────
# Rounded counts from the delivered data, written on the data machine by
# R/ingest/dataset_summary.R. Counts below 1,000 are stored as "<1000".

dataset_summary <- function() {
  yaml::read_yaml(file.path(project_root(), "resources", "metadata", "dataset_summary.yaml"))
}

# 1330000 -> "1.33 million"; 378000 -> "378,000"; "<1000" -> "fewer than 1,000"
fmt_count <- function(x) {
  if (is.character(x)) return("fewer than 1,000")
  if (x >= 1e6) return(paste(format(x / 1e6, digits = 3), "million"))
  format(x, big.mark = ",", scientific = FALSE, trim = TRUE)
}

# Key figures as a row of label/value pairs.
key_figures <- function(items) {
  cells <- vapply(names(items), function(label) {
    sprintf('<div class="figure-cell"><span class="figure-value">%s</span><span class="figure-label">%s</span></div>',
            items[[label]], label)
  }, character(1))
  cat('<div class="key-figures">', cells, "</div>", sep = "\n")
}

# Bars per year, drawn to one scale. `series` is a named list of by-year
# lists (year -> count); the first series is drawn behind the second.
year_bars <- function(series, caption) {
  years_of <- function(s) as.integer(setdiff(names(s), "other_or_missing"))
  years <- sort(unique(unlist(lapply(series, years_of))))
  value <- function(s, y) {
    v <- s[[as.character(y)]]
    if (is.null(v) || is.character(v)) 0 else v
  }
  top <- max(unlist(lapply(series, function(s) vapply(years, function(y) value(s, y), numeric(1)))))
  width <- 560; height <- 160; left <- 4; bottom <- 22; plot_height <- height - bottom - 20
  step <- (width - 2 * left) / length(years)
  bars <- character()
  for (i in seq_along(series)) {
    for (j in seq_along(years)) {
      v <- value(series[[i]], years[j])
      h <- plot_height * v / top
      bars <- c(bars, sprintf(
        '<rect class="bar bar-%d" x="%.1f" y="%.1f" width="%.1f" height="%.1f"><title>%d: %s</title></rect>',
        i, left + (j - 1) * step + 1, height - bottom - h, max(step - 2, 1), h, years[j], fmt_count(v)))
    }
  }
  # Years divisible by 5, plus the first and last year when they are at least
  # 3 years from the nearest of those (so labels do not overlap). The first
  # and last labels are anchored inside the drawing.
  labelled <- years[years %% 5 == 0]
  if (min(abs(min(years) - labelled), Inf) >= 3) labelled <- c(min(years), labelled)
  if (min(abs(max(years) - labelled), Inf) >= 3) labelled <- c(labelled, max(years))
  labels <- vapply(labelled, function(y) {
    anchor <- if (y == min(years)) "start" else if (y == max(years)) "end" else "middle"
    x <- left + (match(y, years) - 0.5) * step
    if (anchor == "start") x <- left + (match(y, years) - 1) * step
    if (anchor == "end") x <- left + match(y, years) * step
    sprintf('<text class="axis" x="%.1f" y="%d" text-anchor="%s">%d</text>', x, height - 6, anchor, y)
  }, character(1))
  top_label <- sprintf('<text class="axis" x="%d" y="13">%s per year at most</text>', left, fmt_count(top))
  cat(sprintf('<figure class="year-bars"><svg viewBox="0 0 %d %d" role="img" aria-label="%s">', width, height, caption),
      top_label, bars, labels, "</svg>",
      sprintf("<figcaption>%s</figcaption></figure>", caption), sep = "\n")
}

counts_note <- function(s) {
  sprintf("Approximate counts from the delivered data (%s): %s",
          s$created, sub("\\.$", "", s$rounding))
}
