# Legacy derived variables: crosswalk to raw fields

`resources/legacy_derived_variables_crosswalk.csv` goes through the 356
derived variables in the legacy TOTAL-AMI inventory (`Total_AMI_Genomgång av
deriverade variabler_V1.xlsx`, sheet `Deriverade unika`). These are UCR's
`d_` variables in the RIKSHIA delivery, including the SEPHIA follow-up
(`fo1_`, `fo2_`). UCR does not publish how they are derived, so each one is
matched to the raw SWEDEHEART fields it most likely rests on, using the
SWEDEHEART variable list (`Variabellista SWEDEHEART 2026.xlsx`, codings in
`Värdemängd`) and the column names in the current delivery.

Generated 2026-10-07 by rule-based matching followed by review of the
groups. It is a proposal: priorities and definitions are for the project
group to confirm.

**Review 2026-11-16.** Two columns record a second review against the code
as it is now: `prioritet_2026_11` (Klar: already produced; Ja: to build, see
`docs/rikshia_variables_plan.md`; Ja, kräver råfält (v5): to build once the
raw fields are delivered, see `docs/v5_fields_to_order.md`; Kanske; Nej) and
`motivering_2026_11`. Most of the inventory is not needed: the base database
keeps the raw RIKSHIA columns, quality indicators and delay classes are not
research variables, death, demographics and dispensed drugs come from DORS,
SCB and LMR, and definitions over `sos_mceid` are replaced by the index-stay
chain, because `sos_mceid` in practice holds one registration.

## Columns

| Column | Content |
|---|---|
| `variabel`, `etikett` | Name and label from the inventory |
| `grupp` | Kind of variable (delay, care-chain procedure, quality indicator, …) |
| `förslag_prioritet` | Proposed category using the inventory's own scale: Ja (specify with project funds), Kanske (discuss), Nej (not with project funds) |
| `dokumenterad_i_variabellistan` | Whether the derived variable itself is in the SWEDEHEART list, and in which table |
| `kodning_värdemängd`, `giltig_från` | Coding and start of validity from the list (derived variable or its raw counterpart) |
| `råfält` | Raw fields the proposed definition needs |
| `råfält_i_leveransen` | Ja / Delvis (which are missing) / Nej, checked against the delivered Parquet schema |
| `förslag_definition` | Proposed definition from raw fields |
| `motsvarighet_i_koden` | Variable already produced by this repository, if any |
| `kommentar` | Notes, e.g. MCE-level documentation or unexplained derivations |
| `prioritet_2026_11`, `motivering_2026_11` | Revised category and reason (review 2026-11-16) |

## Findings

- **The delivery has many raw fields.** The RIKSHIA file has 166 raw columns
  for the index stay, 392 raw follow-up and physiotherapy columns (`fo1_`,
  `fo2_`, `ph1_`, `ph2_`) and 307 derived `d_` columns; 446 of the raw
  columns are in the variable list with their coding. Raw admission,
  discharge, medication, diagnosis (`DIAG1`–`DIAG31`) and SEPHIA fields are
  delivered.
- **What is missing is mainly the in-hospital events** (table `MEDICALCARE`:
  cardiogenic shock, reinfarction, bleeding, new atrial fibrillation, LVEF and
  others), which are delivered only as UCR's `d_` versions.
- **The delivery check is partial.** `råfält_i_leveransen` is filled in for
  146 of the 356 variables, those whose proposal names raw fields: all
  delivered for 45, some for 56, none for 45. It compares field names only,
  so a raw field delivered under another name is missed; a label search found
  12 such cases (follow-up labs and lipid drugs in SEPHIA). Check a variable
  against the schema before ordering fields from UCR.
- **79 of the 356 derived variables (about one in five) are documented** in
  the variable list. 38 of these are care-chain (MCE) versions in
  `MEDICALCARE_MCE`: the same raw field combined over the registrations of
  one care chain, with the coding given. They are not used as they are
  (decision 2026-10-09): definitions are built from the raw fields, and the
  MCE versions serve only as a reference for the coding.
- **The care-chain id `sos_mceid` is in the delivery**, but in practice it
  holds one registration each and does not group transfers (checked
  2026-11; `site/registries.qmd`), so care-chain definitions use the
  index-stay chain instead.
- **42 variables have neither documentation nor an identifiable raw field.**
- **Quality indicators (68, `d_NR_*`, `d_MALGRP_*`, `fo*_Q4/Q6`) are proposed
  as Nej**: they follow SWEDEHEART's yearly indicator rules and are not
  research variables. Death and censoring variables are replaced by the
  DORS-based variables already produced here; delay classes and the
  duplicate time-format delays by the minute versions.
- **SCAAR `d_PCI` and `d_ANGIO` are derived too.** The code now uses the raw
  procedure type `REGTYP` (1 angio, 2 PCI, 3 angio + PCI) instead.

## Proposed Ja (30)

STEMI reperfusion delays in minutes (symptom onset, first or
reperfusion-triggering ECG, emergency department arrival to PCI), index AMI
and STEMI from raw diagnoses and infarction type, angiography, PCI and CABG
during the care chain and within 30 days, first arrival in the care chain,
key in-hospital events (cardiogenic shock, cardiac arrest, reinfarction,
bleeding, new atrial fibrillation, in-hospital heart failure, LVEF), first
creatinine and creatinine clearance, LDL, HbA1c, glucose, haemoglobin and the
infarction marker.
