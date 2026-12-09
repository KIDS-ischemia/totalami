# Plan: index-stay variables from RIKSHIA and SCAAR

Status: plan, 2026-11-16; each step is decided and built one at a time, after
the SCB background variables (`docs/scb_background_variables_plan.md`).
Source: the review of the legacy derived variables
(`resources/legacy_derived_variables_crosswalk.csv`, columns
`prioritet_2026_11` and `motivering_2026_11`).

The base database keeps every raw RIKSHIA column, so a derived variable is
added only where something must be combined: across form versions, across the
registrations of one hospital stay, or across registries. "Over the stay"
below means the index stay as the outcome code builds it (registrations and
Patient Register stays linked by transfers, `R/variables/variables_outcomes.R`),
not `sos_mceid`, which in practice holds one registration.

Each step starts with a count on the server (codes, years, share missing),
then a branch with code, synthetic tests and documentation.

## Step 1: STEMI or NSTEMI

- `IndexInfarctType`: 1 STEMI, 2 NSTEMI, NA otherwise, from `INFARCTTYPE`
  (DISCHARGE; 0 no infarction, 1 STEMI, 2 NSTEMI, 9 unknown) on the index
  registration.
- `INFARCTTYPE` starts on 2008-01-01. Decision needed: NA before 2008, or a
  rule from the admission ECG (`ECG_STT_CHANGES`, INITIALCARE).
- Count first: codes per year, and how often registrations of one stay
  disagree.

## Step 2: type of infarction

- `IndexMIType` from `INFARCTCLASSIFICATION` (DISCHARGE, from 2010-09-01),
  with the coding of the variable list (type 1, type 2, …, unknown); NA
  before 2010-09.

## Step 3: length of the index stay

- `IndexStayEnd` (date) and `IndexStayDays` (end minus index date) from the
  index-stay chain the outcomes already build; NA when
  `IndexStayEndUnknown` = 1. Almost no new code.

## Step 4: drugs at discharge, and new at discharge

- `Discharge_<drug>` (1, 0, NA if unknown) and `New_<drug>` (at discharge and
  not at admission) for aspirin, P2Y12 inhibitor, statin, beta blocker,
  ACE inhibitor or ARB, oral anticoagulant and SGLT2 inhibitor, from the
  `*_DISCHARGE` and admission fields (MEDICATION).
- Taken from the **last** registration of the index stay, the one that sends
  the patient home; admission fields from the first.
- The form changed over the years (drug groups split and added); count first
  which fields exist per year, and harmonise to the groups above. LMR after
  discharge stays the source for dispensed drugs.

## Step 5: arrival and delays to PCI

- The reperfusion-triggering ECG is delivered as a raw field after all
  (`REPER_ECG_DATE_MC`, `REPER_ECG_TIME_MC`); delays from it use that field,
  not `D_REPER_ECG_DATE`, which is derived.

- `FirstArrival`: the earliest emergency-department or ward arrival
  (`ADMISSION_ER_DATE/TIME`, `ADMISSION_DATE/TIME`) over the index stay.
- `ER_to_puncture_min` and `Door_to_puncture_min`: from emergency-department
  arrival, and from arrival on the ward or lab, to the puncture of the first
  PCI of the stay (the PCI the SCAAR delays already use). Same rules as the
  SCAAR delays: NA when a time is missing, odd values kept.

## Step 6: revascularisation within 30 days

- `Angio30`, `PCI30` from SCAAR (`REGTYP`, `INTERDAT`) and `CABG30` from
  the Patient Register (KVÅ `FNA`–`FNF`, the ranges used by the prior-coronary
  flags), from the index date to day 30; `Revasc30` = PCI or CABG; the date
  of each first procedure.
- The KVÅ ranges are still to be confirmed (`docs/todo.md`).

## In-hospital course: UCR's copies of MEDICALCARE fields

UCR keeps the in-hospital course in separate tables with several rows per
registration (`MEDICALCARE`: events, LVEF, lipids, glucose, HbA1c;
`MC_IC_LAB`: creatinine, CRP, haemoglobin with sample date and time). The v4
delivery has only the main RIKSHIA file, where UCR puts these values in
columns named `d_<field>`. Several are plain copies, not derivations: the
manually entered LDL is `LDL_CHOLESTEROL_MANUAL` in MEDICALCARE and
`D_LDL_CHOLESTEROL_MANUAL` in our file, and on the v4 data the event and LVEF
columns hold exactly the codes of the raw fields (checked 2026-11-16).
Others are derived: `D_REPER_ECG_DATE` is filled for about three times as
many registrations as the raw `REPER_ECG_DATE_MC`, so it has a rule of its own.

Rule (decided 2026-11-16, amending the decision of 2026-10-09): a `d_`
column is used when the data show it to be a copy of a raw field, or UCR
confirms it; derived `d_` columns are still not used. Each variable is named
for what it is and documented as built from UCR's MEDICALCARE summary. The
questions for UCR (which MEDICALCARE row is copied when there are several;
how `d_REPER_ECG_DATE` is filled) are kept for a later mail.

### Step 7: creatinine and eGFR

- First check on the server: the day of `D_CREATDATE` relative to admission.
  If it is almost always day 0–1, the value is the first sample.
- `Creatinine_first` (µmol/L) from `D_S_CREATININ`, with `Creatinine_day`
  (days from admission to the sample).
- `eGFR_first`: CKD-EPI 2021 (without race), from `Creatinine_first`, age and
  sex.

### Step 8: in-hospital events and LVEF

- `InHosp_cardiogenic_shock`, `InHosp_cardiac_arrest`, `InHosp_reinfarction`,
  `InHosp_bleeding` (TIMI major/minor, grade kept), `InHosp_new_af`,
  `InHosp_mechanical_complication`: 1/0, NA for unknown or not recorded, from
  the corresponding `d_` columns; over the index stay "1 if in any
  registration of the stay".
- `LVEF_class` (1 normal, 2 mildly, 3 moderately, 4 severely reduced) from
  `D_LEFT_VENTRICULAR_FUNCTION`, the worst value over the stay.
- Count first: codes per year (done for six of them), and how often
  registrations of one stay disagree.

### Step 9: GRACE 2.0 risk score (under consideration)

- A 1-year risk score after acute coronary syndrome (GRACE 2.0; Fox et al.,
  BMJ Open 2014) from the admission values of the index registration: age,
  heart rate, systolic blood pressure, creatinine (step 7), Killip class,
  cardiac arrest, ST deviation and an elevated marker. RIKSHIA records no
  Killip class, so it would be derived from pulmonary rales and shock at
  arrival. Whether and how to add it is not yet decided.

## Still to order

The raw MEDICALCARE and MC_IC_LAB tables and the main-file fields missing in
v4 are listed in `docs/v5_fields_to_order.md`.
