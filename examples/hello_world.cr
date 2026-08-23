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
# What it is **not**: an example of the API this shard will ship. Config
# ergonomics are ADR-deferred (item 2's "deferred, deliberately"), so the
# call sites below are the raw declaration plus Clay's own macro
# transliterations. If this reads as clunky, that is accurate reporting
# rather than a gap -- there is now a real call site to judge the question
# against, which is exactly what the ADR said to wait for.

require "../src/clay_cr"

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
    ClayCR.element(ClayCR.declaration(
      id: ClayCR.id("Outer"),
      layout: ClayCR.layout(
        padding: ClayCR.padding(16),
        child_gap: 8,
        width: ClayCR::Sizing.fit,
        height: ClayCR::Sizing.fit,
      ),
      background_color: ClayCR.color(32, 32, 40),
    )) do
      # First inner box: a fixed 120x40 rectangle with rounded corners.
      ClayCR.element(ClayCR.declaration(
        id: ClayCR.id("BoxA"),
        layout: ClayCR.layout(
          width: ClayCR::Sizing.fixed(120),
          height: ClayCR::Sizing.fixed(40),
        ),
        background_color: ClayCR.color(220, 80, 60),
        corner_radius: ClayCR.corner_radius(6),
      )) { }

      # Second inner box, holding the one text node. It sizes to fit the
      # text, so its width is whatever the measure function above returned.
      ClayCR.element(ClayCR.declaration(
        id: ClayCR.id("BoxB"),
        layout: ClayCR.layout(padding: ClayCR.padding(8)),
        background_color: ClayCR.color(60, 90, 200),
      )) do
        ClayCR.text("Hello, Clay", ClayCR::Text.config(
          font_size: 20,
          color: ClayCR.color(255, 255, 255),
        ))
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
