# Data Dictionary

This document lists all derived variables, their definitions, source registries, and any relevant notes. Update this file whenever a variable is added or modified.

---

## Conventions

- All variables are relative to the row's index date `Datum`: the RIKSHIA admission date in the rikshia dataset, the case's index date from the matching file in case_comparator.
- **Baseline variables** use data *before* the index date (see each variable's window).
- **Follow-up variables** use data *after* the index date.
- Rows: the rikshia dataset has one row per RIKSHIA record, so `LopNr` + `Datum` can repeat (several records of one admission) and `Datum` is NA for records without an admission date, or with one before the start of RIKSHIA in 1991, which is a typing error (every index-date variable is then NA). case_comparator has one row per `MatchId` + `LopNr`.

---

## Variables

### Diagnosis-based (PAR)

**Availability in the current delivery.** Socialstyrelsen truncates or blanks some diagnosis codes, and the rules differ per delivery (`code_masking` in `registry_manifest.yaml`; v4: `resources/code_masking_v4.csv`). Each Charlson condition (ICD-9 and ICD-10 lists) and each `kom_*` flag gets a status from these rules, listed in `resources/metadata/variable_availability.csv` (`variable_availability()` in `R/ingest/check_code_masking.R`):

- **available**: every code is delivered; the flag is 0/1 as defined.
- **partial**: some codes are lost; the flag is 0/1 but undercounts.
- **unavailable**: every code is lost; the condition cannot be identified, so the flag is **NA** for everyone (0 would say that nobody has it).

In v4 `CCI_hemiplegia` is unavailable (NA). `CCI_unweighted` and `CCI_weighted` count an unavailable condition as 0, so the scores are never NA because of masking; they are the index without that condition. Partial in v4: `CCI_dementia`, `CCI_cerebrovascular_disease`, `CCI_mild_liver_disease`, `CCI_renal_disease`, `CCI_rheumatic_disease`, `CCI_peripheral_vascular_disease`, `CCI_aids` and the `liver_special` helper (R18 lost, ICD-9 789F kept). A delivery with its own rules file recomputes the status, with no code changes.

| Variable | Definition | Source | Lookback / Follow-up | Added | Notes |
|---|---|---|---|---|---|
| `CCI_<condition>` | 1 if any PAR diagnosis (any position) matches the condition's code list for the diagnosis's ICD era; 18 conditions | PAR `HDIA`, `DIA1`–`DIA30`, `UTDATUMA` (outpatient `INDATUMA`) | Before index (`UTDATUMA < Datum`), no lower limit | 2026-10-06 | Code lists in `resources/variable_definitions_charlson.csv` (Ludvigsson et al. 2021). ICD-7 before 1969, ICD-8 1969–1986, ICD-9 1987–1997, ICD-10 from 1997 (1997 overlap kept). Hierarchies: severe over mild liver disease (mild + `liver_special` counts as severe), diabetes with over without complication, metastatic tumour over malignancy |
| `CCI_hemiplegia` | Charlson hemiplegia/paraplegia (G114, G80–G83; ICD-9 342–344) | PAR | Before index | 2026-10-06 | **Unavailable in v4 (NA).** Every code is blanked, so the flag is NA; the scores count it as 0. See `docs/delivery_v4.md` |
| `CCI_dementia` | Charlson dementia (F00–F03, F051, G30, G311, G319; ICD-9 290, 294B, 331) | PAR | Before index | 2026-10-06 | **Partial in v4.** Only G30 (and ICD-9 290/294B) remain; see `docs/delivery_v4.md` |
| `CCI_cerebrovascular_disease` | Charlson cerebrovascular disease (G45, I60–I64, I67, I69; ICD-9 430–438) | PAR | Before index | 2026-10-06 | **Partial in v4.** TIA (G45) and ICD-9 437/438 blanked; see `docs/delivery_v4.md` |
| `CCI_mild_liver_disease`, `CCI_severe_liver_disease` | Charlson liver disease | PAR | Before index | 2026-10-06 | **Partial in v4** (mild liver disease). Viral hepatitis (B15–B19, ICD-9 070) and ascites (R18, `liver_special`) blanked; see `docs/delivery_v4.md` |
| `CCI_renal_disease` | Charlson renal disease | PAR | Before index | 2026-10-06 | **Partial in v4.** N03x/N05x/N250 truncated, ICD-9 V-codes blanked; see `docs/delivery_v4.md` |
| `PRIOR_revasc_status` | Status after CABG or PCI (Z951, Z955) | PAR | Before index | | v4: codes masked, see `docs/delivery_v4.md`. Blanked; prior revascularisation comes from KVÅ and SCAAR only |
| `CCI_unweighted` | Number of `CCI_<condition>` flags equal to 1 | Derived | Before index | 2026-10-06 | `liver_special` is not counted. An NA (unavailable) condition counts as 0 |
| `CCI_weighted` | Sum of flags × Charlson weight | Derived | Before index | 2026-10-06 | Weights in the definitions file (1, 2, 3 or 6). An NA (unavailable) condition counts as 0 |
| `CCI_any_mild_liver_disease`, `CCI_any_severe_liver_disease`, `CCI_any_diabetes_without_chronic_complication`, `CCI_any_malignancy` | Flag before the Charlson hierarchy: 1 if the person has a code for the condition, whatever else they have | PAR | Before index | 2026-10-09 | Not part of `CCI_unweighted` or `CCI_weighted`. `CCI_any_severe_liver_disease` counts severe-liver codes only (mild + `liver_special` does not set it) |

### Comorbidity before index (`kom_*`, PAR)

Code lists: `resources/variable_definitions_kom.csv`. Function: `add_kom_flags()` (`R/variables/variables_kom.R`). Added 2026-10-09; replaces the earlier `ICD_*` flags.

The definitions come from the earlier TOTAL-AMI database (UCR's SAS program `3_rh_sos_db.sas`, documented in `icd_flaggor.doc`). A flag is 1 (else 0) when PAR has a code that starts with one of the listed codes, in any diagnosis position (`HDIA`, `DIA1`–`DIA30`) or operation column, inpatient or outpatient, under one of two date rules:

- **Discharged before index** (default): discharge date `UTDATUMA` < `Datum`; the index stay does not count. Outpatient visits have no `UTDATUMA`; `INDATUMA` is used. Operation codes always use this rule.
- **Admitted up to index** (chronic diseases: `kom_copd`, `kom_dementia`, `kom_diabetes`): admission date `INDATUMA` ≤ `Datum`, so a diagnosis recorded during the index stay counts.

**The case–comparator set uses "discharged before index" for every flag** (`add_kom_flags(index_stay_counts = FALSE)`, decided 2026-10-09). Cases have a hospital stay on the index date and comparators do not, so counting the index stay would favour the cases. The three chronic-disease flags therefore have other names there: `kom_copd_before_index`, `kom_dementia_before_index` and `kom_diabetes_before_index`; `kom_copd`, `kom_dementia` and `kom_diabetes` exist only in the RIKSHIA cohort. The other 28 flags have the same name and rule in both datasets.

ICD-9 (PAR inpatient 1987–1997) and ICD-10 are matched in the same columns without a date window: ICD-10 codes start with a letter, and Swedish ICD-9 V-codes (V56A) have a letter in the fourth position. When a variable has several rows in the definitions file (`kom_dialysis`: diagnoses and operation codes), the flag is 1 if any row matches.

**Availability in the current delivery.** As for Charlson (above), each flag is available, partial or unavailable under the masking rules of the delivery, over all its rows (`resources/metadata/variable_availability.csv`). A partial flag is 0/1 but undercounts; an **unavailable flag is NA** for everyone, because every one of its codes is lost and 0 would say that nobody has the condition. In v4 `kom_thyroid_disease` is unavailable (NA); `kom_tia`, `kom_renal_failure`, `kom_dialysis`, `kom_heart_failure` and `kom_other_bleeding` are partial. The pipelines list the NA variables in `summary.txt` (`unavailable_in_delivery`).

| Variable | Codes (ICD-10; ICD-9; operation codes) | Date rule | Notes |
|---|---|---|---|
| `kom_stroke` | I60–I64; 430–436 | Discharged before index | |
| `kom_renal_failure` | N17–N19, N990, O084, I120, I131, I132, T795, P960; 584–586 | Discharged before index | Partial in v4: T795 blanked |
| `kom_copd` | J41–J44; 491–492, 496 | Admitted up to index | The old document's corrected definition |
| `kom_dementia` | G30, G31; 290, 294B | Admitted up to index | |
| `kom_heart_failure` | I50, K761, I971, I130, I132, I110, P290; 428 | Discharged before index | Partial in v4: P290 blanked (neonatal) |
| `kom_mi` | I21, I22, I23; 410, 412 | Discharged before index | |
| `kom_diabetes` | E10–E14; 250 | Admitted up to index | |
| `kom_pad` | I70–I73; 440–443 | Discharged before index | |
| `kom_cancer` | C00–C97; 140–208 | Discharged before index | **Deliberate deviation** from the old definition (C14–C20): all malignancies, decided by the project lead |
| `kom_dialysis` | Z49, Z992; V56A, V45B; operations V9200, V9211, V9212, V9531, V9532, 9200, 9211, 9212, 9531, 9532 | Discharged before index | Diagnosis or operation code. Partial in v4: ICD-9 V56A and V45B blanked |
| `kom_bleeding_narrow` | I60–I62, D629, I850, K226, K25–K28 (4th character 0, 2, 4, 6), K290, K625, K920–K922; 430–432, 578, 285B, 456A, 530H, 531–534 (A, C, E, G), 569D | Discharged before index | Old name `blodning_smal` |
| `kom_hypertension` | I10–I15; 401–405 | Discharged before index | |
| `kom_af` | I48; 427D | Discharged before index | **Deviation**: the old document writes ICD-9 4273; Swedish ICD-9 writes 427.3 as 427D |
| `kom_ischemic_stroke` | I63; 433–434 | Discharged before index | |
| `kom_unspecified_stroke` | I64; 436 | Discharged before index | |
| `kom_hemorrhagic_stroke` | I60–I62; 430–432 | Discharged before index | |
| `kom_tia` | G45; 435 | Discharged before index | Partial in v4: G45 blanked, so only ICD-9 435 counts |
| `kom_peripheral_emboli` | I74 | Discharged before index | |
| `kom_pulmonary_embolism` | I26 | Discharged before index | |
| `kom_dvt` | I801, I802 | Discharged before index | |
| `kom_platelet_coag_defect` | D65–D69 | Discharged before index | |
| `kom_vascular_disease` | I21, I252, I70–I73 | Discharged before index | |
| `kom_liver_disease` | K70–K77 | Discharged before index | |
| `kom_inflammatory_polyarthropathy` | M05–M14 | Discharged before index | |
| `kom_thyroid_disease` | E00–E07 | Discharged before index | **Unavailable in v4 (NA)**: every code blanked |
| `kom_gi_bleeding` | I850, K226, K25–K28 (4th character 0, 2, 4, 6), K290, K625, K661, K920–K922 | Discharged before index | |
| `kom_urological_bleeding` | N02, R31 | Discharged before index | Deviation: the old document has R310, R311, R318, but PAR records haematuria as R319 (checked 2026-10-09) |
| `kom_pulmonary_bleeding` | R040–R042, R048, R049 | Discharged before index | |
| `kom_other_bleeding` | R58, T810, I983, D629 | Discharged before index | Partial in v4: R58 blanked |
| `kom_cabg` | operations FNA–FNF, FNH–FNW; 3065, 3066, 3068, 3092, 3105, 3127, 3158 | Discharged before index | KVÅ and older KOP codes |
| `kom_pci` | operations FNG00–FNG06; 3080 | Discharged before index | KVÅ and older KOP codes |

Only the "kom" flags (before index) of the old database are built; its "par" flags (after index) are not, since outcomes are defined separately (`add_outcome_dates()`). v4 masking: see `docs/delivery_v4.md`, `resources/metadata/code_masking_check.csv` and `resources/metadata/variable_availability.csv`.

### Drug-based (LMR)

`LMR_<variable>_6m`: 1 if a drug in the group was dispensed 1–179 days before the index date (`EDATUM` strictly between index − 180 days and index), else 0. Code lists and match types: `resources/variable_definitions_atc.csv`; the groups are listed in `docs/rikshia_pipeline.md` and on the site's Variables page. LMR starts in July 2005, so for earlier index dates the flags are 0 by construction (see `LMR_complete_lookback`).

### Death (DORS)

| Variable | Definition | Source | Lookback / Follow-up | Added | Notes |
|---|---|---|---|---|---|
| `DeathDate` | Earliest death date on or after the index date, as YYYYMMDD; a death on the index date gives 0 days of follow-up | DORS `DODSDAT` | After index | 2026-10-06 | All-cause death date; used for censoring. Incomplete dates: day `00` → 15th, `0000` → 1 July; moved to the day after index if the midpoint falls on or before index but the month/year extends past it |
| `DeathDate_imputed` | 1 if `DeathDate` comes from an incomplete `DODSDAT` (day or month `00`) | DORS `DODSDAT` | After index | 2026-10-07 | Counted in each cohort's QC summary |
| `DeathBeforeIndex` | 1 if DORS has a death dated before the index date, else 0 | DORS `DODSDAT` | Before index | 2026-11-12 | Possible after a reused or changed personnummer or a wrong index date; the row is otherwise followed as alive. Counted in each cohort's QC note |
| `CVDeathDate` | Earliest death date on or after index where trimmed, upper-case `ULORSAK` begins with `I` | DORS `DODSDAT`, `ULORSAK` | After index | 2026-10-06 | Underlying cause only; ICD-10 chapter I |
| `CVDeathDate_date` | `CVDeathDate` parsed to a Date | Derived | After index | 2026-10-06 | Present in both cohort outputs |
| `EmigDate` | First emigration date after index, YYYYMMDD | `tj_lev_senutv` `SenUtvDatum` | After index | 2026-10-06 | Censors follow-up in both cohort outputs. The v4 file runs to 2021 and holds the latest emigration only |
| `CensorDate` | Earliest of `DeathDate`, `EmigDate` and `end_of_followup` | Derived | Follow-up | 2026-10-06 | `end_of_followup` from `config.yaml` |
| `Death_event` | `1` when `DeathDate` is on or before `CensorDate`; otherwise `0` | Derived | Follow-up | 2026-10-06 | |
| `FollowUpDays` | Days from index to `CensorDate` | Derived | Follow-up | 2026-10-06 | Time for `Death_event` and `CVDeath_event` |
| `FollowUpYears` | `FollowUpDays` / 365.25 | Derived | Follow-up | 2026-10-06 | |
| `CVDeath_event` | `1` when `CVDeathDate_date` is on or before `CensorDate`; otherwise `0` | Derived | Follow-up | 2026-10-06 | A prior all-cause death, emigration, or end of study censors the CV-death event according to each cohort's censoring rule |

### Composite baseline variables (PAR + LMR)

Code lists: `resources/variable_definitions_dm_htn.csv`. Function: `add_dm_htn_flags()`.

| Variable | Definition | Source | Lookback / Follow-up | Added | Notes |
|---|---|---|---|---|---|
| `DM_diagnosis` | PAR diagnosis E10–E14 (ICD-10) or 250 (ICD-8/9), any position | PAR | Any time before index | 2026-10-06 | Gestational diabetes (O24) not included |
| `DM_drug` | Glucose-lowering drug (A10) except GLP-1 RA (A10BJ), SGLT2i (A10BK), tirzepatide (A10BX16) | LMR | 1–179 days before index | 2026-10-06 | Excluded classes are also used without diabetes (obesity, HF, CKD) |
| `DM` | `DM_diagnosis` or `DM_drug` | Derived | — | 2026-10-06 | |
| `HTN_diagnosis` | PAR diagnosis I10–I15 (ICD-10), 400–404 (ICD-8) or 401–405 (ICD-9) | PAR | Any time before index | 2026-10-06 | |
| `HTN_drug` | C02, thiazides (C03A, C03BA), thiazides with potassium-sparing agents (C03EA), calcium channel blockers (C08), ACEi/ARB (C09) except sacubitril/valsartan | LMR | 1–179 days before index | 2026-10-06 | Beta blockers, loop diuretics and MRAs are not used |
| `HTN_explaining_diagnosis` | Heart failure/cardiomyopathy (I50, I110, I130, I132, I42, I43; ICD-9 428), CKD (N18) or dialysis (Z49, Z992) | PAR | Any time before index | 2026-10-06 | |
| `HTN` | `HTN_diagnosis`, or `HTN_drug` without `HTN_explaining_diagnosis` | Derived | — | 2026-10-06 | |
| `LMR_complete_lookback` | 1 if the drug window (from index − 180 days) starts on or after 2005-07-01 | Derived | — | 2026-10-06 | Before that, drug components are 0 by construction |

### Outcomes after index

Code lists: `resources/variable_definitions_outcomes.csv`. Functions: `add_outcome_dates()`, `outcome_followup_sql()` / `add_outcome_followup()`.

| Variable | Definition | Source | Lookback / Follow-up | Added | Notes |
|---|---|---|---|---|---|
| `AMIDate` | First new AMI after index, YYYYMMDD. Days 1–30: a new RIKSHIA registration with I21/I22 (ICD-9 410) in any discharge diagnosis, starting after the index stay, not transferred from another hospital or unit. From day 31: a PAR inpatient stay with main diagnosis I21/I22 (410) starting after the index stay | RIKSHIA `ADMISSION_DATE`, `DISCHARGE_DATE`, `DIAG1`–`DIAG31`, `TRANSFERREDPATIENT`; PAR inpatient `HDIA`, `INDATUMA`, `UTDATUMA` | After index | 2026-10-06 | Index stay: RIKSHIA registrations and PAR inpatient stays linked by admission on or before the previous end. The UCR-derived `d_AMI` is not used. Rules and checks: `docs/development_decisions.md` |
| `IndexStayEndUnknown` | 1 if the end of the index stay is not known (a discharge date in it is missing or before admission); then no new AMI is counted in days 1–30, else 0 | RIKSHIA `ADMISSION_DATE`, `DISCHARGE_DATE` | Index stay | 2026-11-11 | 0 for comparators; NA for a record without an admission date. Leave these rows out of analyses of AMI in the first 30 days |
| `StrokeDate` | First PAR inpatient stay with main diagnosis I61/I63/I64 (ICD-8/9 431/434/436), starting more than 7 days after index and after the index stay | PAR inpatient | After index + 7 days | 2026-10-06 | SAH and TIA not included |
| `HFHospDate` | First PAR inpatient stay with main diagnosis I50/I110/I130/I132 (ICD-9 428), starting more than 7 days after index and after the index stay | PAR inpatient | After index + 7 days | 2026-10-06 | |
| `MACEDate` | 3-point MACE: earliest of `CVDeathDate`, `AMIDate`, `StrokeDate` | Derived | After index | 2026-10-06 | |
| `MACEHFDate` | 3-point MACE or HF hospitalisation: earliest of `CVDeathDate`, `AMIDate`, `StrokeDate`, `HFHospDate` | Derived | After index | 2026-10-06 | |
| `<X>_event` | 1 if the `<X>Date` is on or before `CensorDate` (X = AMI, Stroke, HFHosp, MACE, MACEHF) | Derived | Follow-up | 2026-10-06 | |
| `<X>_days` | Days from index to the event, or to `CensorDate` without event | Derived | Follow-up | 2026-10-06 | |

### Socioeconomic (LISA, IoT, RAMS, UREG)

| Variable | Definition | Source | Lookback / Follow-up | Added | Notes |
|---|---|---|---|---|---|
| `LISA_year` | LISA year used for income: the calendar year before the index date, at most the latest LISA year in the data; NA when that year is before the first LISA year | Derived from LISA file names | Year before index | 2026-10-08 | Both cohorts (rikshia from 2026-11-16). Income for a year is final only after the year ends. LISA runs to 2020 in v4, so index dates from 2022 on use 2020 |
| `DispInk*` | Disposable income columns (`DispInk`, `DispInk04`, …; names vary by year) in `LISA_year` | LISA | Year before index | 2026-10-08 | case_comparator |
| `DispInk_harm` | Individual disposable income in `LISA_year`: `DispInk04` from 2004, `DispInk` before | LISA | Year before index | 2026-11-16 | Both cohorts. SCB's definition changed in 2004; the new one is about 1–2 % lower. As delivered; negative values kept; no categories |
| `DispInkFam_harm` | Family disposable income in `LISA_year`: `DispInkFam04` from 2004, `DispInkFam` before | LISA | Year before index | 2026-11-16 | Both cohorts |
| `DispInkKE_harm` | Family disposable income per consumption unit (adjusted for household size) in `LISA_year`: `DispInkKE`, one scale in every year from 1998; NA before 1998 | LISA | Year before index | 2026-11-16 | Both cohorts. `DispInkKE04` (from 2005) uses other consumption-unit weights and is not used |
| `Education_level` | Highest education level 1–7 (SUN, old grouping): 1 compulsory < 9 years, 2 compulsory 9 years, 3 upper secondary ≤ 2 years, 4 upper secondary 3 years, 5 post-secondary < 3 years, 6 post-secondary ≥ 3 years, 7 doctoral | LISA `Sun2000niva_old` (to 2018), `Sun2020Niva_Old` (from 2019) | Latest known up to the year before index | 2026-11-15 | Both cohorts. A year without a known level (`*`) uses the latest earlier year |
| `Education_3cat` | 1 compulsory (levels 1–2), 2 upper secondary (3–4), 3 post-secondary (5–7) | Derived | — | 2026-11-15 | Both cohorts |
| `Education_year` | LISA year `Education_level` comes from | Derived | — | 2026-11-15 | Both cohorts |

### Category labels

Derived category variables (`Birth_region`, `Birth_country_group`, `Civil_cat`, `Education_level`, `Education_3cat`) are stored as integer codes, because Parquet files do not keep R factor levels. `resources/category_labels.csv` gives each code's label, and `label_categories()` (`R/utils/category_labels.R`) turns the columns into factors with those labels, in code order.

### Country of birth (tj_lev_grunduppg)

| Variable | Definition | Source | Lookback / Follow-up | Added | Notes |
|---|---|---|---|---|---|
| `Born_abroad` | 1 if born abroad (`UtlSvBakg` 11), 0 if born in Sweden (12, 21, 22) | `tj_lev_grunduppg` `UtlSvBakg` | — | 2026-11-16 | Both cohorts; NA if blank |
| `Birth_region` | 1 Sweden, 2 Nordic countries except Sweden, 3 rest of Europe (EU and non-EU, former Soviet Union), 4 outside Europe | `tj_lev_grunduppg` `FodelselandGrp` | — | 2026-11-16 | Both cohorts; NA for unknown, stateless or blank. EU and non-EU are merged because EU membership changed over the period |
| `Birth_country_group` | SCB's own groups: 1 Sweden, 2 Nordic except Sweden, 3 EU except Nordic, 4 Europe except EU and Nordic, 5 former Soviet Union, 6 Africa, 7 Asia, 8 North America, 9 South America, 10 Oceania, 11 stateless | `tj_lev_grunduppg` `FodelselandGrp` | — | 2026-11-16 | Both cohorts; NA for unknown or blank. For studies that need the finer groups |

### Demographics (RTB)

| Variable | Definition | Source | Lookback / Follow-up | Added | Notes |
|---|---|---|---|---|---|
| `Civil`, `Forsamling`, `Kommun` | Civil status, parish and municipality on 31 December of `RTB_year` | RTB | Year before index | 2026-11-11 | case_comparator |
| `Civil_cat` | Civil status in `RTB_year`: 1 married or registered partner, 2 unmarried, 3 divorced, 4 widowed | RTB `Civil` | Year before index | 2026-11-16 | Both cohorts. Digit codes to 1997 (0, 2, 3, 7 married; 1, 8, 9 unmarried; 4 divorced; 5 widowed), letter codes from 1998 (G, RP; OG; S, SP; Ä, EP); other values NA |
| `RTB_year` | RTB year used: the calendar year before the index date, at most the latest RTB year in the data; NA when that year is before the first RTB year | Derived from RTB file names | Year before index | 2026-11-11 | Both cohorts (rikshia from 2026-11-16). The index year's snapshot is taken after index and leaves out everyone who died that year. RTB runs to 2021 in v4 |

### Laboratory at admission (RIKSHIA)

Function: `add_creatinine_egfr()` in `R/variables/variables_rikshia.R`. rikshia dataset only.

| Variable | Definition | Source | Lookback / Follow-up | Added | Notes |
|---|---|---|---|---|---|
| `Creatinine_first` | First creatinine of the registration, µmol/L; NA if missing or not positive | RIKSHIA `D_S_CREATININ` (UCR's copy of the first sample in its laboratory table) | Admission | 2026-11-16 | Recorded from 2003; about 80–90 % have a value from 2005 |
| `Creatinine_day` | Days from the admission date to the sample; negative when taken before admission (usually at the emergency visit) | RIKSHIA `D_CREATDATE` | Admission | 2026-11-16 | NA when the sample has no date (all values before 2008, about half after) |
| `eGFR_first` | eGFR, mL/min/1.73 m², CKD-EPI 2021 without race, from `Creatinine_first`, age (index year − birth year) and sex | Derived; `tj_lev_grunduppg` `FoddAr`, `Kon` | Admission | 2026-11-16 | Inker et al., N Engl J Med 2021;385:1737–49 |

### Record structure (RIKSHIA)

| Variable | Definition | Source | Lookback / Follow-up | Added | Notes |
|---|---|---|---|---|---|
| `IndexAMI_main` | 1 if `DIAG1` (main discharge diagnosis) is I21/I22 (ICD-9 410) | RIKSHIA `DIAG1` | Index registration | 2026-10-07 | RIKSHIA holds all coronary care registrations, not only AMI |
| `IndexAMI_any` | 1 if any of `DIAG1`–`DIAG31` is I21/I22 (ICD-9 410). **Primary index AMI definition** (agreed 2026-10-08) | RIKSHIA `DIAG1`–`DIAG31` | Index registration | 2026-10-07 | Equals UCR's `d_AMI` > 0 (registry check A); the matching file follows it |
| `IndexAMI_first` | 1 for the person's first registration with `IndexAMI_any = 1` | Derived | — | 2026-10-07 | Earlier AMIs in PAR are not considered here |
| `case_without_rikshia` | 1 on every row of a matched set whose case has no RIKSHIA registration on the index date, else 0 | Matching file, RIKSHIA `ADMISSION_DATE` | Index date | 2026-10-09 | case_comparator. Well under one per cent of the sets in v4, most with the placeholder index date 1969-01-01 (docs/delivery_v4.md) |
| `n_grunduppg_rows` | Number of rows the person had in SCB's `tj_lev_grunduppg` (2 after a change of personnummer; the `SenPNr` = 1 row is used) | `tj_lev_grunduppg` | — | 2026-10-08 | case_comparator and rikshia |
| `AterPNr` | 1 if SCB judges the personnummer to have been used by more than one person (e.g. reassigned to an immigrant) | `tj_lev_grunduppg` | — | 2026-10-08 | case_comparator and rikshia. Register data before the reuse may belong to someone else; see `docs/delivery_v4.md` |
| `SenPNr` | 1 for the latest personnummer, 0 for an earlier one after a change. The output always holds the `SenPNr` = 1 row | `tj_lev_grunduppg` | — | 2026-10-08 | case_comparator and rikshia |
| `FelSenPNr` | 1 if the latest personnummer is incorrect or incomplete | `tj_lev_grunduppg` | — | 2026-10-08 | case_comparator and rikshia; missing if not in the delivered table |
| `n_rikshia_rows_same_admission` | Number of RIKSHIA records with the same `LopNr` and admission date; NA for a registration without an admission date | RIKSHIA `LopNr`, `ADMISSION_DATE` | — | 2026-10-06 | The rikshia output keeps all records; case_comparator keeps one record per case admission in TAMI4_case_control_rikshia.parquet |
