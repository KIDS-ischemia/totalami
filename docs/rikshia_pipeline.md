# RIKSHIA Pipeline

**File:** `R/subprojects/rikshia/run_project.R`\
**Entry point:** `run_rikshia_project(end_of_study, overwrite)`

Assembles the RIKSHIA analysis dataset for the TOTAL-AMI study. RIKSHIA is the base population: one row per RIKSHIA registration, AMI or not (see the index AMI flags). There is no comparator population. All heavy joins and aggregations run inside DuckDB (out-of-memory, reading parquet directly). The final dataset is written to parquet directly from DuckDB without ever being loaded into R memory.

*Note: This documentation is just an explanation for the project code. Consider the actual code for exact definitions.*

------------------------------------------------------------------------

## Source files

| View name | Source file / path                   | Description                                    |
|---------------|----------------------------|-----------------------------|
| `rikshia` | `rikshia/sos_rikshia_sephia_physio/` | RIKSHIA/SEPHIA clinical registry (base cohort) |
| `dors`    | `dors/ut_r_dors_42340_2024.parquet`  | Cause-of-death register                        |
| `par_ov`  | `par_ov/ut_r_par_ov_42340_2024/`     | PAR outpatient (used internally by kom flags)  |
| `par_sv`  | `par_sv/ut_r_par_sv_42340_2024/`     | PAR inpatient (used internally by kom flags)   |
| `lmr`     | `lmr/ut_r_lmed_42340_2024/`          | Drug dispensation register                     |
| `senutv`  | `totalami_specific/tj_lev_senutv`    | Emigration dates (censoring)                   |
| `grunduppg` | `totalami_specific/tj_lev_grunduppg` | SCB background table (personnummer flags)    |
| `scaar_procedur` | `scaar/sos_procedur`          | SCAAR procedures (used by SCAAR flags)         |

File names come from the `tables` entries in `registry_manifest.yaml`; a table is read from `<stem>/` (chunked) or `<stem>.parquet`. The paths above are the current delivery's.

------------------------------------------------------------------------

## Pipeline steps

### Step 1 — Register parquet sources

`rikshia` is registered as a DuckDB view. The DORS view is registered by `add_dors_death_dates()` when needed. PAR and LMR views are created lazily inside `add_kom_flags()` and `add_atc_flags()`.

------------------------------------------------------------------------

### Step 2 — Build base cohort from RIKSHIA

RIKSHIA contains one row per registration. `ADMISSION_DATE` (stored as a DATE type) is converted to an integer `Datum` in YYYYMMDD format so downstream PAR/LMR functions (which expect YYYYMMDD integers) work without modification.

RIKSHIA contains every coronary care registration, not only myocardial infarctions. `IndexAMI_main`, `IndexAMI_any` and `IndexAMI_first` (from the raw discharge diagnoses `DIAG1`–`DIAG31`) mark which registrations are AMIs; see `docs/data_dictionary.md`.

RIKSHIA can contain several records for the same admission (same `LopNr` and `Datum`). **All records are kept**; `n_rikshia_rows_same_admission` gives the number of records for that admission so each study can decide how to handle them. Derived variables are computed per `(LopNr, Datum)` and are identical on all records of an admission.

A small share of registrations has no `ADMISSION_DATE` (mostly incomplete registrations, rarely AMIs). They are kept with their RIKSHIA columns, `IndexAMI_main`, `IndexAMI_any` and the personnummer flags, but have no index date, so everything measured from it is NA rather than 0: comorbidity, Charlson, drug, diabetes/hypertension, SCAAR, outcome, death and follow-up columns and `n_rikshia_rows_same_admission`. `IndexAMI_first` is 0 for them. The QC note counts them (`n_rows_no_admission_date`). An admission date before the start of RIKSHIA (1991-01-01) is a typing error and counts as missing; the QC note also gives these separately (`n_rows_admission_before_start`). Every module reads RIKSHIA through `register_rikshia()`, so the rule applies everywhere.

