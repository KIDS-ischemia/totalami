# Case–Comparator Pipeline

**File:** `R/subprojects/case_comparator/run_project.R`\
**Entry point:** `run_case_comparator_project(end_of_study, overwrite)`

Assembles the analysis dataset for the TOTAL-AMI case–comparator study. Everything runs inside DuckDB, which reads Parquet directly and spills to disk when needed; nothing is pulled into R. The output is two files: the analysis set (one row per person and matched set) and the RIKSHIA records for the cases (one row per case admission).

*Note: This documentation is just an explanation for the project code. Consider the actual code for exact definitions.*

------------------------------------------------------------------------

## Source files

| View name   | Source file / path                                 | Description                                   |
|---------------|----------------------------------|-----------------------|
| `koppl`     | `totalami_specific/tj_lev_kopplkontroller.parquet` | Matching file: case–comparator pairs          |
| `senutv`    | `totalami_specific/tj_lev_senutv.parquet`          | Emigration dates per person                   |
| `grunduppg` | `totalami_specific/tj_lev_grunduppg.parquet`       | Extra baseline vars from SCB merge            |
| `dors`      | `dors/ut_r_dors_42340_2024.parquet`                | Cause-of-death register                       |
| `rikshia`   | `rikshia/sos_rikshia_sephia_physio/`               | RIKSHIA/SEPHIA clinical registry              |
| `rtb`       | `rtb/tj_lev_rtb_<year>.parquet` (one per year)     | Population register snapshots                 |
| `lisa`      | `lisa/tj_lev_lisa_<year>.parquet` (one per year)   | LISA socioeconomic register                   |
| `par_ov`    | `par_ov/ut_r_par_ov_42340_2024/`                   | PAR outpatient (used internally by kom flags) |
| `par_sv`    | `par_sv/ut_r_par_sv_42340_2024/`                   | PAR inpatient (used internally by kom flags)  |
| `lmr`       | `lmr/ut_r_lmed_42340_2024/`                        | Drug dispensation register                    |

Year-split registries (RTB, LISA) use `register_parquet_with_year()` / `register_rtb()` / `register_lisa()` which add a `Year` column extracted from the filename via regex and set `union_by_name = true` to handle schema drift across years. The year is taken from the file name only.

File names come from the `tables` entries in `registry_manifest.yaml`; a table is read from `<stem>/` (chunked) or `<stem>.parquet`. RTB and LISA are read as whole directories of yearly files.

------------------------------------------------------------------------

## Pipeline steps

### Step 1 — Register parquet sources

All source files are registered as DuckDB views so subsequent dbplyr operations translate to SQL executed out-of-memory.

------------------------------------------------------------------------

### Step 2 — Pivot koppl to long format

`tj_lev_kopplkontroller` has one row per matched pair `(LopNr, LopNrKontroll, Datum)`. This is reshaped so each person (case or comparator) has their own row.

**Cases** (`Fall = 1`): - One row per unique `(LopNr, Datum)` (deduped with `row_number() == 1` per `MatchId`) - `Sekvens` set to `NA` (cases have no sequence number)

**Comparators** (`Fall = 0`): - `LopNrKontroll` renamed to `LopNr` - `Sekvens` retained (position in the matched set: 1, 2, … up to 5)

`MatchId` is a string key `"<LopNr>_<Datum>"` linking each comparator back to their case.

------------------------------------------------------------------------

### Step 3 — Emigration date (secondary censoring)

Source: `tj_lev_senutv` (`LopNr`, `SenUtvDatum`)

For each `(LopNr, Datum)` pair, the earliest `SenUtvDatum > Datum` is taken as `EmigDate`. Used as a secondary censoring date in follow-up calculations.

------------------------------------------------------------------------

### Step 4 — All-cause and cardiovascular death dates from DORS

Source: `dors` — `DODSDAT` and `ULORSAK` are used.

