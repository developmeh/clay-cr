# Maintenance tasks for clay-cr. `just` lists them, and
# docs/maintaining.md walks through the two loops they make up:
# following upstream Clay, and cutting a release.
#
# Nothing here is needed to use the shard. A consumer runs
# `shards install`, which builds ext/libclay.a through `postinstall`.

set shell := ["bash", "-euo", "pipefail", "-c"]

# List the tasks
default:
    @just --list --unsorted

# --- Build and test --------------------------------------------------------

# Build ext/libclay.a from the vendored ext/clay.h
build:
    make -C ext

# Remove the built archive and objects
clean:
    make -C ext clean

# Run the spec suite
spec: build
    crystal spec --no-color

# Compile and run every example
examples: build
    for example in examples/*.cr; do echo "== $example"; crystal run "$example" > /dev/null; done

# Fail if ext/clay.h is not the file ext/clay.pin describes (offline)
pin-check:
    tools/upstream.sh verify --offline

# Fail if the binding declares a function the vendored header does not export
bound-check:
    tools/upstream.sh bound

# Regenerate spec/struct_layout_spec.cr from the C compiler
layout:
    tools/gen_layout_spec.sh

# Fail if spec/struct_layout_spec.cr is stale
layout-check:
    tools/gen_layout_spec.sh --check

# Fail if any Crystal file is not formatted
fmt-check:
    crystal tool format --check

# Everything CI runs on every push. Needs no network
check: build pin-check bound-check layout-check spec examples

# --- Following upstream Clay -----------------------------------------------

# Show the pinned Clay and upstream's newest release tag
upstream-status:
    tools/upstream.sh status

# List upstream's release tags, oldest first
upstream-tags:
    tools/upstream.sh tags

# Exit 1 and print the tag if upstream has a release newer than the pin
upstream-outdated:
    tools/upstream.sh outdated

# Compare ext/clay.h with upstream at the pinned commit, byte for byte
upstream-verify:
    tools/upstream.sh verify

# Vendor clay.h at REF (default: upstream's newest tag) and rewrite the pin
upstream-fetch ref="":
    tools/upstream.sh fetch {{ref}}

# After a fetch: rebuild, regenerate the layout spec, run every check
upstream-check: clean build bound-check layout spec examples
    @echo
    @git status --short
    @echo "All checks pass against Clay $(sed -n 's/^ref=//p' ext/clay.pin). Before committing, read:"
    @echo "  git diff spec/struct_layout_spec.cr   # every changed offset is a real ABI change"
    @echo "Then commit ext/clay.h, ext/clay.pin and spec/struct_layout_spec.cr together."

# Fetch REF (default: newest tag), then run upstream-check
upstream-update ref="": (upstream-fetch ref) upstream-check

# --- Releasing -------------------------------------------------------------

# Write VERSION into shard.yml and the changelog heading, and commit
release-prepare version:
    tools/release.sh prepare {{version}}

# Run every release precondition for VERSION. Changes nothing
release-check version:
    tools/release.sh check {{version}}

# Check, tag vVERSION, and push the branch and the tag to every remote
release version:
    tools/release.sh release {{version}}
