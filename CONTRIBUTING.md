# Contributing to TOTAL-AMI

Thank you for reviewing or improving the code of the TOTAL-AMI research
project. This page says how to report a problem and how to propose a change.

## Never share registry data

The repository holds code, code lists, documentation and synthetic test
data only. Never put in an issue, a commit or a pull request:

- individual-level data, extracts or screenshots of data,
- `LopNr` values or anything that identifies a person,
- exact small counts from the delivered data. Describe results in words
  ("a few", "under one per cent") or round them.

Paths and settings of your own machine belong in your local `config.yaml`,
which is not committed; `config.yaml.example` shows the format.

## Reporting a problem

Open an issue on GitHub. Say which
variable or dataset, what you expected and why (for example the code list or
reference you compared with), and, if you can, a small made-up example that
shows the problem.

## Proposing a change

1. Create a branch from `main`; one branch per change.
2. Make the change:
   - **Definitions** live in `resources/variable_definitions_*.csv`, not in
     the R code. A new or changed code list should name its source.
   - **Rules** (date windows, censoring, linkage) live in `R/variables/` and
     `R/subprojects/`. Keep the code simple and explicit, and explain
     registry-specific logic where it is implemented (see `AGENTS.md` for
     the code style).
   - **Tests**: add a case to the synthetic tests in `tests/` that fails
     without your change and passes with it. Tests must not need registry
     data.
   - **Documentation**: update `docs/` and the site in the same change, and
     add a line to `CHANGELOG.md`. Record design decisions, with the date, in
     `docs/development_decisions.md`.
3. Run all tests:
   ```bash
   for f in tests/test_*.R; do Rscript "$f" > /dev/null 2>&1 && echo "ok    $f" || echo "FAIL  $f"; done
   ```
4. Open a pull request. Describe what changes for the datasets in words. If
   you checked the change on the delivered data, report the result in words,
   without tables of counts.

Every pull request to `main` is reviewed and merged by the maintainer; the
datasets are built from `main`. By contributing you agree that your
contribution is licensed under the repository's licences: EUPL-1.2 for code,
CC BY 4.0 for documentation and code lists.

## Code lists from other sources

Code lists transcribed from publications or registry documentation keep
their source's terms (see the Licence section of the README). Name the
source in the CSV's notes and in the documentation.
