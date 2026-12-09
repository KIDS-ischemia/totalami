# renv bootstrap — committed to version control
source("renv/activate.R")

# Packages come from the CRAN mirror recorded in renv.lock (p3m.dev/cran/latest),
# which serves binaries for Windows and macOS. On Linux, use its Linux binary
# build instead of compiling from source; other platforms are left as they are.
if (Sys.info()[["sysname"]] == "Linux") {
  options(repos = c(CRAN = "https://p3m.dev/cran/__linux__/manylinux_2_28/latest/"))
}
