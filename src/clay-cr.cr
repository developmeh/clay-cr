# clay-cr -- Crystal bindings to Clay (github.com/nicbarker/clay).
#
# Clay is vendored at `ext/clay.h`, pinned to tag **v0.14**
# (b25a31c1a152915cd7dd6796e6592273e5a10aac). See
# `docs/adr/0001-bind-clays-exported-functions-pinned-to-v0.14.md` for
# why the pin is a tag and not `main`, and for what the binding is and
# is not allowed to assume about the surface underneath it.
#
# Three layers, each usable without the one above it:
#
#   - `LibClay` (`lib_clay.cr`): the raw FFI surface, one `fun` per
#     exported Clay function.
#   - `ClayCR::Context`, `ClayCR.element`, `ClayCR.text` and the typed
#     `ClayCR::RenderCommands` (`context.cr`, `element.cr`, `text.cr`,
#     `render_command.cr`): arena ownership, block-scoped nesting that
#     closes in `ensure`, and render commands as Crystal structs.
#   - The keyword-argument overloads in `sugar.cr`.

require "./clay-cr/lib_clay"
require "./clay-cr/arena"
require "./clay-cr/context"
require "./clay-cr/text"
require "./clay-cr/element"
require "./clay-cr/sugar"
require "./clay-cr/render_command"

module ClayCR
  VERSION = "0.1.0"

  # The Clay release this binding was transcribed against. Asserted
  # rather than remembered: `spec/struct_layout_spec.cr` is generated
  # from this exact header, so a version bump that changes a struct
  # fails the suite instead of corrupting a layout at runtime.
  CLAY_VERSION = "v0.14"
  CLAY_COMMIT  = "b25a31c1a152915cd7dd6796e6592273e5a10aac"
end
