#!/usr/bin/env bash
#
# gen_layout_spec.sh — regenerate spec/struct_layout_spec.cr from the C compiler.
#
# ADR-0001 item 7 requires the size and offset of every struct crossing the FFI
# boundary to be asserted against the C side. Writing those assertions by hand
# would relocate the transcription risk rather than remove it: a typo'd offset
# in the spec makes a real mismatch pass, silently, which is precisely the
# failure the item exists to catch. So this script compiles
# ext/layout_probe.c against the vendored ext/clay.h, reads the numbers the
# compiler reports, and writes the spec.
#
# After bumping the vendored Clay: re-run this, then read the diff. A changed
# offset is a real ABI change and wants a human looking at it.
#
# Usage:
#     tools/gen_layout_spec.sh              # write spec/struct_layout_spec.cr
#     tools/gen_layout_spec.sh --check      # regenerate and diff; non-zero if stale
#     tools/gen_layout_spec.sh -o -         # write to stdout
#
# Environment:
#     CC           C compiler to use (default: cc)
#     CLAY_COMMIT  upstream commit recorded in the header comment
#                  (default: the commit in ext/clay.pin)

set -euo pipefail

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cc_bin=${CC:-cc}
clay_commit=${CLAY_COMMIT:-$(sed -n 's/^commit=//p' "$repo_root/ext/clay.pin")}

probe_src="$repo_root/ext/layout_probe.c"
clay_header="$repo_root/ext/clay.h"
out_file="$repo_root/spec/struct_layout_spec.cr"
mode=write

while [ $# -gt 0 ]; do
    case "$1" in
        --check) mode=check; shift ;;
        -o) out_file="$2"; shift 2 ;;
        -h|--help) sed -n '2,26p' "${BASH_SOURCE[0]}"; exit 0 ;;
        *) echo "gen_layout_spec.sh: unknown argument: $1" >&2; exit 2 ;;
    esac
done

for f in "$probe_src" "$clay_header"; do
    [ -f "$f" ] || { echo "gen_layout_spec.sh: missing $f" >&2; exit 1; }
done
command -v "$cc_bin" >/dev/null 2>&1 || {
    echo "gen_layout_spec.sh: no C compiler ($cc_bin) on PATH." >&2
    echo "  Regenerating needs one; running the committed spec does not." >&2
    exit 1
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# -Wall -Wextra on purpose: a probe that warns is a probe whose numbers are
# not to be trusted.
"$cc_bin" -std=c99 -Wall -Wextra -Werror \
    -I "$repo_root/ext" -o "$work/layout_probe" "$probe_src"
"$work/layout_probe" > "$work/layout.tsv"

# -- Provenance, read out of the vendored header rather than assumed ---------
clay_version=$(sed -n '1s|^// VERSION: *||p' "$clay_header")
if command -v sha256sum >/dev/null 2>&1; then
    clay_sha=$(sha256sum "$clay_header" | cut -d' ' -f1)
else
    clay_sha=$(shasum -a 256 "$clay_header" | cut -d' ' -f1)
fi
clay_lines=$(wc -l < "$clay_header" | tr -d ' ')
n_enums=$(awk -F'\t' '$1=="ENUM"'   "$work/layout.tsv" | wc -l | tr -d ' ')
n_types=$(awk -F'\t' '$1=="STRUCT"||$1=="UNION"' "$work/layout.tsv" | wc -l | tr -d ' ')
n_fields=$(awk -F'\t' '$1=="FIELD"' "$work/layout.tsv" | wc -l | tr -d ' ')
min_mem=$(awk -F'\t' '$1=="META"&&$2=="clay_min_memory_size"{print $3}' "$work/layout.tsv")

awk -F'\t' \
    -v clay_version="$clay_version" -v clay_sha="$clay_sha" \
    -v clay_lines="$clay_lines" -v clay_commit="$clay_commit" \
    -v n_enums="$n_enums" -v n_types="$n_types" -v n_fields="$n_fields" \
    -v min_mem="$min_mem" '
# Clay_Foo -> Foo, Clay__SizingType -> SizingType. The contract fixes this:
# drop the Clay_ prefix, keep the rest verbatim.
function crystal_type(s) { sub(/^Clay_+/, "", s); return s }

# backgroundColor -> background_color. Every field in Clay public structs is
# lowerCamelCase with no acronym runs, so the naive rule is the whole rule.
function snake(s,   i, c, out) {
    out = ""
    for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c ~ /[A-Z]/) { if (i > 1) out = out "_"; out = out tolower(c) }
        else out = out c
    }
    return out
}