RIKSHIA has \~860 columns. The derivations in steps 2–6 run on a narrow table with one row per record: the record's file name and row number, `LopNr`, `Datum`, `DISCHARGE_DATE` and `DIAG1`–`DIAG31`. The wide columns are read once in step 7 and joined on file name and row number. Carrying the wide rows through the joins and window functions ran out of DuckDB's memory limit on the full delivery (2026-10-08).

------------------------------------------------------------------------

### Step 2c — Personnummer flags from SCB

`AterPNr`, `SenPNr`, `FelSenPNr` and `n_grunduppg_rows` are joined from SCB's background table `tj_lev_grunduppg` by `LopNr`. `register_grunduppg()` gives one row per person (the `SenPNr` = 1 row), so the join does not add rows; only these columns are taken, and a column missing from the delivered table is skipped. `AterPNr` = 1 means SCB judged the personnummer to have been used by more than one person, so register data before the reuse may belong to someone else; `FelSenPNr` = 1 means the latest personnummer is incorrect or incomplete. The flags are kept for studies to use; no records are dropped. See `docs/delivery_v4.md`.

------------------------------------------------------------------------

### Step 3 — All-cause and cardiovascular death dates from DORS

Source: `dors` — `DODSDAT` and `ULORSAK` are used.

For each `(LopNr, Datum)`, the earliest `DODSDAT >= Datum` is `DeathDate` (a death on the index date counts, with 0 days of follow-up; incomplete dates are imputed, see `docs/data_dictionary.md`). The earliest such death where trimmed, upper-case `ULORSAK` begins with `I` is `CVDeathDate` (underlying cause, ICD-10 chapter I). Dates are explicitly cast to integer YYYYMMDD for comparison. `CVDeath_event` is 1 only when `CVDeathDate_date` is on or before the existing all-cause `CensorDate`.

Emigration: `EmigDate` is the first `SenUtvDatum` after `Datum` in `tj_lev_senutv`, as in the case–comparator pipeline. It censors follow-up.

------------------------------------------------------------------------

### Step 4 — Comorbidity (kom) flags from PAR