For each `(LopNr, Datum)`, the earliest `DODSDAT >= Datum` is `DeathDate` (a death on the index date counts, with 0 days of follow-up; incomplete dates are imputed, see `docs/data_dictionary.md`). The earliest such death where trimmed, upper-case `ULORSAK` begins with `I` is `CVDeathDate` (underlying cause, ICD-10 chapter I). `CVDeath_event` is 1 only when `CVDeathDate_date` is on or before `CensorDate`; all-cause death, emigration, and end of study remain the cohort's censoring limits.

------------------------------------------------------------------------

### Step 5 — Extra baseline variables from grunduppg

Source: `tj_lev_grunduppg` — joined on `LopNr` only (no date; these are time-invariant flags assigned by SCB at delivery).

`Kontroll` is renamed to `is_comparator_at_any_time`.

A person who changed personnummer can have two rows in `tj_lev_grunduppg` (`SenPNr` 1 for the latest personnummer, 0 for the earlier one); SCB left these duplicates in the delivery (technical report 254 985/898 768-7, section 2.3.3). `register_grunduppg()` keeps the `SenPNr` = 1 row, as SCB suggests, so the join gives one row per person. On the full delivery about 20,000 persons had a second row; before this was handled (2026-10-08) they made about 16,000 extra rows in the analysis set, most of them comparator rows.

| Column                      | Description                                      |
|---------------------|---------------------------------------------------|
| `AterPNr`                   | 1 if SCB judges the personnummer to have belonged to more than one person (e.g. reassigned to an immigrant) |
| `SenPNr`                    | 1 for the latest personnummer                    |
| `FelSenPNr`                 | 1 if the latest personnummer is incorrect or incomplete |
| `n_grunduppg_rows`          | Rows the person had in `tj_lev_grunduppg` (2 after a change of personnummer) |
| `Ovriga_AMI_IV`             | Other AMI IV study participation flag            |
| `UtlSvBakg`                 | Foreign/Swedish background                       |
| `FodelselandGrp`            | Country-of-birth group                           |
| `is_comparator_at_any_time` | Was ever selected as a comparator in the dataset |

------------------------------------------------------------------------

### Step 5b — RTB baseline variables

Source: `rtb/tj_lev_rtb_<year>.parquet`

Joined on `(LopNr, RTB_year)` where `RTB_year` is the year **before** the index date, capped at the latest RTB year in the data (computed at run time, as for LISA). RTB is the population registered on 31 December of each year, so the index year's file describes the person after the index date and leaves out everyone who died that year; that would leave the values missing for cases who died soon after their AMI while their comparators have them. The year before index is the last snapshot before index. RTB runs to 2021 in v4, so every index date up to 2022 uses the year before it and the cap does not bind. `RTB_year` in the output is the year used.

`add_rtb_baseline()` (`R/variables/variables_rtb.R`) makes this join and adds `Civil_cat`: civil status in four groups (married or registered partner, unmarried, divorced, widowed) from RTB's digit codes (to 1997) and letter codes (from 1998).

Columns: `Alder` (age; unified from `Alder`/`Alderslut` across years), `Civil`, `Forsamling`, `Kommun`, `Lan`, `Kon`

The pipeline selects only: `Civil`, `Forsamling`, `Kommun`

A few hundred persons have two rows in the same RTB or LISA year on the full delivery. The views give one row per `(LopNr, Year)`: a value is kept when the rows agree and set to NA when they disagree, as SCB suggests for conflicting values (`one_row_per_key_sql()` in `R/utils/db_connect.R`).

------------------------------------------------------------------------

### Step 5c — LISA baseline variables

Source: `lisa/tj_lev_lisa_<year>.parquet`

Joined on `LopNr` and `LISA_year`, the calendar year **before** the index date, capped at the latest LISA year in the data. Income for a year is final only after the year has ended, so the year before index is the last complete year at index. LISA in this delivery ends in 2020 and index dates in early 2022, so index dates in 2022 use 2020 (the cap is computed at run time as `MAX(Year)` of the `lisa` view, not hard-coded). `LISA_year` in the output is the year used.

