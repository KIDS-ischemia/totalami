# Development Decisions

This file records durable design rules and decisions that should guide future implementation. Keep the original reference workbooks in `exploratory/`; this document captures the agreed interpretation, not a replacement for those sources.

## Version context

The code is versioned in `CHANGELOG.md` (4.6 from November 2026; the earlier code base for the v4 delivery is called v4). v5 is the next data delivery, expected to bring longer follow-up, less masked PAR ICD codes and possibly more registries. The code should run on v5 data without changes beyond `registry_manifest.yaml`.

## Code convention

Agreed 2026-10-06: Code should be simple, explicitly human-readable, and straightforward for another analyst to review and modify manually. The repository-wide implementation guidance is in `AGENTS.md`.

## Data lineage rule

Agreed 2026-10-06: New derived variables should depend only on raw variables from the original registry files and explicit, documented derivation logic. Do not use a legacy TOTAL-AMI derived variable as an input to another new variable. Treat the old derived-variable list as a migration/reference inventory, not as an authoritative source or implementation specification.

For each implemented variable, record its source registry, table, raw column(s), coding and validity period where relevant, time anchor/window, missing or unknown handling, and tests. If a requested legacy variable cannot be traced to raw fields and an agreed derivation, leave it unresolved rather than recreating it by name alone.

## Reference workbooks


Both workbooks are local references under the Git-ignored `exploratory/` folder:

- `Variabellista SWEDEHEART 2026.xlsx` is the raw-variable dictionary. Its sheets include `Tabellöversikt`, `PATIENT`, `RIKSHIA`, `SCAAR`, `SCAAR_DTHJARTA`, `SEPHIA`, and `SWENTRY`. Registry sheets describe fields such as registry, table, variable name, Swedish and English labels, description, type, length, format, validity dates, page, sort order, and value coding/ranges. A listed field's validity period and coding should be checked before using it; do not assume all fields or codes apply across the full study period.
- `Total_AMI_Genomgång av deriverade variabler_V1.xlsx`, sheet `Deriverade unika`, is the legacy derived-variable inventory. It has 356 named rows and includes variable names (`lev_name`), labels (`lev_label`), review/status fields, comments, and a version/date marker. It is useful for prioritizing and crosswalking requested outputs, but it does not by itself establish raw inputs or a reproducible derivation.

## Candidate RIKSHIA AMI fields

The 2026 raw dictionary lists `D_AMI` in the RIKSHIA `DIAGNOSE` table. It also lists `MYOCARDIAL_REINFARCT_HOSPITAL` in `MEDICALCARE` and `D_MYOCARDIAL_REINFARCT_HOSPITAL` in `MEDICALCARE_MCE`, both labeled as reinfarction during the hospitalization. These are candidates to investigate, not approved definitions of a subsequent AMI endpoint. Confirm their availability and coding in the delivered raw/Parquet schema, and distinguish the index hospitalization from a subsequent event. Follow-up readmission fields in the legacy inventory are not substitutes for a raw event definition unless their raw provenance is established.

## Confirmed cardiovascular-death definition

Agreed 2026-10-06: cardiovascular death uses the underlying DORS cause only (`ULORSAK`) and is positive when the trimmed, upper-case ICD-10 code begins with `I` (chapter I). The qualifying death must be on or after the cohort index date (changed 2026-10-07 from "after": deaths on the index date count, with 0 days of follow-up). `CVDeath_event` is positive only when the qualifying date is on or before the cohort's existing `CensorDate`; all-cause death remains the censoring date source. The other-cause fields `MORSAK1`–`MORSAK48` are not used for this definition.

## Charlson implementation checkpoint

As of 2026-10-06, `resources/variable_definitions_charlson.csv` contains the Swedish-adapted Charlson condition code patterns by ICD-7/8/9/10 era, with score weights and liver/diabetes/malignancy notes. The patterns are transcribed from the Swedish adaptation by Ludvigsson JF, Appelros P, Askling J, et al. Adaptation of the Charlson Comorbidity Index for register-based research in Sweden. Clin Epidemiol. 2021;13:21–41. doi:10.2147/CLEP.S282475 (a corrigendum has been published), and from the authors' published reference scripts (version 4, R/SAS/Stata: https://github.com/bjoroeKI/Charlson-comorbidity-index-revisited). Any difference from that source is an error and should be reported. The reference recommends diagnosis out-date for identifying prior comorbidity; the project implementation uses PAR `UTDATUMA` (outpatient records use `INDATUMA` as the alias).

