# Care trajectory tables

**Files:** `R/variables/variables_care_trajectory.R`,
`R/subprojects/care_trajectory/run_project.R`
(`run_care_trajectory_project(overwrite, include_outpatient = FALSE)`).

**Output** in `derived/subprojects/care_trajectory/base/`:

## `TAMI4_care_events.parquet`

One row per care contact or event, sorted by person, date and source, so a
person's course can be read in order (admission, CT, angiography, PCI,
readmission, death).

| Column | Content |
|---|---|
| `LopNr` | Person |
| `event_date`, `event_end_date` | Start; end (discharge for stays, otherwise the start) |
| `source` | `rikshia`, `scaar`, `scaar_ct`, `par_sv`, `par_ov`, `dors`, `senutv` |
| `event_type` | `coronary_care_admission`, `angio`, `pci`, `angio_pci`, `coronary_ct`, `inpatient_stay`, `outpatient_visit`, `death`, `emigration` |
| `code` | RIKSHIA `DIAG1`; SCAAR `INDIKATION`; CT `INDIKATION_MAIN`; PAR `HDIA`; DORS `ULORSAK` |
| `record_id`, `care_chain_id` | `sos_sid` and `sos_mceid` where the source has them |

PAR outpatient visits are large and left out unless `include_outpatient =
TRUE`. Dispensed drugs (LMR) are not events here; see the presence table.
Incomplete DORS dates use the same midpoint rule as `DeathDate`.

## `TAMI4_registry_presence.parquet`

One row per person found in any source, with `n_<source>`,
`first_<source>` and `last_<source>` for RIKSHIA, SCAAR, SCAAR CT, PAR
inpatient and outpatient, LMR, DORS and emigration. Useful for coverage and
linkage checks, for example SCAAR procedures without a RIKSHIA registration.

These tables do not define events (transfers, new AMI, index); they show
what the registries contain, in order. Definitions stay in the variable
functions.
