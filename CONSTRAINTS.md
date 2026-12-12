# Constraints

The checks that can fail a change here. Settings and limits live in the files named.

## Running the checks
| Command | What it does |
| --- | --- |
| `make hooks` | Uses `.githooks/` for this clone. Run once. |
| `make format` | Formats the changed files |
| `make fix` | Formatters and safe auto-fixes on the changed files |
| `make check-fast` | Quick checks on the changed files |
| `make check` | `check-fast`, then the tests of the changed files |
| `make check-full` | What CI runs, on a Mac, plus a secrets scan |
| `make codegen` | Regenerates the app's generated Dart code when stale |

`tools/check.py` is behind these. Its `ENABLED` list names the checks switched on.

## Floor
`tools/floor_guard.py` stops the cheap ways to a green build. Its docstring has
the full rules.
- A new suppression or skipped test needs a reason of five words or more.
- Commented-out Python or Dart code fails.
- A dependency change needs a `Dependency:` line in the commit message.
- Exemptions and baselines only shrink, except in the change that switches their
  check on.

## Enforced
- Server tests, including the large-archive and macOS-only ones
- App tests, the timing test and the macOS build
- Tests, lint, format and types for `tools/`
- Lock files match
- No secrets (gitleaks)
- Formatting of the server and app code
- Lint, and size and complexity limits, for the server, the tools and the app; what already exceeds a limit is in `tools/shape_baseline.json`
- Types for the server: none in `app/` or `scripts/`; the errors left in `tests/` are held by `tools/pyright_baseline.json`
- Coverage of changed lines: at least 80% of the lines a change adds are run by the server or app tests, and every changed file in the app's `lib/` is loaded by a test
- The floor guard

## Changing the bar
A change to a bar file (listed in `tools/floor_guard.py`; this file is one), a
removed test, or a test with fewer assertions is flagged for maintainer review.