# The mechanical rule above is the rule, and this is every place the Crystal
# side could not follow it. Keeping the exceptions in one visible table is the
# point: each entry is a hand-made decision on the other side of the boundary,
# and a reviewer should be able to count them.
#
#   Clay_SizingAxis.type -> sizing_type   `type` reads as Crystal keyword-ish
#                                         inside `lib`; src/clay-cr/lib_clay.cr
#                                         spells it sizing_type.
#
# A name here that no longer exists on either side shows up as a compile error
# in the generated spec, not as a silent skip.
BEGIN {
    rename["Clay_SizingAxis.type"] = "sizing_type"

    # Fields whose *size* cannot be asserted through `sizeof(typeof(...))`,
    # because the Crystal value representation of the type differs from what the
    # field occupies inside a `lib struct`. A C function pointer surfaces as a
    # Crystal `Proc`, and `sizeof(Proc)` is 16 -- code pointer plus closure
    # data -- while the struct field is 8. The field is still pinned: the
    # struct is 16 bytes and the next field sits at 8.
    skip_size["Clay_ErrorHandler.errorHandlerFunction"] = 1
}

function close_block() {
    if (open_type == "") return
    if (field_count > 0) {
        printf "\n    it \"matches %s field offsets\" do\n", open_c
        # One comment line, not one per assertion: `crystal tool format` aligns
        # trailing comments into columns, so trailing comments would make this
        # file differ depending on whether the generator ran with Crystal on
        # PATH — and --check would then fail for the wrong reason.
        if (renamed) printf "      # C names, in order: %s\n", c_names
        printf "%s", field_body
        printf "    end\n"
    }
    if (size_count > 0) {
        printf "\n    it \"matches %s field sizes\" do\n", open_c
        # Offsets and a total size cannot see a widened *final* field: tail
        # padding absorbs it. Clay_LayoutConfig ends in a one-byte packed enum
        # followed by three bytes of padding, so transcribing that enum as
        # the Crystal default Int32 leaves every offset and the struct size
        # unchanged -- and quietly changes nothing about this struct while
        # changing what the field means. Field sizes are what close that.
        printf "%s", size_body
        printf "    end\n"
    }
    printf "  end\n"
    open_type = ""; field_body = ""; field_count = 0
    size_body = ""; size_count = 0
    c_names = ""; renamed = 0
}

BEGIN {
    print "# ---------------------------------------------------------------------------"
    print "# GENERATED FILE — DO NOT EDIT. Your edits will be overwritten."
    print "#"
    print "# Generated by:  tools/gen_layout_spec.sh"
    print "# Measured from: ext/layout_probe.c compiled against the vendored ext/clay.h"
    printf "# Clay version:  %s  (upstream commit %s)\n", clay_version, clay_commit
    printf "# Header:        %s lines, sha256 %s\n", clay_lines, clay_sha
    printf "# Covers:        %s enums, %s structs/unions, %s fields\n", n_enums, n_types, n_fields
    print "#"
    print "# Why this file is generated and not written by hand:"
    print "#"
    print "#   ADR-0001 item 7 asserts struct layout against the C side because the"
    print "#   alternative is a binding/library mismatch that presents as struct-layout"
    print "#   corruption at runtime, not as a build error."
    print "#   Transcribing offsets into a spec by hand would move that risk rather than"
    print "#   remove it: a typo here makes a genuine mismatch pass. Every number below"
    print "#   came out of the C compiler."
    print "#"
    print "# To regenerate after bumping the vendored Clay:"
    print "#"
    print "#     tools/gen_layout_spec.sh"
    print "#"
    print "#   then read the diff. A changed offset is a real ABI change."
    print "#   Regenerating needs a C compiler; running this spec does not."
    print "# ---------------------------------------------------------------------------"
    print ""
    print "require \"./spec_helper\""
    print ""
    print "describe \"C struct layout\" do"
    open_type = ""; field_body = ""; field_count = 0
}

