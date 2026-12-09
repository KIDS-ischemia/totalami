# Delivery v4: what the extract documentation means for the code

Summary of the parts of the extract documentation that matter for the base
database: SCB's technical report 254 985/898 768-7 (matching and SCB
registers) and Socialstyrelsen's specification 29065_2020 (PAR, DORS, LMR).
The documents themselves are not in the repository.

------------------------------------------------------------------------

## Sources and years

| Source | Registers | Years in v4 | Notes |
|---|---|---|---|
| UCR (SWEDEHEART) | RIKSHIA, SCAAR | — | Cases are taken from UCR |
| Socialstyrelsen | PAR inpatient | 1987–2020 | Codes masked (below). Starts with ICD-9, so ICD-7/ICD-8 code lists are never used |
| Socialstyrelsen | PAR outpatient | 2005–2020 | Codes masked |
| Socialstyrelsen | DORS (`ULORSAK`, `MORSAK`) | 1990–2020 | Codes masked |
| Socialstyrelsen | LMR | 2005–2020 | ATC codes masked |
| SCB | RTB | to 2021 (documented: 2020) | Immigrations are sometimes reported late (below) |
| SCB | LISA | 1990–2020 | Income for index dates in 2022 comes from 2020 (`LISA_year`) |
| SCB | IoT | 1968–1989 (manifest) | Amounts for 1978–1993 are in hundreds of SEK; IoT is not used by the code |
| SCB | `tj_lev_kopplkontroller`, `tj_lev_grunduppg`, `tj_lev_senutv` | — | Matching, background and emigration tables |

The years are those in the documentation. The PAR, DORS and LMR files
actually delivered are later extracts (`*_2024`; PAR extracted 2025-03-11)
that run past 2020; `write_dataset_summary()` records the years present in
`resources/metadata/dataset_summary.yaml` (`sources`). The SWEDEHEART data
(RIKSHIA, SCAAR) run to early 2022, so index dates end in 2022.

Follow-up ends on 2024-10-31 (`end_of_followup`, decided 2026-11-14).
Checked month by month on the delivered data: DORS is complete through
October 2024 and ends on 2024-11-30 with November only half filled; PAR
inpatient care is complete through January 2025. The emigration file
(`tj_lev_senutv`, from the 2022 SCB delivery) ends on 2021-12-31, so
emigrations in 2022–2024 are not seen: those persons are followed as if
they still lived in Sweden. `SenUtvDatum` is also the latest emigration
only, so an earlier emigration followed by a return is not seen either.

------------------------------------------------------------------------

## Matching (SCB)

Counts are rounded (three significant figures) or given in words.

- About 387,000 cases came from UCR. SCB drew 5 comparators per case, matched on
  birth year, sex and county at diagnosis, without replacement.
