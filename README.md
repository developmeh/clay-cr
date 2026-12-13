# clay-cr

Crystal bindings to [Clay](https://github.com/nicbarker/clay), a
renderer-agnostic 2D UI layout library in C.

Clay computes a layout and hands back a list of render commands:
rectangles, text, borders, images, clip regions. It does not draw. You
draw the commands with whatever you already have, so clay-cr adds layout
to a hand-drawn UI without adding a second renderer.

- Binds Clay **v0.14**, vendored at `ext/clay.h`. No other dependencies.
- Element nesting is Crystal blocks, closed in `ensure`.
- Render commands arrive as typed Crystal values, in z order.
- The specs need no display and no GPU.

## Installation

Add it to your `shard.yml`:

```yaml
dependencies:
  clay-cr:
    git: https://git.sr.ht/~ninjapanzer/clay-cr
    version: ~> 0.1.0
```

Then run `shards install`.

Clay is header-only, so the shard compiles it once on install: its
`postinstall` runs `make` in `ext/` and produces `ext/libclay.a`. You
need `make` and a C compiler on your PATH. If you install with
`--skip-postinstall`, run `make -C lib/clay-cr/ext` yourself.

A build that only requires clay-cr and calls nothing will link without
the archive, because Crystal emits a lib's link flags only when
something reaches into it. To check your setup, run a frame.

## Usage

```crystal
require "clay-cr"

ClayCR::Context.open(width: 800, height: 600) do |context|
  # Clay has no font engine. It asks you how big a run of text is.
  context.measure_text do |slice, config|
    LibClay::Dimensions.new(
      width: (slice.size * config.font_size * 0.5).to_f32,
      height: config.font_size.to_f32,
    )
  end

  commands = ClayCR::RenderCommands.new(context.layout do
    ClayCR.element(id: "Outer", padding: 16, child_gap: 8,
      background: ClayCR.color(32, 32, 40)) do
      ClayCR.element(id: "Box", width: 120, height: 40,
        background: ClayCR.color(220, 80, 60), corner_radius: 6)
      ClayCR.text("Hello, Clay", font_size: 20,
        color: ClayCR.color(255, 255, 255))
    end
  end)

  commands.each do |command|
    case command
    when ClayCR::RectangleCommand
      # draw a rectangle at command.x, command.y, command.width, command.height
    when ClayCR::TextCommand
      # draw command.text at command.font_size
    end
  end
end
```

`examples/hello_world.cr` is the same thing, runnable, and prints the
commands.

### Things to know

- **Text is borrowed, not copied.** Clay keeps a pointer to every string
  you give it until the frame ends. clay-cr holds those strings for the
  frame, so interpolated strings are safe.
- **The measure callback is on the hot path.** The slice it receives is
  a view over borrowed bytes and is only valid inside the callback.
  Measure from the bytes; do not build a `String` per call.
- **Clay's errors are data.** They collect on `context.errors` rather
  than raising. clay-cr raises only for misuse Clay cannot report: no
  live context, a freed context, or a frame started inside a frame.
- **One context is current at a time**, and Clay's state is
  process-global. Use it from one fiber.
- **Two spellings of an element.** The keyword form above covers id,
  layout and background. Border, clip, floating, image, aspect ratio and
  custom configs are passed as their `LibClay` structs, or you can build
  a whole `ClayCR.declaration` yourself.

## Compatibility

| | |
|---|---|
| Clay | v0.14, pinned in `ext/clay.pin` and verified against upstream. `main` has moved since and is not supported. |
| Crystal | >= 1.14.0. CI runs the suite on 1.14.0 and on the latest release. |
| Platforms | CI runs on Linux and macOS. Others are untested. |

The struct layout assertions in `spec/struct_layout_spec.cr` are
generated from the vendored header, so a Clay bump that moves a struct
fails the suite. Regenerate them with `tools/gen_layout_spec.sh` after
any bump; do not edit them by hand.

clay-cr is pre-1.0, and so is Clay. Expect breaking changes between
minor versions.

## Development

```sh
just             # list the tasks
just check       # build ext/libclay.a, run the suite and the examples
```

Without `just`: `make -C ext`, then `crystal spec`. shards does not build
the archive for the root project, only for dependencies.

With Nix, `nix develop` gives you Crystal, make, just and a compiler and
builds the archive on entry. `nix flake check` runs the suite.

`docs/maintaining.md` covers the two maintenance loops: following
upstream Clay (`just upstream-update`) and cutting a release
(`just release`).

## Examples

| | |
|---|---|
| `examples/hello_world.cr` | Two boxes and a line of text, printed as render commands. |
| `examples/pane_row.cr` | A four-pane editor window with a splitter, checked against the same layout computed by hand. |
| `examples/settings_form.cr` | A seven-row settings form, checked the same way, and where the agreement is fragile. |
| `examples/ergonomics_rejected.cr` | The three call-site spellings that were tried and dropped, with the measurement that dropped each. |

## Design notes

`docs/adr/0001-bind-clays-exported-functions-pinned-to-v0.14.md` is the
design record: which surface is bound and why, how nesting, callbacks,
text and the arena are handled, and what implementing it found wrong.

`clay-cr.burl` is the notebook the design was worked out in. It is a
single file that also reads as a ZIP archive, so `unzip clay-cr.burl`
gives the notes as markdown.

## Contributing

The repository lives at <https://git.sr.ht/~ninjapanzer/clay-cr>.

## License

MIT. See `LICENSE`. Clay itself is zlib-licensed; its notice is in
`ext/clay.h`.