`R/variables/variables_charlson.R` defines `add_charlson_index()`, which both cohort pipelines call. The source GitHub repository declares no software license, so it is used as an attributed reference: the code lists are transcribed, the script itself is not copied.

Agreed 2026-10-06: keep the reference's ICD-9/ICD-10 overlap. ICD-9 patterns apply to diagnoses dated before 1998 and ICD-10 patterns from 1997, so 1997 diagnoses are checked against both lists. Known side effect: in 1997 an ICD-10 transport-accident code `V56*` also matches the ICD-9 renal pattern `V56`. `tests/test_charlson.R` locks in this behaviour.

`tests/test_charlson.R` (synthetic data only) checks that every regex alternative in the code list matches a code of its own era, every ICD-era boundary, the liver/diabetes/malignancy hierarchy rules, weighted and unweighted totals, the strict before-index rule, missing/invalid dates, people without PAR rows, and row-grain preservation, for text and integer index dates. It does not check the code list against the publication, and it cannot check how PAR actually writes ICD-7/8 codes (the patterns assume comma notation such as `420,1`); confirm that against the delivered Parquet schema.

Done since: the code lists were compared with the reference script (2026-11-11/12, corrections in ICD-9 malignancy and metastatic tumour), and both cohort pipelines call the function. Open only if a delivery reaches before 1987: confirm how PAR writes ICD-7/8 codes.

## SCAAR-based cohorts

Agreed 2026-10-06: the SCAAR-based loss-of-life-expectancy project (LOLE-MI design with SCAAR as base) is a separate project that reads from this database. This repository keeps the reusable building blocks, not the project pipeline (project notes: `docs/scaar_lole_project_notes.md`):

- `link_first_scaar_to_rikshia()` links each person's first SCAAR procedure (first coronary angiography) to the RIKSHIA AMI admission that contains it, on `LopNr` with the procedure date between admission and discharge. A missing discharge date is replaced by admission + `max_stay_days` (default 30). With overlapping stays (transfers) the earliest admission is the index admission.
- `add_prior_coronary_flags()` flags SCAAR procedures, RIKSHIA admissions, PAR MI (`I21`, `I22`, ICD-8/9 `410`) and PAR coronary revascularisation (KVÅ `FNG`, `FNA`–`FNF`; ICD-10 `Z951`/`Z955`) before the index date minus `gap_days`. Meant to be applied identically to cases and comparators.

Still to be confirmed against the delivered files: the PAR operation-code layout (`OP` or `OP1`, `OP2`, ...) and the KVÅ ranges.

## Base database conventions

Agreed 2026-10-06:

- **RIKSHIA duplicates are kept.** RIKSHIA can hold several records for the same admission. The rikshia output keeps all of them and adds `n_rikshia_rows_same_admission`; each study decides how to handle them. The case–comparator output keeps one record per case admission, with the same count, in a separate file (`TAMI4_case_control_rikshia.parquet`, joined on `LopNr` + `Datum`).
- **RIKSHIA columns are a separate case_comparator file** (2026-10-08). Joining ~860 RIKSHIA columns onto all 2.3 million rows of the analysis set, empty for the comparators, made the final DuckDB write stall on the full delivery. The analysis set keeps `n_rikshia_rows_same_admission`; the RIKSHIA columns are in one row per case admission.
- **Emigration censors follow-up** in both cohort outputs: `CensorDate` is the earliest of death, first emigration after the index date (`tj_lev_senutv`) and `end_of_followup`.
- **Charlson** (`add_charlson_index()`) is part of both cohort outputs.
- **File names live in `registry_manifest.yaml`** (`tables:` stems). A new delivery needs the stems updated there and `R/ingest/check_parquet_columns.R` run before the pipelines. The columns the code relies on are listed in `resources/required_parquet_columns.csv`; add to it when new code reads a new column.
- **Drug flags are substance-based.** Each `LMR_*` flag means "dispensed any product containing the substance": single agents and every fixed-dose combination containing it, per the WHO ATC index (checked 2026-10-06). So `LMR_statin_6m` answers "on a statin?" whatever the product, and a combination sets every flag it contains. `LMR_lipid_lowering_6m` covers all of C10. Fibrates are `C10AB*` plus fenofibrate combinations (the earlier list repeated the bempedoic acid codes). Inclisiran (`C10AX16`) counts as PCSK9-targeted therapy.

## Deaths on the index date

Agreed 2026-10-07: a death on the index date counts as a death for all-cause and cardiovascular death, for cases and comparators alike (`DODSDAT >= Datum`). Follow-up time is then 0 days and is stored as such. Analyses on a log-time scale (e.g. flexible parametric models) need an offset such as half a day; that choice belongs to each study.

