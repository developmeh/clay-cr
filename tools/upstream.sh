#!/usr/bin/env bash
#
# upstream.sh — keep the vendored ext/clay.h in step with upstream Clay.
#
# The shard ships one file from upstream, `clay.h`, and ext/clay.pin says
# exactly which one: the ref it was taken at, the commit that ref named,
# and the file's sha256. Everything here reads or rewrites that pair.
#
# Run it through the justfile (`just --list`), or directly:
#
#     tools/upstream.sh status            # the pin, and upstream's newest tag
#     tools/upstream.sh tags              # upstream's release tags, oldest first
#     tools/upstream.sh latest            # upstream's newest release tag
#     tools/upstream.sh outdated          # exit 1 if upstream has a newer tag
#     tools/upstream.sh verify            # ext/clay.h is upstream's, byte for byte
#     tools/upstream.sh verify --offline  # ext/clay.h matches the pin's sha256
#     tools/upstream.sh fetch [REF]       # vendor clay.h at REF (default: newest tag)
#     tools/upstream.sh exports [FILE]    # exported C declarations in a header
#     tools/upstream.sh bound             # every bound function is still exported
#
# REF is a tag, a branch or a full commit id. Only tags are releases;
# vendoring a branch is for looking ahead, not for shipping.
#
# Environment:
#     CLAY_UPSTREAM_URL   fetch from here instead of the url in ext/clay.pin
#
# Needs git and a sha256 tool. Nothing else, and no network for
# `verify --offline`, `exports` and `bound`.

set -euo pipefail

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
pin_file="$repo_root/ext/clay.pin"
header="$repo_root/ext/clay.h"
binding="$repo_root/src/clay-cr/lib_clay.cr"

die() { echo "upstream.sh: $*" >&2; exit 1; }

# One scratch directory per run, removed on exit. Global on purpose: the
# trap runs after the function that made it has returned.
work=""
cleanup() { [ -z "$work" ] || rm -rf "$work"; }
trap cleanup EXIT
scratch() { [ -n "$work" ] || work=$(mktemp -d); }

[ -f "$pin_file" ] || die "missing $pin_file"

pin() { sed -n "s/^$1=//p" "$pin_file"; }

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | cut -d' ' -f1
    else
        die "need sha256sum or shasum on PATH"
    fi
}

upstream_url=${CLAY_UPSTREAM_URL:-$(pin url)}
[ -n "$upstream_url" ] || die "no url in $pin_file and CLAY_UPSTREAM_URL is not set"

# Release tags only: v0.14, v1.2.3. Anything else upstream tags is ignored,
# so a stray `nightly` can never look newer than a release.
cmd_tags() {
    git ls-remote --tags --refs "$upstream_url" \
        | sed 's|.*refs/tags/||' \
        | grep -E '^v[0-9]+(\.[0-9]+)*$' \
        | sort -t. -k1.2,1n -k2,2n -k3,3n
}

cmd_latest() {
    local latest
    latest=$(cmd_tags | tail -n 1)
    [ -n "$latest" ] || die "upstream at $upstream_url has no release tags"
    echo "$latest"
}

# fetch_ref REF DIR: a one-commit checkout of upstream at REF in DIR.
# `fetch` rather than `clone --branch` because it takes a commit id too.
fetch_ref() {
    local ref=$1 dir=$2
    git init -q "$dir"
    git -C "$dir" fetch -q --depth 1 "$upstream_url" "$ref" \
        || die "could not fetch '$ref' from $upstream_url"
    git -C "$dir" -c advice.detachedHead=false checkout -q FETCH_HEAD
    [ -f "$dir/clay.h" ] || die "upstream at '$ref' has no clay.h at its top level"
}

# The exported surface of a header: one normalised declaration per line,
# sorted by function name. This is what the binding is written against,
# so a diff of this between two headers is the list of things to look at.
cmd_exports() {
    local file=${1:-$header}
    [ -f "$file" ] || die "missing $file"
    grep -E '^CLAY_DLL_EXPORT .*\);[[:space:]]*$' "$file" \
        | sed -E 's/^CLAY_DLL_EXPORT +//; s/[[:space:]]+/ /g; s/ +$//' \
        | awk '{ if (match($0, /Clay_[A-Za-z0-9_]+\(/)) print substr($0, RSTART, RLENGTH - 1) "\t" $0 }' \
        | sort -t "$(printf '\t')" -k1,1
}

# Names the binding declares: `fun crystal_name = Clay_Name`.
bound_names() {
    sed -n -E 's/^ *fun +[a-z_0-9]+ *= *(Clay_[A-Za-z0-9_]+).*/\1/p' "$binding" | sort -u
}

cmd_bound() {
    local file=${1:-$header} missing=0 name
    local exported
    exported=$(cmd_exports "$file" | cut -f1)
    for name in $(bound_names); do
        if ! printf '%s\n' "$exported" | grep -qx "$name"; then
            echo "bound but not exported by $(basename "$file"): $name" >&2
            missing=1
        fi
    done
    [ "$missing" -eq 0 ] || die "src/clay-cr/lib_clay.cr binds functions this header does not export"
    echo "All $(bound_names | wc -l | tr -d ' ') bound functions are exported by $(basename "$file")."
}