`add_lisa_income()` (`R/variables/variables_scb.R`) sets `LISA_year`, keeps the raw `DispInk*` columns of that year and adds `DispInk_harm` and `DispInkFam_harm` (the new definition from 2004, the old one before) and `DispInkKE_harm` (`DispInkKE`, one scale from 1998). Education is added by `add_education()` (`R/variables/variables_scb.R`), also in the rikshia pipeline: `Education_level` (1–7), `Education_3cat` and `Education_year`, from the latest LISA year up to the year before index with a known level. The level is `Sun2000niva_old` to 2018 and `Sun2020Niva_Old` from 2019.

Income variables changed names across delivery years:

| Period    | Column name    | Description              |
|-----------|----------------|--------------------------|
| 1990–2003 | `DispInk`      | Disposable income        |
| 1990–2003 | `DispInkFam`   | Family disposable income |
| 2004+     | `DispInk04`    | Disposable income        |
| 2004+     | `DispInkFam04` | Family disposable income |
| 2004+     | `DispInkKE`    | Disposable income (KE)   |
| 2004+     | `DispInkKE04`  | Disposable income KE04   |

The pipeline selects all `DispInk*` columns; rows from years where a column did not exist will have `NA`.

------------------------------------------------------------------------

### Step 6 — Comorbidity (kom) flags from PAR

