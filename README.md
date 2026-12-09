# TOTAL-AMI Registry Database

[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.25001754.svg)](https://doi.org/10.5281/zenodo.25001754)

TOTAL-AMI is a Swedish research project on acute myocardial infarction. This repository holds the code that builds the project's analysis datasets from its linked registry delivery, with the code lists and the documentation. All heavy data processing runs out-of-memory via DuckDB reading Parquet files directly.

**This repository contains no data, and TOTAL-AMI is not a data provider.** The registry data (from SWEDEHEART via Uppsala Clinical Research Center, the National Board of Health and Welfare, and Statistics Sweden) are personal data held by the project under its ethical approval, processed on a secure server and used only in the project's own studies. The project does not share data, run analyses for others or offer database services. The code is published so that the methods behind TOTAL-AMI studies can be read, checked and reused; researchers who need registry data for their own work apply to the registry holders. The tests run on small synthetic registries made up for the purpose.

**Review status.** The code has so far been written and reviewed by the maintainer, with help from AI tools, and tested on synthetic registries and with counts checked against the delivered data; it has not yet been reviewed independently. Before using a variable in a study, check that it is reasonable: read its definition, and compare its distribution and proportions with what is known from the literature. Please report anything that looks wrong as an issue.

------------------------------------------------------------------------

## Development Status

-   [x] Add SCAAR in-hospital angiography/PCI flags to the RIKSHIA pipeline. This does not cover every SWEDEHEART subregistry.
-   [x] Produce all-cause death events and follow-up time in days/years for the RIKSHIA and case-comparator cohorts. Review cohort-specific censoring rules before analysis.
-   [x] Add cardiovascular-death dates/events using DORS underlying cause `ULORSAK` beginning with `I`.
-   [x] Comorbidity (kom) flags from PAR with the definitions of the earlier TOTAL-AMI database (`kom_*`, replacing the earlier `ICD_*` flags); see `docs/data_dictionary.md`.
-   [ ] Crosswalk and add the agreed official TOTAL-AMI ATC definitions; document them in `docs/data_dictionary.md`.
-   [x] Add Charlson comorbidity flags and scores from pre-index PAR diagnoses to both cohort pipelines.
-   [x] Read Parquet file names from `registry_manifest.yaml` and check required columns after each delivery (`R/ingest/check_parquet_columns.R`).
-   [x] Synthetic end-to-end tests for the `rikshia` and `case_comparator` pipelines.
-   [x] Cleaned SCAAR angiography/PCI and coronary CT tables (`scaar_procedures`): selected raw fields with codings from the SWEDEHEART variable list; see `docs/scaar_procedures.md`.
-   [x] Care-trajectory tables (`care_trajectory`): a long event table (RIKSHIA, SCAAR, SCAAR CT, PAR, DORS, emigration) and registry presence per person; see `docs/care_trajectory.md`.
-   [x] Subsequent AMI (30-day rule), stroke, HF hospitalisation and MACE with event indicators and times in both cohorts (definitions to be confirmed, see `docs/development_decisions.md`).
-   [x] Composite diabetes (diagnosis or drug) and hypertension (diagnosis, or drug without explaining diagnosis) in both cohorts.
-   [x] Synthetic tests for kom, Charlson, ATC, diabetes/hypertension, prior coronary events, DORS, outcomes, SCAAR (linkage, delays, procedures), care trajectory, code masking and both cohort pipelines (`tests/`).
-   [ ] Add pipelines for other SWEDEHEART subregistries beyond the current SCAAR procedure integration.
-   [ ] Add the Swedish Pacemaker and ICD Register extract for the cohort.
-   [x] Building blocks for SCAAR-based cohorts: link a person's first SCAAR procedure to its RIKSHIA AMI admission (`R/linkage/link_scaar_rikshia.R`) and flag prior coronary events (`R/variables/variables_prior_coronary.R`).
-   [ ] Confirm the PAR operation-code layout and KVÅ revascularisation ranges used by the prior-coronary flags on the delivered data.

Open tasks are listed in `docs/todo.md`, design rules and the checks run on the delivered data in `docs/development_decisions.md`, and changes between versions in `CHANGELOG.md`. How to propose a change: `CONTRIBUTING.md`.

## DuckDB resource limits

Every DuckDB connection is opened by `get_duckdb_con()` (`R/utils/db_connect.R`), which always sets a memory limit, a thread count and a spill directory. DuckDB otherwise sizes itself from the whole machine rather than the user's share of it; on a shared server that can make an R session exceed its memory limit, swap, and stall the machine for other users.

Each value is taken from the environment variable if set, otherwise from the `duckdb:` section of the machine's `config.yaml` (see `config.yaml.example`), otherwise from a conservative default that works on any machine.

| Environment variable | `config.yaml` key | Default | Meaning |
|---|---|---|---|
| `DUCKDB_MEMORY_LIMIT` | `duckdb.memory_limit` | `8GB` | DuckDB memory limit. Keep it well below the memory available to you: R, anything pulled into R and the editor share it. DuckDB reports `20GB` as about 18.6 GiB. |
| `DUCKDB_THREADS` | `duckdb.threads` | `4` | Threads. Use your share of the machine, not `parallel::detectCores()`. |
| `DUCKDB_TEMP_DIR` | `duckdb.temp_dir` | a folder in R's temp directory | Spill directory on fast local disk. Each connection uses its own subfolder (`<user>_pid<process>_<time>`), removed when the connection closes, so runs can go in parallel. A run that is killed leaves its subfolder; remove only folders whose process is no longer running, never the whole directory during a run. |
| — | `duckdb.refuse_temp_under` | none | Paths the spill directory may not be under, e.g. a network mount. |
| `DUCKDB_ROW_GROUP_SIZE` | — | `20000` | Rows per Parquet row group when writing outputs. Wide tables need small row groups to fit under the memory limit. |

Outputs are written by `write_parquet_local()`: DuckDB writes to the spill directory on local disk and the finished file is copied to the output path, so DuckDB never writes directly to the network mount.

Set them in `~/.Renviron` or the shell before starting R, for example `DUCKDB_THREADS=8`. Pipelines keep data in DuckDB and write Parquet directly; avoid `collect()` on large intermediate results, since anything pulled into R uses the same memory budget a second time.

To check the limits and the peak memory of a run:

``` bash
/usr/bin/time -v Rscript R/run_pipelines.R case_comparator 2>&1 | grep "Maximum resident"
```

`R/run_pipelines.R` prints the limits in effect before running; without arguments it runs all four subprojects.

## Documentation site

`site/` is a Quarto website that documents the project's datasets: registries, cohorts, variables (tables generated from `resources/`), outcomes and decisions. Build it locally with `quarto render site` (output in `site/_site/`, not committed). `.github/workflows/site.yml` publishes it to GitHub Pages on pushes to `main` once Pages is enabled.

## Registries used

| Abbreviation | Full name                                  | Role                                |
|----------------|--------------------------------|------------------------|
| rikshia      | RIKSHIA / SEPHIA (via Socialstyrelsen)     | Clinical AMI registry — base cohort |
| koppl        | tj_lev_kopplkontroller (SCB matching file) | Case–comparator matching            |
| scaar        | SCAAR and SCAAR coronary CT (SWEDEHEART)   | Angiography/PCI and CT tables, in-stay SCAAR flags, delays |
| par          | Patientregistret (PAR)                     | Comorbidity (kom) and Charlson flags, outcomes |
| lmr          | Läkemedelsregistret                        | ATC medication flags                |
| dors         | Dödsorsaksregistret                        | Death dates and cause of death      |
| rtb          | Registret över totalbefolkningen           | Demographic snapshots (yearly)      |
| lisa         | LISA                                       | Socioeconomic variables (yearly)    |
| grunduppg    | tj_lev_grunduppg (SCB)                     | Baseline SCB-linked variables       |
| senutv       | tj_lev_senutv (SCB)                        | Emigration dates                    |

All registries are linked via SCB-issued pseudo-ID (`LopNr`).

------------------------------------------------------------------------

## Getting started

1.  **Clone the repo**

    ``` bash
    git clone https://github.com/KIDS-ischemia/totalami.git
    cd totalami
    ```

2.  **Create your local config**

    ``` bash
    cp config.yaml.example config.yaml
    ```

    Edit `config.yaml` and fill in the paths for your machine (`raw`, `parquet`, `derived`, `end_of_followup`).

3.  **Install packages**

    ``` r
    renv::restore()
    ```

4.  **Run ingestion** (converts raw SAS/CSV files to Parquet)

    ``` r
    source("R/ingest/run_ingest.R")
    run_ingest()
    ```

    With a new delivery, first update the file stems under `tables:` in `registry_manifest.yaml`.

    Then check that every table and column the pipelines use exists (reads schemas only):

    ``` bash
    Rscript R/ingest/check_parquet_columns.R
    ```

    The full report is written to `resources/metadata/parquet_column_check.csv` (Git-ignored).

    Socialstyrelsen masked many diagnosis, drug and operation codes in the delivery. Check the code lists against the delivery's masking rules (`resources/code_masking_v4.csv`; see `docs/delivery_v4.md`):

    ``` bash
    Rscript R/ingest/check_code_masking.R
    ```

    The codes that can never match are written to `resources/metadata/code_masking_check.csv` (committed).

5.  **Run a subproject**

    ``` r
    # RIKSHIA cohort (no comparators)
    source("R/subprojects/rikshia/run_project.R")
    run_rikshia_project(overwrite = TRUE)

    # Case–comparator cohort
    source("R/subprojects/case_comparator/run_project.R")
    run_case_comparator_project(overwrite = TRUE)
    ```

6.  **Run the synthetic tests** (no registry data needed), from the project root:

    ``` bash
    for f in tests/test_*.R; do Rscript "$f" > /dev/null 2>&1 && echo "ok    $f" || echo "FAIL  $f"; done
    ```

------------------------------------------------------------------------

## Data model

| Layer           | Description                                                         | Location                     |
|------------------|-------------------------------|------------------------|
| **Raw Parquet** | Converted source files, one subfolder per registry. Never modified. | `paths$parquet` on data disk |
| **Derived**     | Analysis-ready datasets produced by subproject pipelines.           | `paths$derived` on data disk |

------------------------------------------------------------------------

## Project structure

```         
R/
├── ingest/
│   ├── convert_to_parquet.R   # SAS/CSV → Parquet (supports chunked + encoding)
│   ├── run_ingest.R           # Orchestrates ingestion from registry_manifest.yaml
│   ├── export_schema_metadata.R # Source and Parquet schema catalogue
│   ├── check_parquet_columns.R  # Checks required tables/columns (resources/required_parquet_columns.csv)
│   ├── check_code_masking.R     # Checks code lists against the delivery's code masking
│   ├── check_masking_in_data.R  # Checks the masking rules against the delivered data (counts only)
│   ├── registry_checks.R        # Registry checks on the delivered data (counts only)
│   └── dataset_summary.R        # Rounded dataset counts for the site (resources/metadata/dataset_summary.yaml)
├── linkage/
│   ├── build_cohort.R         # Legacy cohort builder (SWEDEHEART-anchored, not active)
│   └── link_scaar_rikshia.R   # First SCAAR procedure → RIKSHIA AMI admission
├── variables/
│   ├── variables_par.R        # Long-format PAR diagnosis view (register_par_diag_long)
│   ├── variables_kom.R        # Comorbidity (kom) flags from PAR (add_kom_flags)
│   ├── variables_lmr.R        # ATC medication flags from LMR (add_atc_flags)
│   ├── variables_charlson.R   # Charlson flags and scores from PAR (add_charlson_index)
│   ├── variables_prior_coronary.R # Prior MI / angiography / revascularisation flags
│   ├── variables_rikshia.R    # Index AMI flags from the RIKSHIA discharge diagnoses
│   ├── variables_dm_htn.R     # Diabetes and hypertension composites
│   ├── variables_outcomes.R   # New AMI, stroke, heart failure, MACE
│   ├── variables_scaar.R      # SCAAR procedure flags during a RIKSHIA stay
│   ├── variables_scaar_delays.R     # SCAAR treatment delays
│   ├── variables_scaar_procedures.R # SCAAR angio/PCI and CT tables
│   ├── variables_care_trajectory.R  # Care events and registry presence
│   ├── variables_dors.R       # Death dates and cardiovascular death from DORS
│   ├── variables_rtb.R        # Stub — RTB demographic helpers (not yet active)
│   └── variables_scb.R        # Stub — SCB/LISA socioeconomic helpers (not yet active)
├── subprojects/
│   ├── helpers.R              # Shared helpers (load_cfg, subproject_paths, write_qc_note)
│   ├── run_subproject.R       # Dispatcher (run_subproject("name"))
│   ├── rikshia/
│   │   └── run_project.R      # RIKSHIA pipeline → TAMI4_rikshia_analysis_set.parquet
│   ├── case_comparator/
│   │   └── run_project.R      # Case–comparator pipeline → TAMI4_case_control_{analysis_set,rikshia}.parquet
│   ├── scaar_procedures/
│   │   └── run_project.R      # SCAAR angio/PCI and CT tables
│   └── care_trajectory/
│       └── run_project.R      # Care events and registry presence
└── utils/
    ├── db_connect.R           # DuckDB helpers (get_duckdb_con, register_parquet, register_rtb, …)
    ├── read_manifest.R        # Loads and validates registry_manifest.yaml
    └── registry_paths.R       # Parquet paths from the manifest's tables entries
docs/
├── case_comparator_pipeline.md  # Full pipeline documentation for case_comparator
├── rikshia_pipeline.md          # Full pipeline documentation for rikshia
├── data_dictionary.md           # Variable definitions
├── delivery_v4.md               # What the v4 extract documentation means for the code
├── development_decisions.md     # Design decisions and registry checks
├── scaar_procedures.md          # SCAAR procedure and CT tables
├── care_trajectory.md           # Care events and registry presence
├── legacy_derived_variables.md  # UCR-derived variables and their raw-field crosswalk
└── todo.md                      # Open tasks
resources/
├── variable_definitions_kom.csv  # Comorbidity (kom) code lists for add_kom_flags()
├── variable_definitions_atc.csv  # ATC code definitions for add_atc_flags()
├── variable_definitions_charlson.csv       # Charlson code lists by ICD era (Ludvigsson et al. 2021, see below)
├── variable_definitions_dm_htn.csv         # Diabetes and hypertension composites
├── variable_definitions_outcomes.csv       # Outcome code lists
├── variable_definitions_prior_coronary.csv # Prior MI / revascularisation codes
├── required_parquet_columns.csv            # Columns checked by check_parquet_columns.R
├── code_masking_v4.csv                     # Codes Socialstyrelsen kept, truncated or blanked in v4
└── metadata/                              # code_masking_check.csv, variable_availability.csv (from the masking rules, no data); dataset_summary.yaml (rounded counts for the site)
tests/                            # Synthetic DuckDB checks (stopifnot); run each file with Rscript
registry_manifest.yaml            # Registry metadata (file stems, encoding, notes)
config.yaml.example               # Template for machine-local config
```

### Notes on stubs and unused files

-   `R/linkage/build_cohort.R` — legacy SWEDEHEART-anchored cohort builder; not used by current subprojects
-   `R/variables/variables_rtb.R`, `variables_scb.R` — stub files; RTB/LISA logic is currently inlined in the case–comparator pipeline

------------------------------------------------------------------------

## Subprojects

### `rikshia`

RIKSHIA is the base population (one row per RIKSHIA record; several records for the same admission are all kept and counted in `n_rikshia_rows_same_admission`; a record without an admission date is kept with every index-date variable NA). Adds comorbidity (kom) and Charlson flags (PAR), medication flags (LMR), SCAAR procedure flags, death dates (DORS), emigration, and follow-up time censored at death, emigration or end of study. All processing stays in DuckDB — no `collect()`. See [docs/rikshia_pipeline.md](docs/rikshia_pipeline.md).

**Output:** `derived/subprojects/rikshia/base/TAMI4_rikshia_analysis_set.parquet`

### `case_comparator`

Builds a matched case–comparator dataset from the SCB-delivered matching files. Cases are AMI patients from RIKSHIA; each case has up to 5 matched comparators. Adds emigration censoring, death date, baseline variables (grunduppg, RTB, LISA), comorbidity (kom) and Charlson flags and medication flags. The RIKSHIA clinical columns for the cases are in a separate file, joined on `LopNr` + `Datum`. See [docs/case_comparator_pipeline.md](docs/case_comparator_pipeline.md).

**Output:** `derived/subprojects/case_comparator/base/TAMI4_case_control_analysis_set.parquet` and `TAMI4_case_control_rikshia.parquet`

------------------------------------------------------------------------

## Sources of the code lists

-   **Charlson comorbidity index** (`resources/variable_definitions_charlson.csv`): Ludvigsson JF, Appelros P, Askling J, et al. Adaptation of the Charlson Comorbidity Index for register-based research in Sweden. *Clin Epidemiol.* 2021;13:21–41. doi:[10.2147/CLEP.S282475](https://doi.org/10.2147/CLEP.S282475) (a corrigendum has been published). The lists are transcribed from the authors' reference scripts, version 4 ([bjoroeKI/Charlson-comorbidity-index-revisited](https://github.com/bjoroeKI/Charlson-comorbidity-index-revisited)); that repository declares no licence, so its script is not copied.
-   **Comorbidity (kom) flags** (`resources/variable_definitions_kom.csv`): the definitions of the earlier TOTAL-AMI database (column `old_definition`), with the deviations listed in `notes`.
-   **SCAAR field codings** (`resources/scaar_*_fields.csv`): the SWEDEHEART variable list.
-   **Code masking rules** (`resources/code_masking_v4.csv`): Socialstyrelsen's specification 29065_2020, checked against the delivered data.

## Licence

Copyright © 2026 Christian Reitan and contributors. Licensed under the EUPL (code) and CC BY 4.0 (documentation), as set out below.

-   **Code** (`R/`, `tests/`, `.github/`, `site/` build files and other scripts) is licensed under the **European Union Public Licence v. 1.2** (EUPL-1.2), see [`LICENSE`](LICENSE). The EUPL is available in all EU languages, including Swedish, at <https://joinup.ec.europa.eu/collection/eupl/eupl-text-eupl-12>.
-   **Documentation and code lists** (`docs/`, the text of the site, `resources/`) are licensed under **Creative Commons Attribution 4.0 International** (CC BY 4.0), see [`LICENSE-docs`](LICENSE-docs). This covers the project's own work; content transcribed from other sources keeps its source's terms:
    -   `resources/variable_definitions_charlson.csv` is transcribed from Ludvigsson et al. (2021), published under the Creative Commons Attribution–NonCommercial 3.0 licence (<https://creativecommons.org/licenses/by-nc/3.0/>). Use it on the terms of that source, with attribution.
    -   `resources/code_masking_v4.csv` restates Socialstyrelsen's masking rules (specification 29065_2020); `resources/scaar_procedure_fields.csv` and `scaar_ct_fields.csv` take their codings from the SWEDEHEART variable list; `resources/legacy_derived_variables_crosswalk.csv` and the `old_definition` column of `variable_definitions_kom.csv` describe the earlier TOTAL-AMI database and UCR's derived variables. Cite those sources when you reuse that content.
-   `renv/activate.R` is generated by the renv package (Posit, MIT licence).

Please cite the code when you use it (see below).

## Citing

`CITATION.cff` gives the citation for the code, and GitHub shows it under "Cite this repository". Each release is archived on Zenodo: [10.5281/zenodo.25001754](https://doi.org/10.5281/zenodo.25001754) always resolves to the latest version, and each version has its own DOI on that page (4.7: [10.5281/zenodo.25001755](https://doi.org/10.5281/zenodo.25001755)). In a paper, cite the DOI of the version that was used, so the analysis can be traced to the exact code.

## Funding

TOTAL-AMI is funded by the Swedish Heart-Lung Foundation (Hjärt-Lungfonden).

## Contact

Maintainer: Christian Reitan, PhD. Project owner: Professor Tomas Jernberg. Both at Karolinska Institutet. Questions and suggestions: open an issue in this repository.