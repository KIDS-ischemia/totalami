# To do

Open tasks for the base database. Items marked *data machine* need access to
the registry data; aggregate results (counts, column names) can be brought
back, individual-level data cannot. Completed tasks and their outcomes are
recorded in `docs/development_decisions.md` and `CHANGELOG.md`.

## Data machine

- [ ] Re-run `check_parquet_columns()`: PAR operation codes (`op1`–`op30`)
      should be found.
- [ ] Confirm the KVÅ ranges for prior PCI (`FNG`) and CABG (`FNA`–`FNF`) on
      the delivered data.

## Without data

- [ ] Index-stay variables from RIKSHIA and SCAAR (STEMI/NSTEMI, MI type,
      length of stay, drugs at discharge, delays to PCI, revascularisation
      within 30 days, in-hospital events): plan in
      `docs/rikshia_variables_plan.md`.
- [ ] Review the proposed priorities in
      `resources/legacy_derived_variables_crosswalk.csv`
      (summary: `docs/legacy_derived_variables.md`).
- [ ] Review `site/publications.yml`: set `verified: true` or remove entries.
- [ ] When v5 arrives: add `resources/code_masking_v5.csv` from its
      specification, point `code_masking` in `registry_manifest.yaml` to it
      and run `check_code_masking()` (updates
      `resources/metadata/variable_availability.csv`). Fields to order:
      `docs/v5_fields_to_order.md`.

## Later

- [ ] Add the Swedish Pacemaker and ICD Register extract for the cohort
      (pacemaker, ICD and CRT implantations before and after index).