## Incomplete death dates

Implemented 2026-10-07, to be confirmed: DORS records deaths with unknown day as `YYYYMM00` and with unknown month as `YYYY0000`. These are set to the middle of the possible interval (the 15th, or 1 July) and flagged in `DeathDate_imputed`. If the midpoint falls on or before the index date while the interval extends past it, the death is placed on the day after the index date. Before this, such dates were dropped silently in case_comparator and stopped the rikshia run. Date values that still cannot be parsed are counted in `summary.txt` (`n_rows_unparsed_dates`).

## Composite baseline variables and outcomes

Requested 2026-10-06. The drug classes were approved 2026-10-06; the rest are first proposals unless marked agreed (code lists in `resources/variable_definitions_dm_htn.csv` and `resources/variable_definitions_outcomes.csv`):

- **Diabetes** = diagnosis or glucose-lowering drug. GLP-1 RA, SGLT2i and tirzepatide do not count as drug evidence, because they are also prescribed for obesity, heart failure and kidney disease.
- **Hypertension** = diagnosis, or an antihypertensive without a diagnosis that explains its use. Drug classes: C02, thiazides, calcium channel blockers, ACEi/ARB. Beta blockers, loop diuretics and MRAs are left out rather than conditioned on diagnoses, because angina, arrhythmia and heart failure dominate their use after MI. Explaining diagnoses: heart failure/cardiomyopathy, CKD, dialysis.
- **Subsequent AMI** (agreed 2026-10-06): during days 1–30 after index only a new RIKSHIA registration counts; after day 30 a PAR inpatient main diagnosis of AMI. The RIKSHIA admission must start after the index stay has ended, so a transfer admitted on the index discharge date is not a new AMI. Changed 2026-11-11: the index stay follows chains of transfers (each registration admitted on or before the previous discharge extends the stay), and a missing discharge date, or one before admission, is taken as admission + 30 days, so such stays get no RIKSHIA AMI in the first 30 days; `IndexStayEndUnknown` = 1 marks them (decided 2026-11-11: with no discharge date nothing can be said about a new AMI in the first 30 days, and they are expected to be few). Duplicate index records count as known when any of them has a valid discharge date. Before, a chain A→B→C counted C as a new AMI, a missing index discharge made a transfer the next day a new AMI, and a discharge before admission made the index registration its own reinfarction on day 0. Changed 2026-10-07: a RIKSHIA registration confirms an AMI when any of the raw discharge diagnoses `DIAG1`–`DIAG31` is I21/I22 (ICD-9 410), because RIKSHIA can hold registrations that are not infarctions. The derived `d_AMI` ("Akut hjärtinfarkt I21–I22") is not used: UCR does not publish how its `d_` variables are derived. Whether only the first position (`DIAG1`, presumably the main diagnosis) should count is still open.
- **Stroke** = ICH, cerebral infarction, unspecified stroke (main diagnosis); **HF hospitalisation** = HF main diagnosis. Agreed 2026-10-06: stays starting within 7 days of index are ignored, to keep transfers out.
- **MACE** (agreed 2026-10-06) = 3-point MACE: CV death, subsequent AMI or stroke. `MACEHF` adds HF hospitalisation.
- Older ICD versions use era-free prefixes that cannot match ICD-10 codes (ICD-8/9 410, 250, 400–405, 428, 431, 434, 436); their exact Swedish coding should be checked against delivered PAR codes.

## Raw versus derived registry fields

Agreed 2026-10-07: UCR-derived variables (prefix `d_` in RIKSHIA and SCAAR) are not used as inputs, because their derivations are not published. The SWEDEHEART variable list (`Variabellista SWEDEHEART 2026.xlsx`, column `Värdemängd`) gives the coding of the raw fields; definitions here should rest on those. Where a derived field looks useful, its likely derivation can be checked against the raw fields on the data machine with aggregate cross-tabulations.

## Definition workflow

1. Crosswalk each requested legacy output to raw registry fields and the source dictionary's validity/coding metadata.
2. Agree the derivation, including cohort/index date, event date, lookback/follow-up window, boundary rules, source/diagnosis position restrictions, censoring, and treatment of unknown codes.
3. Implement from raw fields, with source provenance visible in code or definition metadata.
4. Test with synthetic records for positive/negative codes, date boundaries, missing/unknown values, duplicate events, and row-grain preservation.
5. Document the finalized definition in `docs/data_dictionary.md`; keep unresolved choices explicit here or in the active TODO.

