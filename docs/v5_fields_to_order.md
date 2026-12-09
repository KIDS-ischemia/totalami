# Fields to order with the v5 delivery

Raw fields and files the base database needs but did not get in v4. Compiled
2026-11-16 from the review of the legacy derived variables
(`resources/legacy_derived_variables_crosswalk.csv`, `prioritet_2026_11`) and
the coverage checks in `docs/development_decisions.md`. Field names are those
of the SWEDEHEART variable list; check each against the list's validity dates
before ordering.

## RIKSHIA, the in-hospital tables in full

UCR keeps the in-hospital course in two tables with several rows per
registration: **`MEDICALCARE`** (events, treatment, LVEF, lipids, glucose,
HbA1c, with `EVENT_DATE`/`EVENT_TIME`) and **`MC_IC_LAB`** (creatinine, CRP,
haemoglobin, with `LABDATE`/`LABTIME`). v4 has only the main file, with one
`d_` copy or summary of each field per registration. Order both tables in
full, in long format, with the keys that link them to the main file
(`SID`, `MCEID`, the MEDICALCARE row number). The fields below are in them.

| Field | Content |
|---|---|
| `CARDIOGENIC_SHOCK` | Cardiogenic shock |
| `RESUSCITATED_CARDIAC_ARREST` | Cardiac arrest with CPR or defibrillation |
| `MYOCARDIAL_REINFARCT_HOSPITAL` | Reinfarction in hospital |
| `BLEEDING_TIMI_HOSPITAL` | Bleeding in hospital |
| `NEW_FIBRILLATION_FLUTTER` | New atrial fibrillation or flutter |
| Heart failure in hospital (field behind `d_VARDSVIKT`) | In-hospital heart failure |
| `AV_BLOCKAGE` | AV block |
| `MECHANICAL_COMPLICATION` | Mechanical complication |
| `LEFT_VENTRICULAR_FUNCTION`, `EF_OBTAINED_BY` | Left ventricular function, and how it was measured |

## RIKSHIA, laboratory values (MEDICALCARE, MC_IC_LAB)

| Field | Content |
|---|---|
| `S_CREATININ` (with date and time) | Creatinine, for eGFR (CKD-EPI) |
| `HEMOGLOBIN` | Haemoglobin |
| `B_GLUCOSE` | Glucose |
| `HBA1CMOL` | HbA1c |
| `LDL_CHOLESTEROL_MANDATORY`, `LDL_CHOLESTEROL_MANUAL`, `HDL_CHOLESTEROL`, `CHOLESTEROL_TOTAL`, `TRIGLYCERIDES` | Lipids |
| `BIOCHEMICAL_MARKER_TYPE`, `BIOCHEMICAL_MARKER_VALUE` | Infarction marker (troponin) and its peak |
| `CRP` | CRP |

## RIKSHIA, main-file fields missing in v4

Checked 2026-11-16 against the field list of UCR's main RIKSHIA file. Most
are newer form fields.

| Field | Content |
|---|---|
| `MINOCA`, `SCAD` | Infarction without obstructive coronary disease; spontaneous coronary artery dissection |
| `PREHOSPITAL_AMB_ALARM_DATE/TIME`, `PREHOSPITAL_AMB_PATIENT_DATE/TIME` | Ambulance alarm and arrival at the patient |
| `E_CIGARETTE_STATUS` | E-cigarette use |
| `PREVIOUS_KOL` | Previous COPD |
| `EZETIMIBE_REG`, `EZETIMIBE_DISCHARGE` | Ezetimibe at admission and discharge |
| `WARD` | Ward |
| `MECHANIC_CIRC`, lactate (`LACTATE_FIRST`, `LACTATE_HIGHEST`) | Mechanical circulatory support; lactate |
| `PARTICIPATION_IN_TRIAL` | Participation in a trial |

## SCB

- **Emigration** (`tj_lev_senutv`): the v4 file ends on 2021-12-31; ask for
  all emigrations (not only the latest) to the end of follow-up.
- **Death date** (`tj_lev_doddatum`): to the end of follow-up, if it is to
  fill incomplete DORS dates.

## Other

- **DORS** complete to the end of follow-up: in v4 the last month was only
  half delivered.
- **Swedish Pacemaker and ICD Register**: an extract for the cohort exists;
  add it to the delivery and the manifest.
