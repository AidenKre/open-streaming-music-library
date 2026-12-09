# Constraints

The checks this repository runs, what fails a run today, what is decided but not
switched on yet, and counts of what the decided checks would find.

`tools/check.py` is the one script behind the `make` targets. Its `ENABLED` list
names the checks switched on for the server and the app: `format`, `floor-guard`
and `tests`. The files in `tools/` are checked in full whatever it lists.
A check is added to `ENABLED` in the same change that makes CI enforce it.

## Running the checks

| Command | What it does | Speed |
| --- | --- | --- |
| `make hooks` | Uses `.githooks/` for this clone and its worktrees. Run once. | |
| pre-commit hook | gitleaks on the staged changes, then `check.py fix --staged` and `check.py fast --staged` | 90 s deadline |
| `make format` | Rewrites changed files: formatters only | seconds |
| `make fix` | Rewrites changed files: formatters and safe auto-fixes | seconds |
| `make check-fast` | Changed files: format, lint, types, floor guard | seconds |
| `make check` | `check-fast`, then the tests named after the changed files | minutes |
| `make check-full` | The checks CI runs, on a Mac, plus a secrets scan of the branch | CI-length |
| `make codegen` | Regenerates the app's generated Dart code when it is stale | ~40 s |

"Changed" is measured against `BASE` (default `origin/main`). A tree that passed
`fast` or `tests` is not checked again until it changes. CI runs on every pull
request (`.github/workflows/checks.yml` and `guard.yml`), after each push to
`main` (`checks.yml`) and nightly on `main` (`reference.yml`).

## Limits

| Limit | Value | Where |
| --- | --- | --- |
| Output per tool | 30 lines | `MAX_LINES` in `tools/check.py` |
| `dart fix --apply` | 20 files a run, and no new file after 30 s | `MAX_DART_FIX`, `DART_FIX_BUDGET` in `tools/check.py` |
| Pre-commit hook | 90 s for its checks; out of time or a missing tool lets the commit through with a note | `.githooks/pre-commit` |
| Reason for a suppression or skipped test | 5 words or more | `MIN_WORDS` in `tools/floor_guard.py` |
| Changed-lines coverage | 80% (reported, not enforced) | `checks.yml` |
| CI job time | backend 30 min, frontend 45, large-archive 30, backend-macos 20, guard 10, frontend-reference 60 | `.github/workflows/` |

`check.py` exits 0 clean, 2 something to fix, 64 a bad command line, 69 a tool
is missing, 75 out of time (`OSML_RUN_DEADLINE`).

## Floor

`tools/floor_guard.py` reads a change's diff and stops the cheap ways to a green
build. Its docstring is the full rule list. In short:

- A new suppression (`noqa`, `pyright:`, `pragma: no cover`, `fmt: off`/`skip`,
  `isort: skip`, Dart `ignore:`, `ignore_for_file:`, `coverage:ignore-`,
  `dart format off`) needs a `Reason:` comment of five words or more directly above.
- A new skipped or expected-to-fail test needs a reason of five words or more.
- A new full-line comment that is commented-out Python or Dart code fails.
- A dependency change needs a `Dependency:` line in the commit message.
- Exemptions only shrink: ruff per-file ignores, pyright `ignore` globs, Dart
  `analyzer: exclude` globs, folder `analysis_options.yaml` files that turn a rule
  off, whole-file suppressions, and the entries of a baseline file. The one change
  that may add an exemption is the one that switches on what it exempts from.
- Bar files, removed tests, tests with fewer assertions, and counts that rise in a
  "Measured" table of this file are flagged for maintainer review. They never fail
  the guard by themselves.

CI's `guard` job runs `main`'s copy of the guard on each pull request. The
pre-commit hook, `make check-fast` and `make check-full` run the checkout's own
copy, and there a grown exemption and a missing `Dependency:` line are notes: only
CI sees the whole change, so only CI fails on them.

## Enforced

A failure here fails the run that checks it: CI, the pre-commit hook or `make`.