The reference workbook content reviewed for this note was variable-definition metadata only; no patient-level registry data was inspected.

## Registry checks on the full delivery

Run 2026-10-08 with `run_registry_checks()` (counts only). Counts are rounded here.

- **A. `d_AMI` equals "any of `DIAG1`–`DIAG31` is I21/I22".** Every registration with an I21/I22 code in any position has `d_AMI` 1 or 2 (about 485,000), and none without such a code has. About 4 % of them have the code only in a secondary position. `IndexAMI_any` therefore reproduces UCR's `d_AMI` from raw fields; `IndexAMI_main` (DIAG1 only) is the stricter alternative. About 20,000 registrations have `d_AMI` missing and no AMI code. `d_AMI` is 1 when I21 is present and 2 when only I22 is (SWEDEHEART variable list), so 2 marks a recurrent infarction code without I21 (about 1 % of AMI registrations).
- **B. `REGTYP` agrees fully with `d_ANGIO`/`d_PCI`** for all SCAAR procedures (about 926,000) (1 angiography, 2 PCI registered on its own, 3 both in the same registration).
- **C. `sos_mceid` in RIKSHIA is in practice one id per registration**: practically every id has exactly one registration, and none is missing. It does not group transfers or the duplicate-admission records (well under 1 %), so it cannot replace the date-based rules for those.
- **D. `sos_mceid` links SCAAR to RIKSHIA**: about 434,000 SCAAR care-chain ids also occur in RIKSHIA, and none of them belongs to a different person there. SCAAR procedures can be linked to their RIKSHIA registration directly by id, as an alternative or check to the date-window linkage.
- **E. The matching file uses the first AMI per person.** Of the distinct case dates, all but well under 1 % are the person's first AMI registration in RIKSHIA (`IndexAMI_first`) and the rest have no RIKSHIA registration on that date; none is a later AMI or a non-AMI registration. The case rows were about 3,000 more than the distinct case dates; explained since: the extra case rows come from duplicate SCB rows after changes of personnummer (see "Duplicate SCB rows"), and the cases without a RIKSHIA registration are mostly placeholder index dates (`docs/delivery_v4.md`).
- **F. SCAAR delays** (PCI procedures with values): median symptom-to-puncture about 190 min and ECG-to-puncture about 65 min (each about 58,000 PCIs with values), symptom-to-wire about 200 min, ECG-to-wire about 75 min. A small share of values per delay is negative, and some exceed 72 hours. The values are kept as calculated; projects set plausibility limits.

## Decisions 2026-10-08

- **`IndexAMI_any` is the primary index AMI definition**: a RIKSHIA registration is an AMI when any of `DIAG1`–`DIAG31` is I21/I22 (ICD-9 410). It equals UCR's `d_AMI` > 0 and is what the matching file follows (registry checks A and E). `IndexAMI_main` (DIAG1 only) stays as a stricter alternative.
- **SCAAR procedures are linked to RIKSHIA stays by date window or care-episode id.** A procedure belongs to a stay when its date is within the stay (admission to latest discharge, or admission + 30 days when discharge is missing or before admission; changed 2026-11-11 for the SCAAR flags, which had no upper limit when discharge was missing and so took in every later procedure of the person), or when its `sos_mceid` is the id of one of the stay's RIKSHIA registrations and the procedure is at most 30 days before admission or after discharge (or undated). On the full delivery (2026-10-08) the date window finds an angiography in about 420,000 stays and the id adds under 0.2 % more (with the 30-day limit). The id-only procedures were mostly 1–5 days before the recorded admission, some after an early discharge date or in stays whose RIKSHIA discharge date is before admission; a few were more than 30 days away, hence the limit. The id is the hospital episode the procedure was registered in, so it holds when discharge dates are wrong or missing; it does not group transfers (one id per registration, check C), so the date window is still needed. Applies to `link_first_scaar_to_rikshia()` (new column `LinkedByMceid`), the SCAAR flags and the SCAAR delays. Without `sos_mceid` in the data the date window alone is used.

## Duplicate SCB rows (2026-10-08)

SCB left duplicate rows from personnummer changes in the delivery (technical report 254 985/898 768-7, section 2.3.3). They multiplied rows in the case–comparator set: about 3,000 extra case rows and 13,000 extra comparator rows compared with the matching file. Fixed:

- `tj_lev_grunduppg`: the `SenPNr` = 1 row (latest personnummer) is used; `n_grunduppg_rows` shows how many rows the person had.
- RTB and LISA: one row per person and year; a value is kept when duplicate rows agree and set to NA when they disagree.
- The case–comparator run now stops if any `(MatchId, LopNr)` has more than one row.