cmd_verify() {
    local want got
    want=$(pin sha256)
    got=$(sha256_of "$header")
    [ "$want" = "$got" ] || die "ext/clay.h does not match ext/clay.pin
  pin says: $want
  file is:  $got
ext/clay.h was edited, or the pin was. Restore both with: just upstream-fetch $(pin ref)"
    if [ "${1:-}" = "--offline" ]; then
        echo "ext/clay.h matches the pin ($(pin ref), sha256 ${got:0:12})."
        return
    fi

    local commit
    scratch
    # By commit, not by ref: a tag can be moved upstream, a commit cannot.
    fetch_ref "$(pin commit)" "$work/clay"
    cmp -s "$work/clay/clay.h" "$header" \
        || die "ext/clay.h differs from upstream's clay.h at $(pin commit)"
    commit=$(git ls-remote "$upstream_url" "refs/tags/$(pin ref)^{}" "refs/tags/$(pin ref)" "refs/heads/$(pin ref)" \
        | awk 'NR==1 || /\^\{\}$/ { c=$1 } END { print c }')
    if [ -n "$commit" ] && [ "$commit" != "$(pin commit)" ]; then
        die "upstream's $(pin ref) now names $commit, and the pin says $(pin commit).
The vendored file still matches the pinned commit. Upstream moved the ref."
    fi
    echo "ext/clay.h is upstream's clay.h at $(pin ref) ($(pin commit)), byte for byte."
}

cmd_status() {
    local latest
    echo "pinned:  $(pin ref)  ($(pin commit))"
    echo "header:  $(wc -l < "$header" | tr -d ' ') lines, sha256 $(sha256_of "$header")"
    [ "$(sha256_of "$header")" = "$(pin sha256)" ] || echo "         DOES NOT MATCH THE PIN -- run: just upstream-verify"
    latest=$(cmd_latest)
    echo "newest:  $latest  (upstream $upstream_url)"
    if [ "$latest" = "$(pin ref)" ]; then
        echo "Up to date."
    else
        echo "Upstream has $latest. To take it: just upstream-update $latest"
    fi
}

cmd_outdated() {
    local latest
    latest=$(cmd_latest)
    if [ "$latest" = "$(pin ref)" ]; then
        echo "Up to date at $latest." >&2
        return 0
    fi
    echo "$latest"
    return 1
}

cmd_fetch() {
    local ref=${1:-} commit old_ref old_commit new_sha
    [ -n "$ref" ] || ref=$(cmd_latest)
    scratch

    fetch_ref "$ref" "$work/clay"
    commit=$(git -C "$work/clay" rev-parse 'HEAD^{commit}')
    old_ref=$(pin ref)
    old_commit=$(pin commit)

    cmd_exports "$header" > "$work/exports.old"
    cmd_exports "$work/clay/clay.h" > "$work/exports.new"
    cp "$header" "$work/clay.h.old"

    cp "$work/clay/clay.h" "$header"
    new_sha=$(sha256_of "$header")
    # Rewrite the four values and keep the comment block above them.
    {
        grep '^#' "$pin_file"
        echo "url=$(pin url)"
        echo "ref=$ref"
        echo "commit=$commit"
        echo "sha256=$new_sha"
    } > "$work/clay.pin"
    cp "$work/clay.pin" "$pin_file"

    echo "Vendored clay.h: $old_ref ($old_commit)"
    echo "             ->  $ref ($commit)"
    if cmp -s "$work/clay.h.old" "$header"; then
        echo "The header is unchanged."
        return
    fi

    echo
    echo "Header: $(wc -l < "$work/clay.h.old" | tr -d ' ') -> $(wc -l < "$header" | tr -d ' ') lines," \
         "$(diff "$work/clay.h.old" "$header" | grep -c '^[<>]' || true) lines differ."
    echo
    if cmp -s "$work/exports.old" "$work/exports.new"; then
        echo "Exported declarations: unchanged."
    else
        echo "Exported declarations that changed (- was, + is). The ones marked"
        echo "[bound] have a \`fun\` in src/clay-cr/lib_clay.cr to read against the new line:"
        echo
        bound_names > "$work/bound"
        # diff exits 1 when the files differ, which is the case being reported.
        { diff "$work/exports.old" "$work/exports.new" || true; } \
            | awk -F'\t' -v bound="$work/bound" '
                BEGIN { while ((getline name < bound) > 0) is_bound[name] = 1 }
                /^[<>] / {
                    sign = substr($1, 1, 1) == "<" ? "-" : "+"
                    name = substr($1, 3)
                    printf "  %s %s%s\n", sign, (name in is_bound ? "[bound] " : ""), $2
                }'
    fi
    echo
    # In a subshell: a missing function is this command's finding to report,
    # not a reason for the fetch itself to fail. `just upstream-check` fails on it.
    ( cmd_bound "$header" ) || true
    echo
    echo "Next: just upstream-check   (rebuild, regenerate the layout spec, run everything)"
}

case "${1:-}" in
    tags)     cmd_tags ;;
    latest)   cmd_latest ;;
    status)   cmd_status ;;
    outdated) cmd_outdated ;;
    verify)   shift; cmd_verify "$@" ;;
    fetch)    shift; cmd_fetch "$@" ;;
    exports)  shift; cmd_exports "$@" | cut -f2 ;;
    bound)    shift; cmd_bound "$@" ;;
    -h|--help|"") sed -n '2,30p' "${BASH_SOURCE[0]}" ;;
    *) die "unknown command: $1 (try --help)" ;;
esac
