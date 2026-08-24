require "spec"

# The FFI surface, and deliberately only that.
#
# ADR-0001 item 7's assertions are about the boundary itself: sizes and
# offsets of the structs Crystal and C share. Pulling in the ergonomic layer
# would make a spec about struct layout able to fail for reasons that have
# nothing to do with struct layout.
#
# This also means the suite stays display-free and GPU-free (a decision driver
# in ADR-0001) without having to try: layout is arithmetic, and this file
# reaches nothing that draws.
#
# `src/clay_cr/lib_clay.cr` carries `@[Link(ldflags: ...)]` pointing at
# `ext/libclay.a`, so `crystal spec` needs that built first:
#
#     make -C ext
#
# The Nix devShell's shellHook does it on entry. `shards install` will not:
# postinstall runs for dependencies, never for the root project.
require "../src/clay-cr/lib_clay"