`AterPNr` (reused personnummer, about 1,300 persons) and `FelSenPNr` (incorrect latest personnummer, very few) are kept in the output; excluding these persons is decided in each study.

## Decisions 2026-11-16 (first creatinine and eGFR)

- **`D_S_CREATININ` is the first creatinine and is used** (`Creatinine_first`, `eGFR_first`). It is UCR's copy of a sample from its laboratory table. Checked on the v4 data: of the samples with a date, about four in five are from the day of admission and most of the rest from the emergency visit on the day before; few are from day 2 or later, and almost none from the day of discharge. About half of the values have no date (all before 2008), but their median equals that of dated values in every year from 2009, so they are taken to be the same first sample. eGFR uses CKD-EPI 2021 without race, the current recommendation, rather than the Cockcroft-Gault clearance of the earlier database.

## Decisions 2026-11-16 (UCR's copies of MEDICALCARE fields)

- **`d_` columns that are copies of raw fields are used** (decided 2026-11-16; amends the decision of 2026-10-09 below). UCR keeps the in-hospital course in separate tables (`MEDICALCARE`, `MC_IC_LAB`) with several rows per registration, and the v4 delivery has only the main RIKSHIA file, where these values sit in `d_` columns. The prefix there marks where the value comes from, not a derivation: the manually entered LDL is `LDL_CHOLESTEROL_MANUAL` in MEDICALCARE and `D_LDL_CHOLESTEROL_MANUAL` in our file, and the event and LVEF columns hold exactly the codes of the raw fields. A `d_` column is used when the data show it to be a copy, or UCR confirms it; each use is documented with that check. Derived `d_` columns (for example `D_REPER_ECG_DATE`, filled far more often than the raw `REPER_ECG_DATE_MC`) are still not used. Variables built from them are named for what they are, not with UCR's names.

## Decisions 2026-11-16 (country of birth)

- **Born abroad and region of birth in both cohorts**, from `tj_lev_grunduppg` (`UtlSvBakg`, `FodelselandGrp`; one row per person). On the v4 data the two agree: everyone with a country group other than Sweden has `UtlSvBakg` 11, and everyone born in Sweden has 12, 21 or 22. The regions merge SCB's "EU except Nordic" and "Europe except EU and Nordic", because EU membership changed over the study period and the split would mean different countries in different years; the former Soviet Union counts as Europe. Unknown, stateless and blank are NA (well under 0.1 %). SCB's own eleven groups are kept as well (`Birth_country_group`), because some projects need them.
- **Category variables are integer codes with a label file.** Parquet does not keep R factor levels (a DuckDB ENUM is written as plain text), so the derived categories are stored as integers and `resources/category_labels.csv` with `label_categories()` gives them as labelled factors.

## Decisions 2026-11-16 (admission dates before RIKSHIA started)

- **An admission date before 1991-01-01 is treated as missing.** RIKSHIA starts in 1991. On the v4 data a very small number of registrations have admission years in the 19th or early 20th century, which are typing errors; they were used as index dates. They are now handled like registrations without an admission date, in every module (`register_rikshia()`), and counted in the QC note. No admission date falls after the delivery.

## Decisions 2026-11-16 (civil status)