`add_kom_flags()` (`R/variables/variables_kom.R`) adds the comorbidity flags of the earlier TOTAL-AMI database (UCR's `3_rh_sos_db.sas`, `icd_flaggor.doc`). Code lists are in `resources/variable_definitions_kom.csv`; the variables and codes are listed in `docs/data_dictionary.md`.

Source: `par_ov` (outpatient) and `par_sv` (inpatient), diagnoses unpivoted to long format on `HDIA` + `DIA1`–`DIA30`, and operation codes (`par_op_long`). Codes are matched as prefixes (ICD-9 and ICD-10 in the same columns; KVÅ and older KOP operation codes).

**Date rules:**

- Discharged before index (default, and all operation codes): `UTDATUMA < Datum`; outpatient visits use `INDATUMA`. The index stay does not count.
- Admitted up to index (chronic diseases `kom_copd`, `kom_dementia`, `kom_diabetes`): `INDATUMA <= Datum`, so the index stay counts.

Flags are named `kom_<condition>` (integer 1/0, no match → 0); 31 variables. `kom_dialysis` is 1 from either a diagnosis or an operation code.

------------------------------------------------------------------------

### Step 4b — Charlson comorbidity index from PAR

`add_charlson_index()` (`R/variables/variables_charlson.R`) adds Swedish-adapted Charlson flags and scores from PAR diagnoses before the index date (same date rule as the default kom rule: `UTDATUMA < Datum`). Code lists are in `resources/variable_definitions_charlson.csv`, by ICD-7/8/9/10 era; ICD-9 applies to diagnoses dated before 1998 and ICD-10 from 1997 (overlap kept as in the reference, Ludvigsson et al. 2021).

| Variable | Description |
|----|----|
| `CCI_<condition>` | 0/1 flag per Charlson condition (18 conditions) |
| `CCI_unweighted` | Number of conditions present |
| `CCI_weighted` | Charlson score with the reference weights |

Hierarchy rules: severe liver disease (or mild liver disease plus `liver_special`, e.g. ascites) suppresses mild liver disease; diabetes with chronic complication suppresses diabetes without; metastatic solid tumour suppresses malignancy.

------------------------------------------------------------------------

### Step 5 — LMR medication flags

Source: `lmr/ut_r_lmed_42340_2024/` — columns `LopNr`, `ATC`, `EDATUM`

**Inclusion rule:** dispensation date strictly within `(Datum − lookback_days, Datum)`. Default lookback is 180 days (`col_suffix = "_6m"`).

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

------------------------------------------------------------------------

### Creatinine and eGFR

`add_creatinine_egfr()` (`R/variables/variables_rikshia.R`) adds `Creatinine_first`, `Creatinine_day` and `eGFR_first` (CKD-EPI 2021) from UCR's copy of the first creatinine sample (`D_S_CREATININ`, `D_CREATDATE`). Definitions: `docs/data_dictionary.md`.

------------------------------------------------------------------------

### Education, income, civil status and country of birth

`add_lisa_income()` adds `LISA_year` (the year before index, capped at the latest LISA year) and `DispInk_harm`, `DispInkFam_harm` and `DispInkKE_harm`; the raw `DispInk*` columns are not added here. `add_birth_region()` adds `Born_abroad`, `Birth_region` and `Birth_country_group` (SCB's own groups) from `tj_lev_grunduppg`; they do not depend on the index date and are kept for registrations without one. `add_rtb_baseline()` (`R/variables/variables_rtb.R`) adds `RTB_year` and `Civil_cat` (civil status in four groups) from RTB in the year before index. `add_education()` (`R/variables/variables_scb.R`) adds `Education_level` (1–7), `Education_3cat` and `Education_year` from LISA: the latest year up to the year before index with a known level. Definitions: `docs/data_dictionary.md`.

------------------------------------------------------------------------

### Composite diabetes and hypertension; outcomes

`add_dm_htn_flags()` adds `DM_diagnosis`, `DM_drug`, `DM`, `HTN_diagnosis`, `HTN_drug`, `HTN_explaining_diagnosis`, `HTN` and `LMR_complete_lookback`. `add_outcome_dates()` adds `AMIDate` (days 1–30: new RIKSHIA admission after the index stay, which follows chains of transfers; later: PAR main diagnosis), `IndexStayEndUnknown` (1 when the end of the index stay is unknown, so no RIKSHIA AMI is counted in days 1–30), `StrokeDate` and `HFHospDate` (PAR main diagnosis, more than 7 days after index). `MACEDate` is 3-point MACE (CV death, AMI, stroke) and `MACEHFDate` adds HF hospitalisation. The follow-up step adds `<X>_event` and `<X>_days` for AMI, Stroke, HFHosp, MACE and MACEHF, censored at `CensorDate`. Definitions: `docs/data_dictionary.md`.

------------------------------------------------------------------------

### Step 6 — Compute follow-up

All date arithmetic runs inside DuckDB, and the derived variables are stored in a temporary DuckDB table (`rikshia_derived`). Nothing is loaded into R.

Integer YYYYMMDD columns are converted to DATE with `try_strptime(CAST(col AS VARCHAR), '%Y%m%d')::DATE`; a value that is not a valid date becomes NULL and is counted in the QC note.

| Derived variable | Formula                                                              |
|-----------------|-------------------------------------------------------|
| `Datum_date`     | `Datum` parsed to DATE                                               |
| `DeathDate_date` | `DeathDate` parsed to DATE                                           |
| `EmigDate_date`  | `EmigDate` parsed to DATE                                            |
| `CensorDate`     | `LEAST(DeathDate_date, EmigDate_date, end_of_study)` (NULLs ignored) |
| `Death_event`    | `1` if `DeathDate IS NOT NULL AND DeathDate_date <= CensorDate`      |
| `FollowUpDays`   | `DATEDIFF('day', Datum_date, CensorDate)`                            |
| `FollowUpYears`  | `FollowUpDays / 365.25`                                              |

A small `dbGetQuery` aggregation on the written file gives the counts for the QC note (`n_rows`, `n_patients`, records of duplicated admissions, deaths) — this is the only data pulled into R.

------------------------------------------------------------------------

### Step 7 — Write output

The wide RIKSHIA columns (all except `ADMISSION_DATE`, which is replaced by `Datum`) are joined to `rikshia_derived` per record, and DuckDB writes the result to local disk with `COPY (...) TO ... (FORMAT PARQUET)`. The file is then copied to:

```         
derived/subprojects/rikshia/base/TAMI4_rikshia_analysis_set.parquet
```

A QC summary is written to `derived/subprojects/rikshia/qc/summary.txt` with counts of patients and death events.

------------------------------------------------------------------------

## Key variables in the output dataset

| Variable                      | Type    | Source    | Description                                                |
|------------|------------|------------|-------------------------------------|
| `LopNr`                       | integer | rikshia   | Person ID                                                  |
| `Datum`                       | integer | rikshia   | Index date as YYYYMMDD integer (original)                  |
| `Datum_date`                  | Date    | derived   | Index date as DATE                                         |
| `DeathDate`                   | integer | dors      | Date of death as YYYYMMDD                                   |
| `DeathDate_date`              | Date    | derived   | Date of death as DATE                                      |
| `CVDeathDate`                 | integer | dors      | Earliest death on or after index with underlying `ULORSAK` starting `I` |
| `CVDeathDate_date`            | Date    | derived   | Cardiovascular death date parsed to DATE                   |
| `n_rikshia_rows_same_admission` | integer | derived | Number of RIKSHIA records with the same `LopNr` and `Datum`; NA without an admission date |
| `AterPNr`, `SenPNr`, `FelSenPNr` | integer | grunduppg | Personnummer flags from SCB (reused; latest; incorrect latest) |
| `n_grunduppg_rows`            | integer | grunduppg | Rows the person had in `tj_lev_grunduppg` (2 after a change of personnummer) |
| `EmigDate`                    | integer | senutv    | First emigration after index, YYYYMMDD                     |
| `EmigDate_date`               | Date    | derived   | `EmigDate` as DATE                                         |
| `CensorDate`                  | Date    | derived   | `min(DeathDate_date, EmigDate_date, end_of_study)`         |
| `Death_event`                 | integer | derived   | `1` if died before/at censor date                          |
| `CVDeath_event`               | integer | derived   | `1` if `CVDeathDate_date <= CensorDate`, else `0`           |
| `FollowUpDays`                | integer | derived   | Days from index to censor                                  |
| `FollowUpYears`               | double  | derived   | `FollowUpDays / 365.25`                                    |
| `kom_*`                       | integer | par_ov/sv | 31 comorbidity flags (0/1), PAR diagnoses/operations before index |
| `CCI_*`                       | integer | par_ov/sv | Charlson flags (0/1), `CCI_unweighted`, `CCI_weighted`     |
| `LMR_*_6m`                    | integer | lmr       | 14 medication flags (0/1), dispensed in 6 months pre-index |
| `SCAAR_*`                     | various | scaar     | Procedure flags during the stay (see variables_scaar.R)    |
| *(all other RIKSHIA columns)* | various | rikshia   | \~860 admission, follow-up and physiotherapy variables     |

Key column groups in RIKSHIA:

| Prefix | Description                                                                                 |
|-------------|-----------------------------------------------------------|
| (none) | Admission and in-hospital variables (ECG, vitals, meds at admission, diagnoses, procedures) |
| `fo1_` | SEPHIA follow-up 1, 6–10 weeks after the infarction                                         |
| `fo2_` | SEPHIA follow-up 2, 12–14 months after the infarction                                       |
| `ph1_` | Physiotherapy assessment 1                                                                  |
| `ph2_` | Physiotherapy assessment 2                                                                  |

------------------------------------------------------------------------

## Re-running

``` r
source("R/subprojects/rikshia/run_project.R")
run_rikshia_project()                              # use end_of_study from config.yaml
run_rikshia_project(overwrite = TRUE)              # force rebuild
run_rikshia_project(end_of_study = as.Date("2024-10-31"))
```