$1 == "ENUM" {
    close_block()
    if (!enum_open) {
        print "  # Every enum Clay exposes is CLAY_PACKED_ENUM — enum __attribute__((__packed__))"
        print "  # — so all of them are exactly one byte. A Crystal enum inside `lib` defaults to"
        print "  # Int32, and without an explicit `: UInt8` base every struct containing one"
        print "  # silently grows. These are the cheapest assertions here, and they fail first."
        print "  describe \"packed enums\" do"
        enum_open = 1
    } else {
        print ""
    }
    ct = crystal_type($2)
    printf "    it \"sizes LibClay::%s like %s\" do\n", ct, $2
    printf "      sizeof(LibClay::%s).should eq(%s)\n", ct, $3
    printf "      alignof(LibClay::%s).should eq(%s)\n", ct, $4
    printf "    end\n"
    next
}

$1 == "STRUCT" || $1 == "UNION" {
    close_block()
    if (enum_open) { print "  end"; enum_open = 0 }
    open_type = crystal_type($2)
    open_c = $2
    printf "\n  describe \"LibClay::%s\" do\n", open_type
    printf "    it \"matches %s size and alignment\" do\n", open_c
    printf "      sizeof(LibClay::%s).should eq(%s)\n", open_type, $3
    printf "      alignof(LibClay::%s).should eq(%s)\n", open_type, $4
    printf "    end\n"
    next
}

$1 == "FIELD" {
    if (open_type == "") next
    cf = snake($3)
    if (($2 "." $3) in rename) cf = rename[$2 "." $3]
    if (cf != $3) renamed = 1
    c_names = c_names (field_count ? ", " : "") $3
    field_body = field_body sprintf("      offsetof(LibClay::%s, @%s).should eq(%s)\n", \
                                    open_type, cf, $4)
    field_count++
    if (!(($2 "." $3) in skip_size)) {
        size_body = size_body sprintf("      sizeof(typeof(LibClay::%s.new.%s)).should eq(%s)\n", \
                                      open_type, cf, $5)
        size_count++
    }
    next
}

END {
    close_block()
    print ""
    print "  # Not a layout assertion, but the assertion that makes the layout ones mean"
    print "  # something: it proves the Clay that Crystal links is the Clay the probe"
    print "  # measured. Asserting offsets against a different build proves nothing."
    print "  describe \"the linked Clay\" do"
    print "    it \"is the same build the layout numbers came from\" do"
    printf "      LibClay.min_memory_size.should eq(%s)\n", min_mem
    print "    end"
    print "  end"
    print "end"
}
' "$work/layout.tsv" > "$work/struct_layout_spec.cr"

# Format if Crystal happens to be reachable; the generator must not require it.
if command -v crystal >/dev/null 2>&1; then
    crystal tool format "$work/struct_layout_spec.cr" >/dev/null 2>&1 || true
fi

if [ "$out_file" = "-" ]; then
    cat "$work/struct_layout_spec.cr"
    exit 0
fi

if [ "$mode" = check ]; then
    if diff -u "$out_file" "$work/struct_layout_spec.cr"; then
        echo "gen_layout_spec.sh: $out_file is up to date."
        exit 0
    fi
    echo "gen_layout_spec.sh: $out_file is stale; re-run tools/gen_layout_spec.sh." >&2
    exit 1
fi

mkdir -p "$(dirname "$out_file")"
cp "$work/struct_layout_spec.cr" "$out_file"
echo "gen_layout_spec.sh: wrote $out_file"
echo "  Clay $clay_version, $n_enums enums, $n_types structs/unions, $n_fields fields."
