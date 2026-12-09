# Changelog

Changes to the code and the definitions, newest first. Results on the
delivered data are described in words; the checks behind them are in
`docs/development_decisions.md`.

## Unreleased

### Changed

- README and site state the review status: the code has not yet been
  reviewed independently, and users should check each variable they use.
- Zenodo DOI in the README and `CITATION.cff`.
- The site moves to <https://totalami.se/>; the GitHub Pages address
  forwards to it.

## 4.7 (December 2026, first public release)

The repository moves to <https://github.com/KIDS-ischemia/totalami> and the
site to <https://kids-ischemia.github.io/totalami/>. The earlier history is
kept privately; this version starts the public history.

### Added

- **Education** in both cohorts: `Education_level` (1–7), `Education_3cat`
  and `Education_year`, from LISA in the year before index (latest earlier
  year when not known).
- **Disposable income** in both cohorts: `DispInk_harm`, `DispInkFam_harm`
  (SCB's new definition from 2004, the old one before) and `DispInkKE_harm`
  (per consumption unit, one scale from 1998); amounts, no categories.
- **Civil status** in both cohorts: `Civil_cat` (married or registered
  partner, unmarried, divorced, widowed) from RTB's digit and letter codes;
  `RTB_year` now also in the rikshia output.
- **Country of birth** in both cohorts: `Born_abroad` and `Birth_region`
  (Sweden, other Nordic countries, rest of Europe, outside Europe), and
  SCB's own groups in `Birth_country_group`.
- **Category labels**: `resources/category_labels.csv` and
  `label_categories()` turn the coded category variables into labelled
  factors. Plan for
  the SCB background variables: `docs/scb_background_variables_plan.md`.
- **First creatinine and eGFR** (rikshia): `Creatinine_first`,
  `Creatinine_day` and `eGFR_first` (CKD-EPI 2021), from UCR's copy of the
  first creatinine sample.

### Fixed

- RIKSHIA admission dates before the start of the register (1991) are
  typing errors and are treated as missing, in every module; the QC note
  counts them.

### Changed

- **Prepared for publication.** The legacy definitions document is removed;
  e-mail addresses, server paths and server sizing are gone from the README
  and `config.yaml.example`; counts from the delivered data are rounded or
  given in words throughout; the README states that the repository holds no
  data; licence notes are completed (EUPL notice, renv, Charlson licence
  link, contributions in CONTRIBUTING); the publications page is marked as
  possible TOTAL-AMI publications (beta); `docs/todo.md` keeps open tasks
  only.
- **Wording: TOTAL-AMI is a research project.** The site, README and
  citation describe the project and its own analysis datasets; they state
  that the project does not share data, run analyses for others or offer
  database services, and that the code is published so that its methods
  can be checked and reused. Downstream "projects" in the documentation are
  now "studies".

- **End of follow-up** is 2024-10-31, the last month in which DORS is
  complete, not the end of 2024 (`end_of_followup` in `config.yaml`). The
  emigration file ends in 2021; later emigrations are not seen.

## 4.6 (November 2026, prepared for external review)

### Fixed

- **New AMI in the first 30 days.** The index stay now follows chains of
  transfers between hospitals, so a transfer is no longer counted as a new
  infarction. When the end of the index stay is unknown (discharge date
  missing or before admission) no new AMI is counted from RIKSHIA in days
  1–30, and the new column `IndexStayEndUnknown` marks these rows. Before,
  a discharge date before admission could make the index registration its
  own reinfarction on day 0. Duplicate records of a transfer count as one
  stay. Inpatient stays in the Patient Register also link the chain, so a leg
  in a ward that does not register in RIKSHIA (for example cardiac surgery)
  no longer makes the return registration a new infarction. A registration
  where the patient was transferred from another hospital or unit is not a
  new infarction either.
- **Outcomes from PAR after a long index stay.** AMI from day 31, stroke and
  heart-failure hospitalisation from PAR must now start after the end of the
  index stay when that end is known, so a transfer leg of a stay longer than
  the blanking period is no longer counted as a new event.
- **Civil status, parish and municipality (case–comparator).** Taken from
  RTB for the year before the index date (`RTB_year`), as income already
  was. The index year's RTB is the population on 31 December, which left out
  cases who died during that year while their comparators had values.
- **SCAAR during the index stay.** A stay without a valid discharge date
  now ends 30 days after admission for the SCAAR flags, as for the delays.
  Before, it took in every later procedure of the person.
- **SCAAR delays.** Taken from the first PCI by date, then the earliest
  puncture; ties are broken the same way in every run, so a rebuild gives the
  same result. `SCAAR_indikation` likewise.
- **Registrations without an admission date (RIKSHIA dataset).** Kept, but
  every variable measured from the index date is NA instead of 0.
- **Code lists.** Charlson ICD-9: malignancy 175–179 and metastatic tumour
  198 added (as in Ludvigsson et al. 2021). Antihypertensive drugs: C03EA
  added. Bile acid sequestrants: colestyramine (C10AC01) added. The unused
  `variable_definitions_kva.csv` was removed.
- **Smaller fixes.** `RTB_year` and `LISA_year` are NA for index dates
  before the data start. New `DeathBeforeIndex` flags a DORS death before the
  index date, counted in the QC notes; a death in a month that ends on the
  index date is no longer lost. `PRIOR_rikshia_admission` counts only earlier
  AMI registrations. A discharge date before admission is handled the same
  way in all SCAAR linkage.
- Two Swedish labels in the coronary CT field list were garbled
  (`resources/scaar_ct_fields.csv`).

### Added

- Licence: EUPL-1.2 for the code, CC BY 4.0 for documentation and code
  lists (see README). Citation metadata with the steering group as authors
  (`CITATION.cff`).
- Tests: SCAAR flags, single codes against the code lists, and new cases for
  each fix above (all on synthetic registries).
- `CONTRIBUTING.md`, this changelog, a pull request template.

### Changed

- Documentation brought in line with the code (data dictionary, pipeline
  pages, site); counts from the data are rounded or described in words.
- Setup works on macOS and Windows as well as Linux (`.Rprofile`,
  `renv.lock`).
- The Outcomes page lists every outcome, all-cause and cardiovascular death
  included, with its date, event and time columns.
- The Elixhauser index is no longer planned. The Swedish Pacemaker and ICD
  Register extract is listed as a later addition.

## 4.5 and earlier (October 2026)

First complete build from the v4 delivery: RIKSHIA and case–comparator
datasets, SCAAR procedure and coronary CT tables, care trajectory, comorbidity
(kom) and Charlson flags, drugs, diabetes and hypertension, outcomes, and
checks of the delivery's code masking.