`add_kom_flags()` (`R/variables/variables_kom.R`) adds the comorbidity flags of the earlier TOTAL-AMI database (UCR's `3_rh_sos_db.sas`, `icd_flaggor.doc`). Code lists are in `resources/variable_definitions_kom.csv`; the variables and codes are listed in `docs/data_dictionary.md`.

Source: `par_ov` (outpatient) and `par_sv` (inpatient), diagnoses unpivoted to long format on `HDIA` + `DIA1`–`DIA30`, and operation codes (`par_op_long`). Codes are matched as prefixes (ICD-9 and ICD-10 in the same columns; KVÅ and older KOP operation codes).

**Date rules:**

- Discharged before index (default, and all operation codes): `UTDATUMA < Datum`; outpatient visits use `INDATUMA`. The index stay does not count.
**In this dataset every flag uses "discharged before index"; the index stay never counts.** Cases have a hospital stay on the index date and comparators do not, so the RIKSHIA cohort's rule for chronic diseases (admitted up to index, index stay counts) would favour the cases. The three flags that use that rule in RIKSHIA are renamed here: `kom_copd_before_index`, `kom_dementia_before_index`, `kom_diabetes_before_index` (`add_kom_flags(index_stay_counts = FALSE)`). `summary.txt` records the rule (`kom_date_rule`, `kom_renamed`).

Flags are named `kom_<condition>` (integer 1/0, no match → 0); 31 variables. `kom_dialysis` is 1 from either a diagnosis or an operation code.

------------------------------------------------------------------------

### Step 6b — Charlson comorbidity index from PAR

`add_charlson_index()` (`R/variables/variables_charlson.R`) adds Swedish-adapted Charlson flags and scores from PAR diagnoses before the index date (same date rule as the default kom rule: `UTDATUMA < Datum`). Code lists are in `resources/variable_definitions_charlson.csv`, by ICD-7/8/9/10 era; ICD-9 applies to diagnoses dated before 1998 and ICD-10 from 1997 (overlap kept as in the reference, Ludvigsson et al. 2021).

| Variable | Description |
|----|----|
| `CCI_<condition>` | 0/1 flag per Charlson condition (18 conditions) |
| `CCI_unweighted` | Number of conditions present |
| `CCI_weighted` | Charlson score with the reference weights |

Hierarchy rules: severe liver disease (or mild liver disease plus `liver_special`, e.g. ascites) suppresses mild liver disease; diabetes with chronic complication suppresses diabetes without; metastatic solid tumour suppresses malignancy.

------------------------------------------------------------------------

### Step 7 — LMR medication flags

Source: `lmr/ut_r_lmed_42340_2024/` — columns `LopNr`, `ATC`, `EDATUM`

**Inclusion rule:** dispensation date strictly within `(Datum - lookback_days, Datum)`. Default lookback is 180 days (`col_suffix = "_6m"`).

Flags are named `LMR_<variable_name><col_suffix>` (integer 1/0, NA → 0).

| Variable                        | ATC codes (any product containing the substance)                         | Description                         |
|---------------------------------|---------------------------------------------------------------------------|-------------------------------------|
| `LMR_statin_6m`                 | C10AA\*, C10BA (all except C10BA10), C10BX\*                             | Any statin-containing product       |
| `LMR_ezetimibe_6m`              | C10AX09; C10BA02/05/06/10/11/12/13/15                                     | Any ezetimibe-containing product    |
| `LMR_bempedoic_acid_6m`         | C10AX15, C10BA10                                                          | Any bempedoic acid-containing product |
| `LMR_pcsk9_inhibitor_6m`        | C10AX13, C10AX14, C10AX16                                                 | Evolocumab, alirocumab, inclisiran  |
| `LMR_fibrates_6m`               | C10AB\*; C10BA03/04/09/12/14/15/16                                       | Any fibrate-containing product      |
| `LMR_bile_acid_sequestrants_6m` | C10AC01, C10AC02, C10AC04                                                 | Bile acid sequestrants              |
| `LMR_lipid_lowering_6m`         | C10\*                                                                    | Any lipid-lowering product          |
| `LMR_aspirin_6m`                | B01AC06, B01AC56; C10BX01/02/04/05/06/08/12                               | Any low-dose ASA product            |
| `LMR_p2y12_inhibitor_6m`        | B01AC04/05/22/24                                                          | Clopidogrel/ticlopidine/prasugrel/ticagrelor |
| `LMR_beta_blocker_6m`           | C07\*, C10BX22                                                           | Any beta blocker-containing product |
| `LMR_acei_arb_6m`               | C09A/B/C/D\*; C10BX with ACE inhibitor or ARB                            | Any ACEi- or ARB-containing product |
| `LMR_aldosterone_antagonist_6m` | C03DA01–C03DA05                                                           | Aldosterone antagonist              |
| `LMR_non_lipid_lld_6m`          | C10AB/AC/AD/AX\*, C10BA\*                                               | Any non-statin lipid-lowering product |
| `LMR_anticoagulant_6m`          | B01AA03, B01AE07, B01AF01–04                                              | Warfarin and DOACs                  |

Each variable means "dispensed any product containing the substance", so single agents and fixed-dose combinations both count. A combination product sets every flag it contains (e.g. C10BX06 atorvastatin + ASA + ramipril sets statin, aspirin and ACEi/ARB). Exact code lists are in `resources/variable_definitions_atc.csv`.

To add a second window (e.g. 12 months), call `add_atc_flags()` again with `lookback_days = 365, col_suffix = "_12m"`.

------------------------------------------------------------------------

### Composite diabetes and hypertension; outcomes

`add_dm_htn_flags()` adds `DM_diagnosis`, `DM_drug`, `DM`, `HTN_diagnosis`, `HTN_drug`, `HTN_explaining_diagnosis`, `HTN` and `LMR_complete_lookback`. `add_outcome_dates()` adds `AMIDate` (days 1–30: new RIKSHIA admission after the index stay, which follows chains of transfers; later: PAR main diagnosis), `IndexStayEndUnknown` (1 when the end of the index stay is unknown, so no RIKSHIA AMI is counted in days 1–30), `StrokeDate` and `HFHospDate` (PAR main diagnosis, more than 7 days after index). `MACEDate` is 3-point MACE (CV death, AMI, stroke) and `MACEHFDate` adds HF hospitalisation. The follow-up step adds `<X>_event` and `<X>_days` for AMI, Stroke, HFHosp, MACE and MACEHF, censored at `CensorDate`. Definitions: `docs/data_dictionary.md`.

------------------------------------------------------------------------

### Step 8 — Compute follow-up

Computed in DuckDB. Dates are converted from integer `YYYYMMDD` to DATE; values that are not valid dates become `NULL` and are counted in `summary.txt` (`n_rows_unparsed_dates`).

| Derived variable | Formula                                                 |
|------------------|------------------------------------------------------|
| `CensorDate`     | earliest of `DeathDate`, `EmigDate`, `end_of_study`     |
| `Death_event`    | `1` if `DeathDate <= CensorDate`, else `0`              |
| `FollowUpDays`   | `CensorDate − Datum` (integer days)                     |
| `FollowUpYears`  | `FollowUpDays / 365.25`                                 |

------------------------------------------------------------------------

### Step 8b — RIKSHIA records for the cases

Source: `rikshia/sos_rikshia_sephia_physio/` — all \~860 columns.

The RIKSHIA columns are not joined onto the analysis set. They go to a separate file with one row per case admission, `TAMI4_case_control_rikshia.parquet`, which is joined to the analysis set on `LopNr` + `Datum` when needed. Joining them onto every row of the analysis set, where they would be empty for all comparators, made the final write stall on the full delivery (2026-10-08).

RIKSHIA can hold several records for the same admission (`LopNr` and `ADMISSION_DATE`). One is kept, the first in file order, and `n_rikshia_rows_same_admission` gives how many there were; it is in both files. The rikshia subproject keeps all records. The record is chosen on narrow keys (file name and row number) so the wide rows are never sorted; the wide columns are then read once for the chosen records.

Key column groups in RIKSHIA:

| Prefix | Description                                                                                 |
|---------------|---------------------------------------------------------|
| (none) | Admission and in-hospital variables (ECG, vitals, meds at admission, diagnoses, procedures) |
| `fo1_` | SEPHIA follow-up 1, 6–10 weeks after the infarction                                         |
| `fo2_` | SEPHIA follow-up 2, 12–14 months after the infarction                                       |
| `ph1_` | Physiotherapy assessment 1                                                                  |
| `ph2_` | Physiotherapy assessment 2                                                                  |

------------------------------------------------------------------------

### Step 9 — Write output

Both files are written by DuckDB to local disk first and then copied to:

```
derived/subprojects/case_comparator/base/TAMI4_case_control_analysis_set.parquet
derived/subprojects/case_comparator/base/TAMI4_case_control_rikshia.parquet
```

A QC summary is written to `derived/subprojects/case_comparator/qc/summary.txt` with counts of cases, comparators, deaths, imputed death dates, cases without a RIKSHIA record (`n_cases_without_rikshia`), rows in the RIKSHIA file and the DuckDB limits used.

To add RIKSHIA variables to the analysis set:

``` r
library(dplyr)
base <- "derived/subprojects/case_comparator/base"
analysis <- arrow::open_dataset(file.path(base, "TAMI4_case_control_analysis_set.parquet"))
rikshia  <- arrow::open_dataset(file.path(base, "TAMI4_case_control_rikshia.parquet"))
analysis |>
  left_join(rikshia |> select(LopNr, Datum, LVEF), by = c("LopNr", "Datum")) |>
  collect()
```

Comparators get no match; a comparator who also has a RIKSHIA admission on the same date would, so restrict to `Fall == 1` if that matters.

------------------------------------------------------------------------

## Key variables in the analysis set

The RIKSHIA file has `LopNr`, `Datum` (= `ADMISSION_DATE`), `n_rikshia_rows_same_admission` and all RIKSHIA columns except `LopNr`.

| Variable                    | Type    | Source    | Description                                                  |
|--------------|-------------|-------------|--------------------------------|
| `MatchId`                   | string  | derived   | `"<LopNr>_<Datum>"` — links comparators to their case        |
| `LopNr`                     | integer | koppl     | Person ID                                                    |
| `Datum`                     | Date    | koppl     | Index date (AMI admission date for cases)                    |
| `Sekvens`                   | integer | koppl     | Comparator sequence number (1–5); `NA` for cases             |
| `Fall`                      | integer | derived   | `1` = case, `0` = comparator                                 |
| `FoddAr`                    | integer | koppl     | Year of birth                                                |
| `Kon`                       | integer | koppl     | Sex (1 = male, 2 = female)                                   |
| `Lan`                       | integer | koppl     | County code at index date                                    |
| `EmigDate`                  | Date    | senutv    | First emigration date after index (censoring)                |
| `DeathDate`                 | Date    | dors      | Date of death (first after index date)                       |
| `CVDeathDate`               | integer | dors      | Earliest death on or after index with underlying `ULORSAK` starting `I` |
| `CVDeathDate_date`          | Date    | derived   | Cardiovascular death date parsed to DATE                     |
| `CensorDate`                | Date    | derived   | `min(DeathDate, EmigDate, end_of_study)`                     |
| `Death_event`               | integer | derived   | `1` if died before/at censor date                            |
| `CVDeath_event`             | integer | derived   | `1` if `CVDeathDate_date <= CensorDate`, else `0`            |
| `FollowUpDays`              | integer | derived   | Days from index to censor                                    |
| `FollowUpYears`             | double  | derived   | `FollowUpDays / 365.25`                                      |
| `is_comparator_at_any_time` | integer | grunduppg | Ever selected as comparator in the dataset                   |
| `UtlSvBakg`                 | text    | grunduppg | Foreign/Swedish background (11 born abroad; 12, 21, 22 born in Sweden with two, one or no parents born abroad) |
| `FodelselandGrp`            | text    | grunduppg | Country-of-birth group (Sverige, Norden utom Sverige, …)     |
| `Born_abroad`, `Birth_region`, `Birth_country_group` | integer | derived | Born abroad (0/1), region of birth in four groups, and SCB's eleven groups as codes (`add_birth_region()`; labels in `resources/category_labels.csv`) |
| `Civil`                     | integer | rtb       | Civil status in `RTB_year`                                   |
| `Forsamling`                | integer | rtb       | Parish code in `RTB_year`                                    |
| `Kommun`                    | integer | rtb       | Municipality code in `RTB_year`                              |
| `RTB_year`                  | integer | derived   | RTB year used: year before index, at most the latest RTB year |
| `DispInk` / `DispInk04`     | double  | lisa      | Disposable income in `LISA_year` (column name varies by year) |
| `LISA_year`                 | integer | derived   | LISA year used: year before index, at most the latest LISA year |
| `kom_*`                     | integer | par_ov/sv | 31 comorbidity flags (0/1), PAR diagnoses/operations from stays that ended before index; COPD, dementia and diabetes as `kom_*_before_index` |
| `CCI_*`                     | integer | par_ov/sv | Charlson flags (0/1), `CCI_unweighted`, `CCI_weighted`       |
| `n_rikshia_rows_same_admission` | integer | derived | RIKSHIA records for the case's admission (cases only; `NA` if none) |
| `case_without_rikshia` | integer | derived | 1 on every row of a matched set whose case has no RIKSHIA registration on the index date (well under one per cent of the sets in v4, most with the placeholder date 1969-01-01) |
| `LMR_*_6m`                  | integer | lmr       | 14 medication flags (0/1), dispensed in 6 months pre-index   |

------------------------------------------------------------------------

## Re-running

``` r
source("R/subprojects/case_comparator/run_project.R")
run_case_comparator_project()                        # use end_of_study from config.yaml
run_case_comparator_project(overwrite = TRUE)        # force rebuild
run_case_comparator_project(end_of_study = as.Date("2024-10-31"))
```