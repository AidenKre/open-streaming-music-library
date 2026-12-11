# OSML checks.
#
#   make format       rewrite changed files: formatters only
#   make fix          rewrite changed files: formatters and safe auto-fixes
#   make check-fast   changed files: format, lint, types, floor guard        seconds
#   make check        check-fast, then the tests of the changed code
#   make check-full   the checks CI runs, on this Mac, plus a secrets scan. CI alone
#                     builds the app, runs the timing test and the per-file Flutter
#                     reference (reference.yml). A check not switched on yet in
#                     tools/check.py is skipped with a note.
#   make codegen      regenerate the Flutter app's generated code
#   make hooks        use .githooks for this clone and its worktrees
#
# BASE=<ref> sets what "changed" is compared with, WORKERS=<n> the test workers
# (default 2).
# Written for GNU make 3.81, the version macOS ships.

.DEFAULT_GOAL := check-fast
# make -j would run the full-* targets side by side
.NOTPARALLEL:

BASE       ?= origin/main
WORKERS    ?= 2
# A full-* line runs only once check.py lists its check as switched on.
ON         := python3 tools/check.py enabled
# --locked fails when uv.lock no longer matches pyproject.toml, as CI's sync does.
BACK       := cd backend && uv run --locked
FRONT      := cd frontend &&

.PHONY: format fix check-fast check check-full full-tools full-backend full-frontend \
	full-shape full-secrets codegen hooks

format:
	python3 tools/check.py fix --base $(BASE) --format-only

fix:
	python3 tools/check.py fix --base $(BASE)

check-fast:
	python3 tools/check.py fast --base $(BASE)

check: check-fast
	python3 tools/check.py tests --base $(BASE) --workers $(WORKERS)

check-full: full-tools full-backend full-frontend full-shape full-secrets

# CI's Tools step: under Python 3.9, the Mac's system python3, with the server's
# pinned ruff and pyright and the settings files in tools/.
full-tools:
	uv run --no-project --python 3.9 --with 'pytest<9' python -m pytest tools/tests -p no:cacheprovider
	uv run --project backend --locked ruff check tools
	uv run --project backend --locked ruff format --check tools
	uv run --project backend --locked pyright -p tools/pyrightconfig.json

full-backend:
	if $(ON) floor-guard; then python3 tools/floor_guard.py --base $(BASE); fi
	if $(ON) format; then $(BACK) ruff format --check .; fi
	if $(ON) lint; then $(BACK) ruff check .; fi
	if $(ON) types; then $(BACK) python ../tools/pyright_baseline.py; fi
	cd backend && OSML_LARGE_ARCHIVE=1 uv run --locked pytest -n $(WORKERS) -rs --cov=app --cov-report=xml:coverage.xml
	if $(ON) coverage; then $(BACK) diff-cover coverage.xml --compare-branch=$(BASE) --fail-under=80; fi

# coverage-imports writes a test that imports every library in lib/, so a file no
# test loads is reported at 0% instead of being left out of lcov.info.
# coverage-assert fails when a changed lib/ file has no record in lcov.info.
full-frontend:
	$(FRONT) flutter pub get --enforce-lockfile
	if $(ON) format; then $(FRONT) dart format --output=none --set-exit-if-changed $$(git ls-files '*.dart'); fi
	python3 tools/check.py codegen
	if $(ON) lint; then $(FRONT) flutter analyze --fatal-infos; fi
	$(FRONT) dart run tool/gen_test_shards.dart --shards $(WORKERS)
	python3 tools/check.py coverage-imports
	$(FRONT) flutter test --coverage --concurrency=$(WORKERS) --timeout 15s test_shards/shard_*.dart test_shards/coverage_imports_test.dart
	$(FRONT) if [ -s test_shards/excluded.txt ]; then flutter test --timeout 15s $$(cat test_shards/excluded.txt); fi
	if $(ON) coverage; then python3 tools/check.py coverage-assert --base $(BASE); fi
	if $(ON) coverage; then uv run --project backend --locked diff-cover frontend/coverage/lcov.info --compare-branch=$(BASE) --fail-under=80; fi

# The size and complexity limits, against tools/shape_baseline.json; the app's
# packages come from full-frontend.
full-shape:
	if $(ON) shape; then uv run --project backend --locked python tools/shape_check.py --base $(BASE); fi

# Each commit of this branch, then each first-parent change, which shows what a merge
# commit added. gitleaks reports no leaks for a range it cannot read, so a base this
# clone does not have stops the scan instead.
full-secrets:
	git rev-parse --verify -q "$(BASE)^{commit}" >/dev/null || { echo "unknown base $(BASE); git fetch it first"; exit 2; }
	v=$$(gitleaks version 2>/dev/null | sed 's/^v//'); printf '%s\n' "$$v" | \
	  awk -F. '{exit !($$1+0>8 || ($$1+0==8 && $$2+0>=25))}' || \
	  { echo "gitleaks $${v:-?} is missing or older than 8.25; brew upgrade gitleaks"; exit 1; }
	gitleaks git --redact --no-banner --ignore-gitleaks-allow --log-opts="$(BASE)..HEAD"
	gitleaks git --redact --no-banner --ignore-gitleaks-allow --log-opts="-m --first-parent $(BASE)..HEAD"

codegen:
	python3 tools/check.py codegen

# blame.ignoreRevsFile only once the file exists: git blame fails on a missing one.
# Run `make hooks` again after .git-blame-ignore-revs lands.
hooks:
	git config core.hooksPath .githooks
	if [ -f .git-blame-ignore-revs ]; then git config blame.ignoreRevsFile .git-blame-ignore-revs; fi
