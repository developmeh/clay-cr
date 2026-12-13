# clay-cr -- Crystal bindings to Clay (github.com/nicbarker/clay).
#
# Clay is vendored at `ext/clay.h`, pinned to an upstream release tag.
# `ext/clay.pin` says which one, and `docs/maintaining.md` says how it
# moves. See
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
  # Read from shard.yml when the program compiles, so the constant and the
  # shard cannot disagree and a release changes one file.
  VERSION = {{ read_file("#{__DIR__}/../shard.yml").lines.select(&.starts_with?("version:")).first.split(":")[1].strip }}

  # The upstream Clay this shard vendors: the ref `ext/clay.h` was taken
  # at and the commit that ref named. Both are read from `ext/clay.pin`
  # when the program compiles; `just upstream-fetch` is the only thing
  # that writes that file, and `spec/upstream_pin_spec.cr` fails if the
  # header is not the one it describes.
  #
  # `spec/struct_layout_spec.cr` is generated from this exact header, so
  # a bump that changes a struct fails the suite instead of corrupting a
  # layout at runtime.
  {% begin %}
    {% pin = {} of StringLiteral => StringLiteral %}
    {% for line in read_file("#{__DIR__}/../ext/clay.pin").lines %}
      {% unless line.starts_with?("#") || line.strip.empty? %}
        {% pin[line.split("=")[0]] = line.split("=")[1].strip %}
      {% end %}
    {% end %}
    CLAY_VERSION = {{ pin["ref"] }}
    CLAY_COMMIT  = {{ pin["commit"] }}
    CLAY_SHA256  = {{ pin["sha256"] }}
  {% end %}
end
