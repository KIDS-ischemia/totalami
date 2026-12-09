# SCAAR-based LOLE project — notes

Working notes for the standalone project that follows LOLE-MI (<https://github.com/KIDS-ischemia/LOLE-MI>) with SCAAR as base cohort. The project reads from this database; this repository keeps only the building blocks (`link_first_scaar_to_rikshia()`, `add_prior_coronary_flags()`).

Research question: how the time from symptom onset to PCI affects loss of life expectancy after a first AMI.

------------------------------------------------------------------------

## Decisions (2026-10-06)

- **Index:** the first SCAAR angiography. The index date is the admission date of the RIKSHIA AMI admission that contains it, because the patients are assumed to debut with AMI then.
- **Linkage:** same `LopNr`, angiography date within the admission (admission to discharge). SCAAR cases without a RIKSHIA match are reported and dropped.
- **Comparators:** the SCB-matched comparators of that RIKSHIA admission, keeping its admission date as index date.
- **Exclusions:** prior MI and prior coronary revascularisation, applied identically to cases and comparators. Because the index is the first SCAAR procedure, an earlier angiography without PCI also excludes.
- **Population:** both STEMI and NSTEMI are kept in the analysis set.
- **Delay times:** symptom onset and other times are recorded in SCAAR; they will be derived once field names and coding are known from the metadata.
- **Limitation:** patients who die before angiography cannot be included (selection on survival to angiography).

## Still open

- Study period: SCAAR became nationally complete gradually from about 1989/90; LMR starts July 2005; LVEF in RIKSHIA from 1998.
- Gap before index for prior events (transfers from hospitals not in RIKSHIA): a few days was proposed.
- SCAAR covariates to carry: indication, number of diseased vessels, stent type, access route, complications.

------------------------------------------------------------------------

## What the LOLE-MI repository contains (reviewed 2026-10-06)

Analysis code only. Everything is read from a prepared `data/lole_mi_data.parquet`; there is no cohort building and there are no code lists. The flowchart script is titled "TOTAL-AMI IV flowchart", so the input was built from the TOTAL-AMI delivery.

- **Design:** first AMI in RIKSHIA, matched 1:5 by SCB (age, sex, birth year, municipality). Comparators take the case's admission date as index. Outcome: all-cause death. Methods: flexible parametric models, relative survival and loss of life expectancy (LOLE).
- **Flow:**
  - cases: remove invalid records, remove prior MI in PAR, keep the first record per person, remove cases without comparators
  - comparators: remove prior MI in PAR, keep those matched to a remaining case
  - comparators who later have an AMI stay comparators and also get their own case row
- **Grain:** one row per person and index date, cases and comparators stacked. No matched-set ID is used in the analysis.
- **Variables:**
  - identifiers and index: ID, case or comparator, index date and year, age, sex
  - death: status, date and time to death
  - length of stay
  - SCB: civil status, born abroad, SUN2000 education, disposable income
  - prior disease in PAR: stroke, renal failure, COPD, dementia, heart failure, diabetes, peripheral vascular disease, cancer, dialysis, hypertension
  - LMR, 6 months before index: P2Y12 inhibitors, ASA, beta blockers, ACEi/ARB, ARNI, diuretics, calcium channel blockers, lipid-lowering drugs; plus a flag for missing LMR before July 2005
  - cases only, from RIKSHIA: STEMI; angiography, PCI and CABG; reinfarction; cardiogenic shock; cardiac arrest; LVEF in 4 classes (from 1998); discharge medication
- **Errors not to copy** (`R/import_data.R`):
  - `major_bleeding` is derived from cardiac arrest
  - the income logic (`dispink` / `dispinkfam`) looks inverted
  - the hypertension rule requires ACEi/ARB **and** diuretics, while the supplement says **or**
