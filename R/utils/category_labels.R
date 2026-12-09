# category_labels.R
#
# The derived category variables are stored as integer codes, because a
# Parquet file does not keep R factor levels. resources/category_labels.csv
# gives the label of every code; label_categories() turns the coded columns
# of a data frame into factors with those labels, in code order.
#
#   d <- arrow::read_parquet(path)
#   d <- label_categories(d)              # every labelled column present
#   d <- label_categories(d, "Civil_cat") # only the columns named

category_labels <- function(path = here::here("resources/category_labels.csv")) {
  utils::read.csv(path, stringsAsFactors = FALSE, encoding = "UTF-8")
}

label_categories <- function(data, variables = NULL, labels = category_labels()) {
  if (is.null(variables)) variables <- unique(labels$variable)
  for (variable in intersect(variables, names(data))) {
    levels <- labels[labels$variable == variable, ]
    levels <- levels[order(levels$code), ]
    unknown <- setdiff(stats::na.omit(unique(data[[variable]])), levels$code)
    if (length(unknown) > 0) {
      stop(variable, " has codes without a label: ", paste(unknown, collapse = ", "))
    }
    data[[variable]] <- factor(data[[variable]], levels = levels$code, labels = levels$label)
  }
  data
}