- A case can be a comparator for another case before its own diagnosis.
  `is_comparator_at_any_time` (SCB's `Kontroll`) marks persons who were ever
  drawn as comparators.
- About 1,300 cases were not in SCB's registers at diagnosis and have no
  comparators; about 7,600 had no possible comparator; under a thousand have
  fewer than 5 comparators. That leaves about 378,000 cases with comparators.
- The study population (cases and comparators) is about 2.57 million persons.
- The delivered matching file (`tj_lev_kopplkontroller`) has about 378,000
  cases and 1.89 million comparators (checked 2026-10-09).
- Well under one per cent of the cases have no RIKSHIA registration on their
  index date. Most of them have the index date 1969-01-01, which is a
  placeholder rather than a real admission date; the rest are spread over
  1991–2024. `case_without_rikshia` = 1 marks
  every row of these matched sets, so a study can drop the case and its
  comparators together.

------------------------------------------------------------------------

## Personnummer

A person can change personnummer, and a personnummer can be used by more than
one person. SCB's background table `tj_lev_grunduppg` has three flags:

| Flag | Meaning | How the code handles it |
|---|---|---|
| `SenPNr` | 1 for the latest personnummer; 0 for an earlier one after a change. SCB left both rows in the delivery (section 2.3.3) | `register_grunduppg()` keeps the `SenPNr` = 1 row, so each person has one row; `n_grunduppg_rows` shows how many there were |
| `AterPNr` | 1 if SCB judges that the personnummer has been used by more than one person (e.g. reassigned to an immigrant). Register data before the reuse may belong to someone else | Kept as a flag in both cohorts (case_comparator and rikshia); no rows are dropped |
| `FelSenPNr` | 1 if the latest personnummer is incorrect or incomplete | Kept as a flag in both cohorts when the column is delivered |

The same changes of personnummer give a few persons two rows in the same RTB
or LISA year. The `rtb` and `lisa` views keep a value when the rows agree and
set it to NA when they disagree (`one_row_per_key_sql()`).

Each study decides whether to exclude or run sensitivity analyses on persons
with `AterPNr` = 1 or `FelSenPNr` = 1.

------------------------------------------------------------------------

## RTB and LISA

- **Late immigrations.** Immigrations are sometimes registered in RTB after
  the person arrived, so presence in the population around an immigration
  date is uncertain. The code uses only emigration dates (`tj_lev_senutv`),
  for censoring.
- **LISA runs 1990–2020.** SCB's variable list (bilaga 2) gives income
  variables to 2018, but the delivered files for 2019 and 2020 have income
  for nearly everyone (checked 2026-10-09). Income for a year is final only
  after the year has ended, so case_comparator takes income from the year
  before the index date, at most the latest LISA year in the data
  (`LISA_year`). In v4 every index date from 2022 on uses 2020. Index dates
  before 1991 have no LISA year. Income is named `DispInk` up to 2003 and
  `DispInk04` from 2004.
- **RTB is the population on 31 December.** case_comparator takes civil
  status, parish and municipality from the year before the index date, at
  most the latest RTB year (`RTB_year`; RTB runs to 2021 in v4), so the values describe
  the person before index and do not depend on surviving the index year.
- **IoT amounts** for 1978–1993 are in hundreds of SEK. IoT is not used.

------------------------------------------------------------------------

## Code masking (Socialstyrelsen)

To reduce the risk of identification, Socialstyrelsen kept some codes in
full, truncated others and blanked the rest. The rules below come from the
specification of the earlier extract (29065_2020). The files on the server
are a later extract (`*_42340_2024`, PAR extracted 2025-03-11; the delivery
letter has no masking rules), so the rules were checked against the data
with `R/ingest/check_masking_in_data.R` (2026-10-09):

- **PAR diagnoses (all positions), DORS causes and PAR operation codes
  follow the rules.** A masked code is delivered as the marker `[BLANKAD]`
  (in PAR outpatient care about half of all diagnosis positions). Codes the
  rules do not allow are rare: 0.02 % of outpatient and 0.01 % of inpatient
  diagnosis positions, 0.3 % of DORS causes, and 1–2 % of operation codes
  (mainly non-cardiac KVÅ groups such as XS, AC, ZV, DT).
- **LMR is not masked.** ATC codes are delivered in full (7 characters) for
  all groups, including those the specification truncates or blanks.
- DORS has about 15,000 causes written with a leading `-` (for example
  `-I21`); what the dash means is not known, and whether underlying causes
  (`ULORSAK`) have it is not yet checked. An underlying cause written with
  a dash would not count as cardiovascular death in the code.

The rules that hold for this delivery:

- **ICD-10, truncated to 3 characters:** B20–B24, C00–C97, G30–G31, J00–J99,
  L40, M00–M04, M10–M30, M36–M99, N00–N29, S52, S72.
- **ICD-10, kept in full:** B34, D45–D89, E10–E14, E78, F10–F41, F90, H35,
  H43, H45, H92, I00–I99, K22–K92, M05–M09, M31–M35, N42, N50, N93–N95, N99,
  O08, O10, O90, P96, Q61, R00–R09, R21, R31, T81, U04, U07, U98, Z49, Z94,
  Z99.
- **ICD-10, all other codes:** blanked.
- **ICD-9 and ICD-8, kept in full** (first three digits decide): 140–208,
  230–234, 250, 272, 274, 279, 280–289, 290, 292–300, 390–398, 401–405,
  410–436, 440–443, 456, 459, 490–519, 530–534, 555–558, 569, 570–573, 578,
  580–599, 602, 627, 646, 696, 710–714, 753, 780–789, 985, 998. All others
  blanked.
- **ATC:** all codes in full (the specification's ATC rules do not apply to
  the delivered LMR).
- **Operation codes kept in full:** KVÅ codes starting with F or AF, DR012–DR020,
  DR055–DR061, JMA00, JMA10, JMA11, JMA29, KAS10, KAS20; KOP codes V9253,
  V9200, V9211, V9212, V9531, V9532, 3065, 3066, 3068, 3092, 3105, 3127, 3158,
  3080, 9253, 9200, 9211, 9212, 9531, 9532. All others blanked.

The rules are in `resources/code_masking_v4.csv`.
`R/ingest/check_code_masking.R` checks every code list in `resources/`
against them and writes the codes that can never match to
`resources/metadata/code_masking_check.csv`. A truncated code (N185 delivered
as N18) cannot match a 4-character code in a list; a blanked code cannot
match at all. The next delivery (v5) is expected to be less masked and needs
its own file, `resources/code_masking_v5.csv`, from its specification.

### What is not affected

The I chapter is kept in full, so AMI, stroke and heart failure (baseline
and outcomes), hypertension, and cardiovascular death from DORS are not
affected. Diabetes (E10–E14), lipid disorders (E78), malignancy (3-character
C codes), COPD and asthma (3-character J codes) and AIDS (B20–B24) match as
before. LMR is not masked, so all drug flags are unaffected. Coronary KVÅ
codes (FNG, FNA–FNF) are kept.

### Affected variables

From the check of 2026-10-08 (718 codes in 85 patterns: 20 truncated, 82
blanked).

The status (added 2026-10-09) is computed per kom and Charlson variable by
`variable_availability()` from the masking rules and written to
`resources/metadata/variable_availability.csv`: **available** (every code
kept), **partial** (some codes lost; the flag is 0/1 but undercounts) or
**unavailable** (every code lost). An unavailable flag is NA, not 0, since
0 would say that nobody has the condition; the Charlson scores count it as
0. The pipelines list the NA variables in `summary.txt`
(`unavailable_in_delivery`). Variables outside kom and Charlson (—) are not
given a status and stay 0/1.

| Variable | Status | Codes lost | Consequence |
|---|---|---|---|
| `CCI_hemiplegia` | **Unavailable (NA)** | G114, G80–G83 blanked; ICD-9 342, 343, 344A–F blanked | NA for everyone (was always 0). Counts as 0 in `CCI_unweighted` and `CCI_weighted`, so weight 2 never contributes |
| `CCI_dementia` | Partial | F00–F03, F051 blanked; G311, G319 truncated; ICD-9 331A–X blanked | Only Alzheimer's (G30) from 1997, and ICD-9 290/294B. Strong undercount |
| `CCI_cerebrovascular_disease` | Partial | G45 (TIA) blanked; ICD-9 437, 438 blanked | TIA and late effects of stroke missing; I60–I64, I67, I69 remain |
| `CCI_mild_liver_disease` | Partial | B15–B19 (viral hepatitis) blanked; ICD-9 070 blanked | Only K70–K75 codes remain |
| `CCI_severe_liver_disease` (via `liver_special`) | Available; `liver_special` partial | R18 (ascites) blanked | Mild liver disease plus ascites no longer gives severe liver disease from ICD-10; I85, I982, I983 remain |
| `CCI_renal_disease` | Partial | N032–N037, N052–N057, N250 truncated; ICD-9 V42A, V45B, V56 blanked | Glomerular disease subcodes lost; N18, N19, dialysis (Z49, Z992), transplant (Z940) remain |
| `CCI_rheumatic_disease` | Partial | M123 truncated; ICD-9 446, 719D, 720, 725 blanked | Minor undercount |
| `CCI_peripheral_vascular_disease` | Partial | ICD-9 447B blanked | Minor |
| `CCI_aids` | Partial | F024, O987, R75, Z219, Z717 blanked; ICD-9 079J blanked | B20–B24 remain; minor |
| `kom_thyroid_disease` | **Unavailable (NA)** | E00–E07 blanked | NA for everyone (was always 0) |
| `kom_tia` | Partial | G45 blanked | Only ICD-9 435 (1987–1997) counts; TIA from 1997 missing |
| `kom_renal_failure` | Partial | T795 blanked | Minor (traumatic anuria) |
| `kom_dialysis` | Partial | ICD-9 V56A, V45B blanked | Dialysis before 1997 only from KOP operation codes; Z49, Z992 and operation codes remain |
| `kom_other_bleeding` | Partial | R58 blanked | Unspecified haemorrhage lost; T810, I983, D629 remain |
| `kom_heart_failure` | Partial | P290 blanked | None in practice (neonatal) |
| `HTN_diagnosis` | — (0/1) | 400 blanked | None: 400 is an ICD-8 code and PAR starts in 1987 |
| `PRIOR_revasc_status` | — (0/1) | Z951, Z955 blanked | Prior CABG/PCI only from KVÅ (FNA–FNG) and SCAAR |

The full list is in `resources/metadata/code_masking_check.csv`. A Charlson
index from v4 is a modified index (no hemiplegia, little dementia) and should
be reported as such.
