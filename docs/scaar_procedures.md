# SCAAR procedure and CT tables

**Files:** `R/variables/variables_scaar_procedures.R` (`build_scaar_procedures()`),
`R/subprojects/scaar_procedures/run_project.R` (`run_scaar_procedures_project()`),
field list `resources/scaar_procedure_fields.csv`.

**Output** in `derived/subprojects/scaar_procedures/base/`:

- `TAMI4_scaar_procedures.parquet`: one row per angiography/PCI registration
  (`sos_procedur`), 55 fields, `resources/scaar_procedure_fields.csv`.
- `TAMI4_scaar_ct_examinations.parquet`: one row per coronary CT angiography
  (`sos_ctprocedur`, SCAAR's CT module), 36 fields (indication, risk
  factors, calcium score, most severe stenosis and its grade, vulnerable
  plaque, CT-FFR/perfusion, LVEF, complications),
  `resources/scaar_ct_fields.csv`. The CT file has no care-chain id; link it
  to other events by `LopNr` and `examination_date`.

The raw SCAAR table has 262 columns with numeric codes, fields that start or
change over the years, and UCR-derived `d_` columns mixed in. This table does
the common cleaning once, so studies start from the same definitions:

- a selected set of 55 raw fields under readable names (procedure type,
  indication, urgency, patient history, clinical status, access site,
  angiographic findings, decisions, adjuncts, lab and ward complications);
- codes kept as recorded, with codes labelled *Okänt/Okänd* in the SWEDEHEART
  variable list set to NA, and values on procedures before a field's
  `valid_from` date set to NA;
- date and clock time combined into time stamps, delays in minutes;
- `procedure_id` (`sos_sid`) and `care_chain_id` (`sos_mceid`) kept for
  linkage; no UCR `d_` fields are used.

`procedure_type` is SCAAR's `REGTYP` per registration: 1 angiography, 2 PCI,
3 angiography and PCI in the same session. A PCI is always preceded by an
angiography; type 2 means the PCI was registered on its own because the
angiography was registered earlier, for example a staged PCI or a PCI after
an angiography at another hospital. `is_angio` (types 1 and 3) is therefore
not "every angiography the person had"; to find a person's diagnostic
angiography for a type 2 PCI, look at their earlier registrations.

The coding of every field is in `resources/scaar_procedure_fields.csv`
(copied from the variable list) and on the documentation site. To add a
field, add a row to that file; a field missing from a delivery becomes an NA
column with a warning.

Stent, segment, stenosis and bifurcation details (separate SCAAR tables) are
left to each study.
