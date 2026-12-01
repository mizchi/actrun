# MoonBit Project Commands

# Default target (native for local CI execution)
target := "native"

# Default task: check and test
default: check test

# Format code
fmt:
    moon fmt

# Check formatting without rewriting files
fmt-check:
    moon fmt --check

# Type check
check:
    moon check --deny-warn --target {{target}}

# Run tests
test:
    moon test --target {{target}} $(find src -name moon.pkg -exec dirname {} \;)

# Update snapshot tests
test-update:
    moon test --update --target {{target}}

# Run main
run workflow:
    moon run src/cmd/actrun --target native -- {{workflow}}

# Run black-box CLI E2E scenarios
e2e:
    moon build src/cmd/actrun --target native
    moon run src/e2e/main --target native

# Update local snapshots (run compat workflows and save golden files)
snapshot-update:
    moon build src/cmd/actrun --target native
    bash scripts/snapshot_local.sh

# Verify snapshots match (re-run and compare with golden files)
snapshot-verify:
    moon build src/cmd/actrun --target native
    bash scripts/snapshot_verify.sh

# Update example snapshots (run examples locally and save golden files)
snapshot-examples-update:
    moon build src/cmd/actrun --target native
    bash scripts/snapshot_examples.sh

# Verify example snapshots match (re-run and compare with golden files)
snapshot-examples-verify:
    moon build src/cmd/actrun --target native
    bash scripts/snapshot_examples_verify.sh

# Update export snapshots (generate shell scripts from examples)
snapshot-export-update:
    moon build src/cmd/actrun --target native
    bash scripts/snapshot_export.sh

# Verify export snapshots match (re-export and compare with golden files)
snapshot-export-verify:
    moon build src/cmd/actrun --target native
    bash scripts/snapshot_export_verify.sh

# Download GHA example snapshots and compare with local golden files
gha-examples-download run_id:
    gh run download {{run_id}} -n example-snapshots -D _build/gha-examples/{{run_id}}

# Compare downloaded GHA snapshots with local golden files
gha-examples-compare dir:
    bash scripts/snapshot_examples_compare.sh {{dir}}

# Dispatch a GitHub-hosted compat workflow
gha-compat-dispatch workflow ref="main":
    gh workflow run {{workflow}} --ref {{ref}}

# Download artifacts from a GitHub Actions run
gha-compat-download run_id dest="_build/gha-compat/{{run_id}}":
    gh run download {{run_id}} --dir {{dest}}

# Compare downloaded GitHub-hosted artifacts with local emulator output
gha-compat-compare workflow downloaded_dir:
    moon build src/cmd/actrun --target native
    bash scripts/gha_compat_compare.sh {{workflow}} {{downloaded_dir}}

# Dispatch, wait, download, and compare in one shot
gha-compat-live workflow repo="mizchi/action_runner" ref="main":
    bash scripts/gha_compat_live.sh {{workflow}} {{repo}} {{ref}}

# Build the npm-ready JS CLI (dist/actrun.js) and library (lib/actrun.js)
build-js:
    moon build --release src/cmd/actrun --target js
    moon build --release src --target js
    node scripts/bundle-js.js

# Type check the JS target
check-js:
    moon check --deny-warn --target js

# Build sandbox library (JS target)
build-sandbox:
    moon build src/sandbox --target js

# Test sandbox library
test-sandbox:
    moon test src/sandbox

# Generate type definition files
info:
    moon info --target native

# Verify generated type definition files are up to date
info-check:
    moon info --target native
    git diff --exit-code -- ':(glob)**/*.generated.mbti'

# Clean build artifacts
clean:
    moon clean

# Pre-release check (local only)
release-check: fmt info check test e2e

# Pre-release check on the supported runtime target
release-check-all:
    just release-check

# CI checks for the default target on a clean worktree
ci: fmt-check info-check check test

# CI checks across the supported runtime target
ci-all:
    just ci
    just check-js
