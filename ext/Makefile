# Builds `libclay.a` from the one translation unit in `clay.c`.
#
# Invoked three ways and all three have to agree on where the archive
# lands, because the Crystal side names it by absolute path rather than
# resolving it through `-l`/`-L`:
#
#     src/clay_cr/lib_clay.cr:  @[Link(ldflags: "#{__DIR__}/../../ext/libclay.a")]
#
# `__DIR__` is `<shard>/src/clay_cr`, so `../../ext/libclay.a` is this
# directory whether the shard is the root project or vendored under some
# consumer's `lib/clay-cr/`. That is the same trick cr-cmark-gfm uses and
# it is the reason this Makefile must not "helpfully" install elsewhere.
#
# The three callers:
#   - `shards install`, via `scripts: postinstall:` in shard.yml
#   - a developer, by hand, in the devshell
#   - the flake's `checks.spec`, before `crystal spec`
#
# CC and AR are `?=` so nix's stdenv wrappers win when it is nix calling.
CC ?= cc
AR ?= ar

# -std=c99 because that is what upstream targets and what this was
# verified against; Clay declares zero dependencies beyond libc and needs
# no -I, no pkg-config and no link libraries of its own.
#
# **-fPIC is not optional.** Crystal emits a PIE by default on Linux, and
# a non-PIC archive linked into one fails at link time with
# `relocation R_X86_64_32S against ... can not be used when making a PIE
# object` -- a message that reads like a toolchain fault and is really
# just this flag missing.
#
# -Wall -Wextra earn their place by being quiet: the pinned v0.14 clay.h
# compiles to zero warnings here, so any warning that appears is
# something *we* introduced, not upstream noise to learn to ignore.
CFLAGS ?= -std=c99 -O2 -fPIC -Wall -Wextra

LIB := libclay.a

.PHONY: all clean
all: $(LIB)

$(LIB): clay.o
	$(AR) rcs $@ $^

clay.o: clay.c clay.h
	$(CC) $(CFLAGS) -c clay.c -o $@

# `ext/layout_probe.c` belongs to the struct-layout oracle (ADR-0001 item
# 7) and may not exist in a given checkout, so this rule is guarded by a
# wildcard rather than named as a prerequisite of `all` -- `make` here
# must succeed on a tree that has only clay.c. Run it as `make probe`.
#
# It links the archive rather than recompiling clay.c, so the offsets it
# prints come from the same object the Crystal side links. A probe built
# with different flags would be measuring a different struct.
PROBE_SRC := $(wildcard layout_probe.c)
.PHONY: probe
ifeq ($(PROBE_SRC),)
probe:
	@echo "ext/layout_probe.c not present; nothing to build" >&2
else
probe: layout_probe
layout_probe: layout_probe.c $(LIB)
	$(CC) $(CFLAGS) layout_probe.c $(LIB) -o $@
endif

clean:
	rm -f clay.o $(LIB) layout_probe