- **Civil status in four groups in both cohorts** (`Civil_cat`): married or registered partner, unmarried, divorced, widowed, from RTB in the year before index. RTB uses digit codes to 1997 and letter codes from 1998; every year 1968–2021 is delivered, so no gap rule is needed (the legacy document's note that 1998 and 1999 are missing does not hold for v4). The old codes split married men from married women living or not living with their husband (2, 3, 7); all are married. The children's codes 8 and 9 are unmarried. Surviving and divorced registered partners count as widowed and divorced. Cohabiting without marriage is not in RTB, so the groups describe marital status, not living alone.

## Decisions 2026-11-16 (income)

- **Income as amounts, harmonised across SCB's 2004 change, in both cohorts.** SCB changed the definition of disposable income in 2004 and delivers new columns from then (`DispInk04`, `DispInkFam04`). The individual and family columns take the new definition where it exists and the old one before; in 2004, when both exist, the medians on the v4 data differ by 1–2 %, and the medians by index period rise smoothly across the change. Income per consumption unit (adjusted for household size, the usual measure in research) is `DispInkKE`, which is delivered for every year from 1998 on one scale. `DispInkKE04` (from 2005) uses other consumption-unit weights: its ratio to family income is about 0.66 against 0.52 for `DispInkKE` in every year checked, so mixing the two put a jump of about a quarter into 2005; it is not used. Both the family income (from 1990) and the income per consumption unit (from 1998) are given; the project chooses.
- **No income quintiles or other categories.** Cut-offs depend on the persons they are computed in, so they would differ between studies using the same datasets; each study categorises in its own study population. A conversion to fixed prices (SCB's consumer price index) can be added when a study needs it.

## Decisions 2026-11-15 (education)

- **Education from LISA in both cohorts**, as in the earlier TOTAL-AMI database. The level is taken from the year before index, like income, and from the latest earlier year when that year has no known level: education seldom changes in adults, and the share without a level is a few per cent in every LISA year. SCB moved from `Sun2000niva_old` to `Sun2020Niva_Old` in 2019; both have the same seven levels and the same not-known code, so they are combined. Three groups (compulsory, upper secondary, post-secondary) follow the usual Swedish grouping.

## Decisions 2026-11-14 (end of follow-up)

- **Follow-up ends on 2024-10-31** (`end_of_followup`). Documented before as the end of 2024. Deaths per month on the v4 data show DORS complete through October 2024; the last death date is 2024-11-30 and November has about half the deaths of other months, as registrations come in late. PAR inpatient care is complete through January 2025, so DORS sets the end.
- **Emigration after 2021 is accepted as unseen.** The emigration file ends on 2021-12-31. Ending follow-up there would lose almost three years and all follow-up of index dates in 2022; emigration is rare after an AMI, so the small bias (emigrants followed as alive without events) is accepted. An updated emigration file should be ordered with v5.

## Decisions 2026-11-12 (smaller fixes after review round 3)

- **`RTB_year` and `LISA_year` have a lower limit.** An index date whose year before is earlier than the first year in the data (placeholder dates such as 1969-01-01) gets NA instead of a year with no file.
- **`DeathBeforeIndex`** marks rows where DORS has a death dated before the index date (reused or changed personnummer, wrong index date); such rows were followed as alive without a trace. Both QC notes count them (`n_death_before_index`). A death in a month or year that ends on the index date is placed on the index date (before, it was lost).
- **`PRIOR_rikshia_admission` counts only RIKSHIA registrations with an AMI code**, and uses the admission date when the discharge date is missing or before admission. Before, any coronary-care registration (angina, chest pain) counted as a prior coronary event, and an index registration with a discharge date before admission counted as its own prior admission. Not yet used by the pipelines.
- **The 30-day rule for an unknown stay end is used everywhere SCAAR is linked to a stay**: `link_first_scaar_to_rikshia()` and the `sos_mceid` window now treat a discharge date before admission as missing, as the SCAAR flags and delays already did. In the care trajectory such a stay ends on its admission date.

## Decisions 2026-11-12 (transfers are not new AMIs)

- **A new RIKSHIA registration in days 1–30 does not count when the patient was transferred to it** from another hospital or unit (`TRANSFERREDPATIENT` 2, 3 or 4). Direct admissions (0), ambulances redirected to the PCI hospital (1) and registrations without the field (mostly before 2006) count. Checked on the delivered data after PAR stays were added to the chain: of the remaining new AMIs in days 1–30, about half came directly and almost half had no value; a small share (a few per cent) were transfers from another unit or hospital, which belong to the same episode.
- **I22 is not required.** By the ICD rules a new infarction within 28 days is I22, but only about one in seven of these registrations carries I22, also among direct admissions, so requiring it would miss most readmissions with a new infarction. Both I21 and I22 count.

## Decisions 2026-11-12 (PAR stays in the index-stay chain)

- **PAR inpatient stays extend the chain of the index stay.** Checked on the delivered data: about one in six new RIKSHIA AMIs in days 1–30 had a PAR stay running from the index stay to the day before the new registration, i.e. the patient had not left hospital (some of them through cardiac surgery). Such a leg in a ward that does not register in RIKSHIA broke the chain, so the return registration was counted as a new infarction. A PAR stay admitted on or before the current end of the chain, and ending later, now extends it, as a RIKSHIA registration does; a PAR stay admitted on the index date extends the index registration. PAR stays never start a chain (comparators are unaffected) and a PAR stay without a valid discharge date is not used.

## Decisions 2026-11-12 (PAR outcomes after the index stay)

- **PAR outcomes start after the end of the index stay.** AMI from day 31, stroke and heart-failure hospitalisation came from PAR stays admitted more than the blanking days after the index date, without regard to the index stay. A stay longer than that (shock, ECMO, surgery) could then give an outcome from its own transfer leg. A PAR event must now also start after the end of the index stay (the chain of transfers), when that end is known; with an unknown end the blanking days alone apply, as before.
- **Duplicate records of a transfer count as one stay.** Several RIKSHIA records with the same admission date are one stay, ending at the latest valid discharge among them, also for transfers in the chain (before, only for the index date). A duplicate without a discharge date no longer makes the end of the whole index stay unknown.

## Decisions 2026-11-12 (first PCI for the SCAAR delays)

- **The delays come from the first PCI by date, chosen the same way in every run.** The first PCI of a stay was the one with the earliest puncture time, regardless of date, so an acute PCI without a puncture time lost to a later staged PCI with times. It is now the earliest procedure date, then the earliest puncture; if that PCI lacks a time point the delay is NA. Remaining ties (two PCI records with the same date and puncture time) are broken on wire time and the delay values, so a rebuild gives the same result; before, DuckDB could pick a different record in each run (seen on a few admissions when the rikshia set was rebuilt). `SCAAR_indikation` likewise takes the first procedure by date, then puncture time, then the lowest code.

## Decisions 2026-11-12 (registrations without an admission date)

- **RIKSHIA registrations without `ADMISSION_DATE` are kept, with every index-date variable NA.** They have no index date, but the modules gave them 0 for kom, drug and SCAAR flags, `Death_event` 0 with `CensorDate` at end of study, and grouped all of a person's undated records as one admission. They are now NA (decided 2026-11-12, option B: keep the registration rather than drop it). On the v4 data they are well under one per cent of registrations, few are AMIs, and almost none has an emergency-department arrival date that could replace the admission date; the discharge date is not used instead because it would put the index date after the stay.

## Decisions 2026-11-11 (RTB year)

- **RTB baseline from the year before index.** `Civil`, `Forsamling` and `Kommun` were taken from the RTB file of the index year. RTB is the population registered on 31 December (SCB's technical report), so cases who died during the index year had no values while their comparators had, and the values described the person after the index date; index dates after the last RTB year had none. Checked on the v4 data (2026-11-11): with the index year almost everyone who died in that year had no values, and far more cases than comparators died in the index year; with the year before index the missing share is well below 1 % in every group. RTB runs to 2021 in v4, not 2020 as documented. They now come from the year before index, capped at the latest RTB year in the data, as for LISA. The year used is in `RTB_year`.

## Decisions 2026-10-09

- **UCR's derived variables are not used** (amended 2026-11-16: `d_` columns that are copies of raw fields are used, see above). This covers the RIKSHIA and SCAAR `d_` variables and the care-chain (MCE) `D_` variables in `MEDICALCARE_MCE`, including those documented with their coding in the SWEDEHEART variable list. The base database builds every definition from raw fields, because UCR does not publish how the derived variables are made. A documented MCE variable can still serve as a reference for the coding of the raw field. This settles the open question in "Candidate RIKSHIA AMI fields" and in `docs/legacy_derived_variables.md`.
- **No Elixhauser index.** Comorbidity is defined with the kom flags (see "Decisions 2026-10-09 (comorbidity)") and the Charlson index. Elixhauser was first kept as a possible extension; it was dropped from the plans on 2026-11-12.
- **Charlson flags before the hierarchy are kept.** `add_charlson_index()` also outputs `CCI_any_mild_liver_disease`, `CCI_any_severe_liver_disease` (severe-liver codes only, without the mild + ascites rule), `CCI_any_diabetes_without_chronic_complication` and `CCI_any_malignancy`: 1 if the person has a code for the condition, whatever else they have. They are not part of the scores.
- **Funding.** TOTAL-AMI is funded by the Swedish Heart-Lung Foundation (Hjärt-Lungfonden); this is stated on the site's front page, in the site footer and in `README.md`.

## Decisions 2026-10-09 (comorbidity)

- **The `ICD_*` baseline flags are replaced by the comorbidity ("kom") flags of the earlier TOTAL-AMI database** (UCR's SAS program `3_rh_sos_db.sas`, documented in `icd_flaggor.doc`). The `ICD_*` definitions came from another project and are removed (`variable_definitions_icd.csv`, `add_icd_flags()`). The new flags are `kom_<condition>` with English names, from `resources/variable_definitions_kom.csv` via `add_kom_flags()`. Charlson (`CCI_*`), DM/HTN composites, outcomes and prior coronary flags are unchanged.
- **Date rules as in the old document.** A diagnosis counts when the stay was discharged before the index date (`UTDATUMA < Datum`; outpatient `INDATUMA`). For the chronic diseases COPD, dementia and diabetes it counts when admitted on or before the index date (`INDATUMA <= Datum`), so the index stay counts. Operation codes use the discharge rule.
- **Several rows per variable mean OR.** `kom_dialysis` is set from diagnoses or from the old document's operation codes (KVÅ/KOP V9200, V9211, V9212, V9531, V9532 and 9200, 9211, 9212, 9531, 9532).
- **Deviations from the old document:**
  - `kom_cancer` includes all malignancies, ICD-10 C00–C97 and ICD-9 140–208 (decided by the project lead). This is a deliberate deviation: the old definition had C14–C20 only.
  - `kom_af` uses ICD-9 `427D`: the document writes `4273`, but Swedish ICD-9 writes 427.3 as 427D (confirmed by the project lead).
  - `kom_urological_bleeding` uses all of R31: the document lists R310, R311 and R318, but PAR records haematuria as R319 (757,000 diagnosis positions) and none of the listed codes, so the flag was 0 for everyone (checked 2026-10-09).
  - `kom_copd` uses the document's corrected definition (J41–J44; ICD-9 491–492, 496).
- **Only the kom flags (before index) are built**, not the old database's "par" flags (after index): outcomes are defined separately (`add_outcome_dates()`).
- **v4 masking** blanks some kom codes: E00–E07 (`kom_thyroid_disease`; NA since "Decisions 2026-10-09 (availability)"), G45 (`kom_tia` only from ICD-9 435), T795, P290, R58 and the ICD-9 V-codes V56A and V45B (`kom_dialysis`). See `docs/delivery_v4.md`.

## Decisions 2026-10-09 (availability)

- **A flag whose codes are all lost to masking is NA, not 0** (project lead). 0 would say that nobody has the condition. Applies to the comorbidity (`kom_*`) and Charlson (`CCI_*`) flags. In v4: `kom_thyroid_disease` (E00–E07 blanked) and `CCI_hemiplegia` (G114, G80–G83, ICD-9 342–344 blanked).
- **Partially affected flags stay 0/1** and are marked "partial" in the documentation and on the site; they undercount. In v4: `kom_tia`, `kom_renal_failure`, `kom_dialysis`, `kom_heart_failure`, `kom_other_bleeding`, `CCI_dementia`, `CCI_cerebrovascular_disease`, `CCI_mild_liver_disease`, `CCI_renal_disease`, `CCI_rheumatic_disease`, `CCI_peripheral_vascular_disease`, `CCI_aids`.
- **The status is computed from the masking rules, not hard-coded.** `registry_manifest.yaml` names the rules of the delivery in use (`code_masking: "resources/code_masking_v4.csv"`). `variable_availability()` (`R/ingest/check_code_masking.R`) expands each variable's codes as `check_code_masking()` does (all rows of a kom variable; the ICD-9 and ICD-10 lists of a Charlson condition, since ICD-7/8 are never used) and gives the status available (every code kept), partial (some kept) or unavailable (none kept). `check_code_masking()` writes it to `resources/metadata/variable_availability.csv`. A less-masked delivery with its own rules file brings the variables back without code changes. Without a `code_masking` entry every variable is available.
- **Charlson scores count an unavailable condition as 0.** `CCI_unweighted` and `CCI_weighted` are never NA because of masking; they are the index without that condition, as the scores were before. An unavailable condition also counts as 0 in the hierarchy. `CCI_any_<condition>` is NA only when its own condition is unavailable (none in v4). The `liver_special` helper (not a column) is partial in v4: R18 is blanked, ICD-9 789F is kept.
- **The pipelines report it.** rikshia and case_comparator log the NA variables and write `unavailable_in_delivery: kom_thyroid_disease, CCI_hemiplegia` to `summary.txt`.

## Decisions 2026-10-09 (comorbidity in the case–comparator set)

- **The index stay does not count for any kom flag in the case–comparator set.** Cases have a hospital stay on the index date and comparators do not, so the old rule for chronic diseases (a diagnosis recorded during the index stay counts) would favour the cases. The RIKSHIA cohort keeps the old rule.
- **The three affected flags are renamed in the case–comparator set** so they cannot be confused with the RIKSHIA cohort's: `kom_copd_before_index`, `kom_dementia_before_index`, `kom_diabetes_before_index`. Code written for the RIKSHIA names fails on the case–comparator set instead of silently using another definition. The rule is also stated on the site (a notice on the case–comparator page and at the kom table), in the data dictionary and in `summary.txt`.