| Check | Why | Checked by | Where |
| --- | --- | --- | --- |
| `tools/` tests, under Python 3.9 | The scripts run under the Mac's system `python3` | `make full-tools` | CI `backend` job, `make check-full` |
| `tools/` ruff check, ruff format, pyright standard | The checks hold themselves to the bar | `tools/ruff.toml`, `tools/pyrightconfig.json`; `check.py fast` on changed `tools/` files | CI `backend` job, pre-commit, `make check-fast` |
| Server formatting | One layout, so a diff shows only the change | `ruff format --check`, ruff 0.16.9, 100 columns (`backend/pyproject.toml`) | CI `backend` job, pre-commit, `make check-fast`, `make check-full` |
| App formatting | One layout, so a diff shows only the change | `dart format`, 80 columns, tracked files | CI `frontend` job, pre-commit, `make check-fast`, `make check-full` |
| Floor guard | Stops the cheap ways to a green build | `tools/floor_guard.py` | CI `guard` job, pre-commit, `make check-fast`, `make check-full` |
| Tests of the changed code | A failure shows before the push | `check.py tests`: the test files named after the changed files | `make check` |
| Lock files match | A run uses the pinned versions | `uv sync --locked`, `flutter pub get --enforce-lockfile` | CI |
| Server tests | Behaviour | `pytest -n 4` | CI `backend` job |
| Large-archive tests | 100,000-entry archives, left out of the ordinary run | `pytest -m large_archive` | CI `large-archive` job |
| macOS-only server tests | Case-insensitive disks, `F_FULLFSYNC` | the files listed in `checks.yml` | CI `backend-macos` job |
| App tests, in shards | Behaviour | `flutter test` over `test_shards/` and the files the shards leave out | CI `frontend` job |
| Suggestion pools timing test | A timing budget | `suggestion_pools_perf_test.dart`, alone | CI `frontend` job |
| macOS app build | The app still builds | `flutter build macos --debug` | CI `frontend` job |
| Each test file alone | A test that passes only beside its shard | `flutter test` per file | CI `frontend-reference`, nightly on `main` |
| Secrets in staged changes | The repository is public | gitleaks 8.25 or newer | pre-commit, when gitleaks is installed |
| Secrets in the pull request's commits | The repository is public | gitleaks 8.30.1, `main`'s `.gitleaks.toml` | CI `guard` job |
| `.githooks/pre-commit` is executable | Git skips a hook that is not | the file's mode | CI `guard` job |

### Runs, reports only

| Check | Settings today | Where |
| --- | --- | --- |
| ruff check | ruff 0.16.9, the server lint rules below with no per-file ignores yet, 100 columns (`backend/pyproject.toml`) | CI `backend` job |
| pyright | 1.1.414, standard mode (its default), no settings file | CI `backend` job |
| flutter analyze `--fatal-infos` | `frontend/analysis_options.yaml` (`package:lints/recommended.yaml`) | CI `frontend` job |
| Changed-lines coverage, 80% | `diff-cover` on `coverage.xml` and `lcov.info` | CI, pull requests only |
| Every changed `lib/` file has a coverage record, except those in `DECLARATION_ONLY` in `tools/check.py` | `check.py coverage-imports`, `coverage-assert` | CI, pull requests only |

## Decided, not yet enforced

Each is switched on as the last column says: a name added to `ENABLED` in
`tools/check.py`, or a setting in `frontend/analysis_options.yaml`, in the same
change that drops `continue-on-error` from its CI step.

| Check | Decided settings | Switched on by |
| --- | --- | --- |
| Server lint | ruff `E W F I UP B BLE S C4 SIM RET PIE PERF RUF ERA001 PGH003 PGH004 PLE PLW EXE T20`, `E501` ignored (the formatter owns line length). `S101` (assert) is not checked in `tests/`. `F811` stays checked, and its findings are fixed first. Other per-file ignores are still to be measured | `lint` |
| Server annotations | ruff `ANN` | `annotations` |
| Server types | pyright standard; errors counted per file and rule against `tools/pyright_baseline.json`, which may only shrink | `types` |
| App lint | `flutter_lints` 6 plus `document_ignores`, `unnecessary_ignore`, `prefer_final_locals`, `directives_ordering`, `unnecessary_lambdas`, `only_throw_errors` | `lint`, and the rules in `frontend/analysis_options.yaml` |
| App strict analysis | `strict-casts`, `strict-inference`, `strict-raw-types`, `avoid_annotating_with_dynamic` | `frontend/analysis_options.yaml` |
| Changed-lines coverage | 80% | `coverage` |
| Code shape | the limits below; existing violations held in `tools/shape_baseline.json`, which may only shrink | `shape` (not yet a check name in `tools/check.py`) |

