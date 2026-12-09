# run_subproject.R
#
# Dispatcher for running subprojects in a consistent way.
#
# Usage:
#   source("R/subprojects/run_subproject.R")
#   run_subproject("rikshia")
#   run_subproject("case_comparator")
#   run_subproject("scaar_procedures")
#   run_subproject("care_trajectory")

source(here::here("R/subprojects/rikshia/run_project.R"))
source(here::here("R/subprojects/case_comparator/run_project.R"))
source(here::here("R/subprojects/scaar_procedures/run_project.R"))
source(here::here("R/subprojects/care_trajectory/run_project.R"))

run_subproject <- function(project, overwrite = FALSE) {
  if (project == "rikshia") {
    return(run_rikshia_project(overwrite = overwrite))
  }

  if (project == "case_comparator") {
    return(run_case_comparator_project(overwrite = overwrite))
  }

  if (project == "scaar_procedures") {
    return(run_scaar_procedures_project(overwrite = overwrite))
  }

  if (project == "care_trajectory") {
    return(run_care_trajectory_project(overwrite = overwrite))
  }

  stop("Unknown subproject: ", project,
       ". Supported: rikshia, case_comparator, scaar_procedures, care_trajectory")
}
