# Plan: SCB background variables

Status: plan, agreed in outline 2026-11-14; each step is decided and built
one at a time. Source: the earlier project's rules in
the definitions document of the earlier TOTAL-AMI database ("Deriverade variabler", version 004, June 2022; not published here).

Today the case_comparator output carries the raw `Civil`, `DispInk*`,
`UtlSvBakg` and `FodelselandGrp` columns, the rikshia output none of them, and
education is missing. The plan adds harmonised variables to both cohorts from
one module (`R/variables/variables_scb.R`), with the raw columns kept beside
them.

## Common rules

- **Year before index**, as for `RTB_year` and `LISA_year` today (the legacy
  document uses the same rule). Values for a year describe the person on
  31 December (RTB) or over the whole year (LISA), so the index year would
  describe the person after the event.
- **Missing year:** every RTB year 1968–2021 and every LISA year 1990–2020 is
  delivered (the legacy document's note that RTB 1998 and 1999 are missing does
  not hold for this delivery), so no gap rule is needed.

## Step 0: counts on the server (done 2026-11-15)

- Education: `Sun2000niva_old` 1990–2018 and `Sun2020Niva_Old` 2019–2020,
  same codes (1–7, `*` not known); a few per cent not known each year.
- Income: `DispInk`/`DispInkFam` 1990–2004, `DispInk04`/`DispInkFam04`
  2004–2020, no missing values; under half a per cent negative. Income per
  consumption unit (household income adjusted for household size):
  `DispInkKE` 1998–2020, `DispInkKE04` 2005–2020 on another scale.
- Civil status: digit codes 1968–1997, letter codes 1998–2021.
- `tj_lev_doddatum` was delivered (in Parquet, not in the manifest); it runs
  to 2021-12-31.

## Step 1: education (built 2026-11-15)

- `Education_level` 1–7 from `Sun2000niva_old` (to 2018) and
  `Sun2020Niva_Old` (from 2019); `*` → NA.
- `Education_3cat`: compulsory (1–2), upper secondary (3–4), post-secondary
  (5–7). `Education_year`: the LISA year used.
- From the latest LISA year up to the year before index with a known level.

## Step 2: disposable income (built 2026-11-16)

- `DispInk_harm`: `DispInk` for LISA years before 2004, `DispInk04` from 2004
  (SCB's definition changed in 2004; both columns exist in 2004 and differ).
  For the household both `DispInkFam_harm` (from 1990) and
  `DispInkKE_harm`, income per consumption unit (`DispInkKE`, adjusted for
  household size, the usual measure, one scale from 1998; `DispInkKE04` uses
  other weights and is not used), decided 2026-11-16.
- No quintiles or other categories in the base database (decided
  2026-11-16): cut-offs depend on which persons they are computed in, so each study categorises income in its own study population.
- Negative values (deficits) are kept as recorded.

## Step 3: civil status (built 2026-11-16)

- `Civil_cat`: married or registered partner (`0`, `2`, `3`, `7`; `G`, `RP`),
  unmarried (`1`, and the children's codes `8`, `9`; `OG`), divorced (`4`;
  `S`, `SP`), widowed (`5`; `Ä`, `EP`). Other values (blank, `6`) → NA.

## Step 4: country of birth (built 2026-11-16)

- `Born_abroad`: 1 if `UtlSvBakg` = 11, 0 for 12, 21, 22.
- `Birth_region`: Sweden, Nordic countries except Sweden, rest of Europe (EU
  and non-EU, former Soviet Union), outside Europe; from `FodelselandGrp`
  (text). `Statslös`, `Okänt` and blank → NA. `tj_lev_grunduppg` has one row
  per person, so the value does not change with the index year.

## Death date

DORS stays the source (`DeathDate`, `CVDeathDate`): it is the cause-of-death
register, gives the underlying cause, and runs to October 2024. SCB's
`DodDatum` (`tj_lev_doddatum`), used by the legacy database, comes from the
2022 SCB delivery and ends in 2021. It may later fill DORS dates with day or
month `00` (`DeathDate_imputed`) and serve as a check of agreement.

## For each step

Counts on the server, then a branch with the code, synthetic tests, rows in
`docs/data_dictionary.md` and a short rule on the site; reasons go in
`docs/development_decisions.md`.