Code-shape limits decided (Python: ruff and a line-count script; Dart:
dart_code_linter):

| Limit | `app/` and `lib/` | `tests/` and `test/` |
| --- | --- | --- |
| Complexity | 15 | 15 |
| Statements per function (Python) | 60 | 100 |
| Parameters | 7 | not checked |
| Nesting | 5 | 5 |
| Function length | 80 lines | 120 lines |
| File length | 800 lines | 1,500 lines |

## Measured, not yet enforced

What the checks that are decided but off would find. The floor guard reads the
tables under this heading and flags a count that rises for maintainer review.
Each row names the settings it was measured with; where they differ from what CI
runs today, the CI log shows a different number. Tools: ruff 0.16.9, pyright
1.1.414, Dart 3.12.0, Flutter 3.44.0, with the server's and the app's
dependencies installed and the generated Dart code built.

Server, Python (tracked files: `app/` 175, `tests/` 575, `scripts/` 2):

| Check | Settings | `app/` | `tests/` | `scripts/` |
| --- | --- | --- | --- | --- |
| ruff check, findings | `--line-length 100 --select E,W,F,I,UP,B,BLE,S,C4,SIM,RET,PIE,PERF,RUF,PGH003,PGH004,PLE,PLW,EXE,T20 --ignore E501 --per-file-ignores 'tests/**:S101'` | 1,241 | 4,389 (2,443 `F811`) | 10 |
| ruff check `ANN`, findings | `--line-length 100 --select ANN` | 2,154 | 36,176 | 18 |
| pyright errors | standard mode, `--pythonplatform Linux` | 314 | 4,124 | 4 |

App, Dart (tracked files: `lib/` 345, `test/` 607, `tool/` 1):

| Check | Settings | `lib/` | `test/` | `tool/` |
| --- | --- | --- | --- | --- |
| flutter analyze, findings | the decided app lint and strict analysis above, on a copy with `flutter_lints` 6.0.0 added | 153 | 605 | 0 |

The analyzer's 758 findings by rule: `directives_ordering` 421,
`inference_failure_on_collection_literal` 112, `only_throw_errors` 74,
`unnecessary_lambdas` 68, `strict_raw_type` 33, `document_ignores` 24,
`unnecessary_ignore` 10, `prefer_final_locals` 6, other 10. Of them, 5 are errors
(strict casts), 148 warnings and 605 infos.

## Earlier measurements

Taken before the code was reformatted and not repeated since; the line counts are
higher now.

`dart fix --apply` on one file, median of three runs on a 12-core Mac under load:
3.1 s for `lib/services/uploads/upload_manager.dart` (2,872 lines, 4 fixes), 2.8 s
for `lib/playback/playback_requests.dart` (505 lines, 2 fixes). At about 3 s a
file, the 30 s budget fits about ten files.

Code shape, counted by a review of the Phase 10 code; an empty cell was not
counted. Functions or files over the decided limits:

| Check | `app/` | `tests/` | `lib/` |
| --- | --- | --- | --- |
| Complexity over 15 | 33 | | 77 |
| Parameters over 7 | 50 | | 20 |
| Statements over 60 (Python) | 16 | | |
| Nesting over 5 | 9 | | 23 |
| Function length over 80 lines | 43 | | 55 |
| Function length over 100 lines (`tests/` limit: 120) | | 3 | |
| File length over 800 lines | 13 | | 14 |
| File length over 1,500 lines | | 10 | |

## Changing the bar

- The bar files are listed once, in `tools/floor_guard.py`: `BAR_NAMES` (in any
  folder), `BAR_PATHS`, `PYPROJECT_BAR`, and the parts of `pubspec.yaml` and
  `conftest.py` it names. This file is one of them.
- A change to a bar file, a removed test, a test with fewer assertions, and a
  count that rises in a "Measured" table are flagged for maintainer review: the
  guard prints an `attention:` line in the CI log and the job summary.
- An exemption that grows outside the change that switches its check on fails the
  guard; widening one otherwise means changing `tools/floor_guard.py` on `main`.
