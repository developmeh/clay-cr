# The spike ADR-0001 was written to be checked against.
#
# Its whole job is the (A)-priority todo in `clay-cr.burl`: *init an arena,
# nest two boxes with one text node, print the render commands -- before any
# ergonomics*. It is deliberately small enough to throw away, and it is the
# thing that turns the ADR from a plausible design into a checked one.
#
# Run it:
#
#     nix develop -c crystal run examples/hello_world.cr
#
# **Rewritten 2026-08-23 (burl #212).** This file used to carry a warning
# that it was not an example of the API this shard would ship, because
# config ergonomics were ADR-deferred and the call sites below were the raw
# declaration plus Clay's macro transliterations. They were, and it did read
# as clunky. The ADR's deferral is now decided -- see its 2026-08-23
# amendment -- and these are the shipping call sites.
#
# The transliteration is still there, still correct, and still what this
# sits on: `ClayCR.element(ClayCR.declaration(...))` is one overload away
# and `examples/burl_pane_row.cr` quotes the before-and-after side by side.

require "../src/clay-cr"

# Clay does not draw, so there is no window here and nothing to open. That
# is the property that makes it worth binding: layout is pure computation,
# which is also why this runs with no GPU and no display.
ClayCR::Context.open(width: 800, height: 600) do |context|
  # Clay has no font engine either. Text measurement crosses back into
  # Crystal, and Clay calls this during layout, per measured word.
  #
  # `slice` is a view over **borrowed** bytes that are not null-terminated
  # (ADR item 5). Measuring off `slice.size` allocates nothing; calling
  # `slice.to_s` here would allocate a Crystal String per measurement on
  # Clay's hot path, which is the thing item 5 exists to prevent.
  context.measure_text do |slice, config|
    LibClay::Dimensions.new(
      width: (slice.size * config.font_size * 0.5).to_f32,
      height: config.font_size.to_f32,
    )
  end

  # `Context#layout` returns the raw `Clay_RenderCommandArray`; wrapping it
  # is what turns the union into the safe variant. That the wrap is manual
  # here is an integration seam, not a design decision -- see this file's
  # closing note.
  commands = ClayCR::RenderCommands.new(context.layout do
    # Outer box: 16px padding all round, 8px between children, laid out
    # left to right, sized to fit its contents.
    ClayCR.element(
      id: "Outer",
      padding: 16,
      child_gap: 8,
      width: ClayCR.fit,
      height: ClayCR.fit,
      background: ClayCR.color(32, 32, 40),
    ) do
      # First inner box: a fixed 120x40 rectangle with rounded corners.
      # A leaf, so no block at all -- the empty `{ }` this used to end with
      # was the transliteration's, not Clay's.
      ClayCR.element(
        id: "BoxA",
        width: 120,
        height: 40,
        background: ClayCR.color(220, 80, 60),
        corner_radius: 6,
      )

      # Second inner box, holding the one text node. It sizes to fit the
      # text, so its width is whatever the measure function above returned.
      ClayCR.element(
        id: "BoxB",
        padding: 8,
        background: ClayCR.color(60, 90, 200),
      ) do
        ClayCR.text("Hello, Clay", font_size: 20, color: ClayCR.color(255, 255, 255))
      end
    end
  end)

  # `commands` is already sorted by z-order and correct drawn in naive
  # order, so a renderer is a loop over this with no batching (ADR item 8).
  #
  # Each command arrives as a Crystal variant that has already switched on
  # `commandType`. A renderer cannot read the wrong union arm, because a
  # `TextCommand` has no rectangle accessors to read.
  puts "#{commands.size} render commands"
  puts

  commands.each_with_index do |command, index|
    box = "(%.0f, %.0f) %.0fx%.0f" % [command.x, command.y, command.width, command.height]
    detail =
      case command
      in ClayCR::RectangleCommand
        rgba = command.background_color
        "rect      rgba(%.0f, %.0f, %.0f, %.0f)" % [rgba.r, rgba.g, rgba.b, rgba.a]
      in ClayCR::TextCommand
        "text      #{command.text.inspect} @ #{command.font_size}px"
      in ClayCR::BorderCommand
        "border"
      in ClayCR::ImageCommand
        "image"
      in ClayCR::CustomCommand
        "custom"
      in ClayCR::ClipStartCommand
        "clip start"
      in ClayCR::ClipEndCommand
        "clip end"
      in ClayCR::NoneCommand
        "none"
      end

    puts "  #{index}  #{detail.ljust(42)}#{box}"
  end

  puts
  puts commands.z_ordered? ? "z-ordered: yes (draw in index order)" : "z-ordered: NO"
  puts context.errors? ? "errors: #{context.errors}" : "errors: none"
end
