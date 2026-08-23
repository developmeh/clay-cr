# End-to-end proof for ADR-0001 item 8: the render-command variant.
#
# ## Why this drives Clay for real instead of type-checking a struct
#
# The failure this layer exists to prevent is *reading the wrong union
# arm*, and a wrong arm does not throw. It returns four `Float32`s that
# happen to be the low half of a pointer, or an `Int32` length read as a
# colour channel. A spec that hand-builds a `LibClay::RenderCommand`,
# hands it to `RenderCommand.from` and checks the result would pass just
# as happily with the arms wired to each other, because it would be
# asserting against the same wrong assumption twice.
#
# So this file builds a real frame: a real arena, a real
# `Clay_Initialize`, a real measure callback, a real element tree, a real
# `Clay_EndLayout` — and then asserts that the colours, strings, widths
# and geometry that come back out are byte-for-byte the ones that went
# in. A swapped arm, a shifted offset or a mis-sized packed enum all show
# up here as a number that is not the number, which is the property that
# makes these assertions worth more than a type-level test.
#
# Every expected value below was **predicted from `ext/clay.h` before it
# was run**, and where the prediction was wrong the reason is recorded
# next to the assertion rather than the number being quietly corrected —
# a spec whose numbers were copied out of the program's own output only
# asserts that the program is deterministic.
#
# ## This spec does not use the ergonomic element/context layer
#
# It reaches `LibClay` directly. Partly that is file ownership, but it is
# also the right call for this file: driving Clay by hand means a failure
# here is a failure in `render_command.cr`, not in whatever the layer
# above happens to be doing that day.
#
# ## The suite stays display-free and GPU-free
#
# Layout is arithmetic. Nothing below opens a window; the "renderer" is
# a measure function that returns `length * 10` by `20`.

require "./spec_helper"
require "../src/clay_cr/render_command"

# The one frame every example reads.
#
# Clay is a process-global singleton (`Clay_Initialize` installs a
# context and `Clay_BeginLayout`/`Clay_EndLayout` operate on it), so the
# frame is built exactly once, at require time, rather than per example.
# That also keeps the 6 MB arena to one allocation.
module RenderCommandSpecFrame
  # ADR-0001 item 6: the arena is `LibC.malloc`, never Crystal `Bytes`,
  # because the GC cannot see across the boundary and a collected arena
  # presents as garbled layout rather than as a crash. It is never freed
  # — the process is the lifetime, and freeing it while any example still
  # holds a `RenderCommands` view would be exactly the use-after-free
  # this binding is careful about elsewhere.
  @@arena_memory : Pointer(Void) = Pointer(Void).null

  # The text handed to `Clay__OpenTextElement`, in memory this spec owns
  # so that it can be *deliberately destroyed* afterwards. See
  # `.scribble_over_source_text!` — that is the lifetime proof.
  TEXT = "HelloClay"
  @@text_buffer : Pointer(UInt8) = Pointer(UInt8).null

  # Frame 1's commands, copied into owned Crystal values *before* the
  # source text is destroyed. Every value assertion reads this.
  @@snapshot = [] of ClayCR::AnyRenderCommand

  # A live view over the same `Clay_RenderCommandArray`. Used only for
  # the array-level behaviour (size, bounds, ordering); its text bytes
  # are gone by the time examples run, on purpose.
  @@commands : ClayCR::RenderCommands? = nil

  # Crystal strings whose pointers Clay retains (element id strings, via
  # `Clay_ElementId.string_id`). Held so the GC cannot collect them out
  # from under the C side mid-frame.
  KEEPALIVE = [] of String

  # Deterministic, allocation-free, and deliberately not a font: every
  # character is 10 wide and every line is 20 tall, so the geometry Clay
  # produces is arithmetic this file can predict rather than measure.
  #
  # ADR-0001 item 4: a proc converted to a C function pointer may not
  # capture, so this closes over nothing, and it may not raise, so it
  # cannot — there is no call in it that can.
  MEASURE_FN = ->(slice : LibClay::StringSlice, config : LibClay::TextElementConfig*, user_data : Void*) do
    LibClay::Dimensions.new(width: slice.length * 10.0_f32, height: 20.0_f32)
  end

  # ADR-0001 item 4 again, and the shape trap it warns about: this takes
  # **only** `ErrorData`, with no second `user_data` argument. Any error
  # Clay raises during the frame lands in `.errors` and is asserted to be
  # empty, so a mistake in the frame construction below cannot hide as a
  # silently-wrong layout.
  ERROR_FN = ->(data : LibClay::ErrorData) do
    begin
      RenderCommandSpecFrame.record_error(
        "#{data.error_type}: #{String.new(data.error_text.chars, data.error_text.length)}")
    rescue
      # A Crystal exception unwinding into a C frame is undefined
      # behaviour, not an error. Swallow it.
    end
    nil
  end

  @@errors = [] of String

  def self.record_error(message : String) : Nil
    @@errors << message
    nil
  end

  def self.errors : Array(String)
    @@errors
  end

  def self.snapshot : Array(ClayCR::AnyRenderCommand)
    @@snapshot
  end

  def self.commands : ClayCR::RenderCommands
    @@commands.not_nil!
  end

  # A `Clay_String` over a Crystal `String`, kept alive in `KEEPALIVE`.
  def self.clay_string(value : String) : LibClay::String
    KEEPALIVE << value
    string = LibClay::String.new
    string.is_statically_allocated = false
    string.length = value.bytesize
    string.chars = value.to_unsafe
    string
  end

  # `CLAY_SIZING_FIXED(v)` (clay.h:70) is `{ .size.minMax = {v, v},
  # .type = FIXED }`. Transcribed rather than reached, because Crystal
  # cannot call a C macro.
  def self.fixed(value : Float32) : LibClay::SizingAxis
    axis = LibClay::SizingAxis.new
    axis.sizing_type = LibClay::SizingType::Fixed
    axis.size.min_max.min = value
    axis.size.min_max.max = value
    axis
  end

  def self.color(r, g, b, a) : LibClay::Color
    LibClay::Color.new(r: r.to_f32, g: g.to_f32, b: b.to_f32, a: a.to_f32)
  end

  def self.radius(tl, tr, bl, br) : LibClay::CornerRadius
    LibClay::CornerRadius.new(
      top_left: tl.to_f32, top_right: tr.to_f32,
      bottom_left: bl.to_f32, bottom_right: br.to_f32)
  end

  def self.build : Nil
    capacity = LibClay.min_memory_size
    @@arena_memory = LibC.malloc(capacity.to_u64)
    arena = LibClay.create_arena_with_capacity_and_memory(capacity.to_u64, @@arena_memory)

    handler = LibClay::ErrorHandler.new
    handler.error_handler_function = ERROR_FN
    handler.user_data = Pointer(Void).null

    LibClay.initialize(arena, LibClay::Dimensions.new(width: 800.0_f32, height: 600.0_f32), handler)
    LibClay.set_measure_text_function(MEASURE_FN, Pointer(Void).null)

    # The text lives in memory this spec malloc'd, so that it can be
    # overwritten later while the layout still refers to it. Clay keeps
    # only the *pointer* (clay.h:2004 stores the `Clay_String` whole),
    # so this buffer is what `Clay_TextRenderData.stringContents` points
    # at once the frame is over.
    @@text_buffer = LibC.malloc(TEXT.bytesize.to_u64).as(UInt8*)
    TEXT.to_slice.each_with_index { |byte, i| @@text_buffer[i] = byte }
    text = LibClay::String.new
    text.is_statically_allocated = false
    text.length = TEXT.bytesize
    text.chars = @@text_buffer

    LibClay.begin_layout

    # -- the container ----------------------------------------------------
    #
    # Clay_BeginLayout already opens an implicit root sized to the layout
    # dimensions (clay.h:4173), so this is its child and starts at (0,0).
    # 16px padding all round and an 8px child gap make every child
    # position below a sum this file can do in its head.
    LibClay.open_element
    container = LibClay::ElementDeclaration.new
    container.id = LibClay.hash_string(clay_string("Container"), 0_u32, 0_u32)
    container.layout.sizing.width = fixed(800.0_f32)
    container.layout.sizing.height = fixed(600.0_f32)
    container.layout.padding.left = 16_u16
    container.layout.padding.right = 16_u16
    container.layout.padding.top = 16_u16
    container.layout.padding.bottom = 16_u16
    container.layout.child_gap = 8_u16
    container.layout.layout_direction = LibClay::LayoutDirection::TopToBottom
    LibClay.configure_open_element_ptr(pointerof(container))

    # -- [0] rectangle ----------------------------------------------------
    LibClay.open_element
    rectangle = LibClay::ElementDeclaration.new
    rectangle.id = LibClay.hash_string(clay_string("Rect"), 0_u32, 0_u32)
    rectangle.layout.sizing.width = fixed(100.0_f32)
    rectangle.layout.sizing.height = fixed(50.0_f32)
    rectangle.background_color = color(255, 64, 32, 255)
    rectangle.corner_radius = radius(2, 4, 6, 8)
    rectangle.user_data = Pointer(Void).new(0x1111_u64)
    LibClay.configure_open_element_ptr(pointerof(rectangle))
    LibClay.close_element

    # -- [1] text ---------------------------------------------------------
    #
    # The config is stored into Clay's arena first: `Clay__OpenTextElement`
    # keeps the pointer and dereferences it at `Clay_EndLayout`, so a
    # pointer to this Crystal stack value would be a dangling read.
    text_config = LibClay::TextElementConfig.new
    text_config.text_color = color(10, 20, 30, 255)
    text_config.font_id = 7_u16
    text_config.font_size = 13_u16
    text_config.letter_spacing = 2_u16
    text_config.line_height = 24_u16
    text_config.wrap_mode = LibClay::TextElementConfigWrapMode::Words
    text_config.text_alignment = LibClay::TextAlignment::Left
    text_config.user_data = Pointer(Void).new(0x2222_u64)
    LibClay.open_text_element(text, LibClay.store_text_element_config(text_config))

    # -- [2] border -------------------------------------------------------
    #
    # Five distinct widths, because they are five `uint16_t` in a row and
    # a transcription slip in `BorderWidth` would show up as one of them
    # landing in the wrong field.
    LibClay.open_element
    border = LibClay::ElementDeclaration.new
    border.id = LibClay.hash_string(clay_string("Border"), 0_u32, 0_u32)
    border.layout.sizing.width = fixed(60.0_f32)
    border.layout.sizing.height = fixed(40.0_f32)
    border.border.color = color(0, 0, 255, 255)
    border.border.width.left = 1_u16
    border.border.width.right = 2_u16
    border.border.width.top = 3_u16
    border.border.width.bottom = 4_u16
    border.border.width.between_children = 5_u16
    border.corner_radius = radius(3, 3, 3, 3)
    LibClay.configure_open_element_ptr(pointerof(border))
    LibClay.close_element

    # -- [3] image --------------------------------------------------------
    LibClay.open_element
    image = LibClay::ElementDeclaration.new
    image.id = LibClay.hash_string(clay_string("Image"), 0_u32, 0_u32)
    image.layout.sizing.width = fixed(30.0_f32)
    image.layout.sizing.height = fixed(20.0_f32)
    image.image.image_data = Pointer(Void).new(0xABCD_u64)
    image.background_color = color(11, 22, 33, 255)
    image.corner_radius = radius(1, 1, 1, 1)
    LibClay.configure_open_element_ptr(pointerof(image))
    LibClay.close_element

    # -- [4] custom -------------------------------------------------------
    LibClay.open_element
    custom = LibClay::ElementDeclaration.new
    custom.id = LibClay.hash_string(clay_string("Custom"), 0_u32, 0_u32)
    custom.layout.sizing.width = fixed(25.0_f32)
    custom.layout.sizing.height = fixed(15.0_f32)
    custom.custom.custom_data = Pointer(Void).new(0xBEEF_u64)
    custom.background_color = color(44, 55, 66, 255)
    LibClay.configure_open_element_ptr(pointerof(custom))
    LibClay.close_element

    # -- [5] clip, wrapping [6] -------------------------------------------
    #
    # `horizontal` true and `vertical` false, deliberately different, so
    # that the two `bool`s cannot be swapped without this failing.
    LibClay.open_element
    clip = LibClay::ElementDeclaration.new
    clip.id = LibClay.hash_string(clay_string("Clip"), 0_u32, 0_u32)
    clip.layout.sizing.width = fixed(40.0_f32)
    clip.layout.sizing.height = fixed(40.0_f32)
    clip.clip.horizontal = true
    clip.clip.vertical = false
    LibClay.configure_open_element_ptr(pointerof(clip))

    LibClay.open_element
    clipped = LibClay::ElementDeclaration.new
    clipped.id = LibClay.hash_string(clay_string("Clipped"), 0_u32, 0_u32)
    clipped.layout.sizing.width = fixed(10.0_f32)
    clipped.layout.sizing.height = fixed(10.0_f32)
    clipped.background_color = color(9, 9, 9, 255)
    LibClay.configure_open_element_ptr(pointerof(clipped))
    LibClay.close_element

    LibClay.close_element # [7] ClipEnd is emitted here

    # -- [8] floating, z index 3 ------------------------------------------
    #
    # Present for one reason: without it every command in the frame has
    # z index 0, and "the array is sorted by z order" would be a claim
    # this spec asserted by accident. A floating element becomes its own
    # layout root, and Clay sorts roots ascending by z index, so this one
    # must come last.
    LibClay.open_element
    floating = LibClay::ElementDeclaration.new
    floating.id = LibClay.hash_string(clay_string("Floating"), 0_u32, 0_u32)
    floating.layout.sizing.width = fixed(20.0_f32)
    floating.layout.sizing.height = fixed(20.0_f32)
    floating.floating.attach_to = LibClay::FloatingAttachToElement::Parent
    floating.floating.z_index = 3_i16
    floating.background_color = color(77, 88, 99, 255)
    LibClay.configure_open_element_ptr(pointerof(floating))
    LibClay.close_element

    LibClay.close_element # container

    array = LibClay.end_layout
    commands = ClayCR::RenderCommands.new(array)
    @@commands = commands

    # Copy everything out *before* the source text is destroyed. This is
    # the operation the whole "copy, don't borrow" decision is about.
    @@snapshot = commands.to_a

    scribble_over_source_text!
  end

  # Destroy the memory `Clay_TextRenderData.stringContents` points at.
  #
  # This is not cleanup — it is the assertion. `Clay__OpenTextElement`
  # stores the `Clay_String` it is given and never copies the characters,
  # so after `Clay_EndLayout` the render command's slice still points
  # into this buffer. Overwriting it with 'Z's means:
  #
  #   - anything that copied at the boundary still reads "HelloClay";
  #   - anything that borrowed now reads "ZZZZZZZZZ".
  #
  # Both are checked below. `0x5A` rather than freeing, because reading
  # freed memory is undefined behaviour and would make the counter-proof
  # a coin toss instead of a demonstration.
  def self.scribble_over_source_text! : Nil
    TEXT.bytesize.times { |i| @@text_buffer[i] = 0x5A_u8 }
    nil
  end
end

RenderCommandSpecFrame.build

# Handy accessors so the examples read as assertions rather than as
# array indexing. The indexes are asserted as a sequence first, below.
private def snapshot
  RenderCommandSpecFrame.snapshot
end

private def rectangle_command
  snapshot[0].as(ClayCR::RectangleCommand)
end

private def text_command
  snapshot[1].as(ClayCR::TextCommand)
end

private def border_command
  snapshot[2].as(ClayCR::BorderCommand)
end

private def image_command
  snapshot[3].as(ClayCR::ImageCommand)
end

private def custom_command
  snapshot[4].as(ClayCR::CustomCommand)
end

private def clip_start_command
  snapshot[5].as(ClayCR::ClipStartCommand)
end

private def clip_end_command
  snapshot[7].as(ClayCR::ClipEndCommand)
end

private def floating_rectangle_command
  snapshot[8].as(ClayCR::RectangleCommand)
end

describe ClayCR::RenderCommands do
  it "builds the frame without Clay reporting an error" do
    # If this fails, nothing else in this file means anything: a frame
    # that Clay complained about is not a frame whose numbers are worth
    # asserting.
    RenderCommandSpecFrame.errors.should be_empty
  end

  it "returns one command per drawable thing, in tree order" do
    RenderCommandSpecFrame.commands.size.should eq(9)
    RenderCommandSpecFrame.commands.raw.length.should eq(9)
    snapshot.size.should eq(9)

    snapshot.map(&.class).should eq([
      ClayCR::RectangleCommand, # the rectangle child
      ClayCR::TextCommand,      # one command per wrapped line, one line
      ClayCR::BorderCommand,    # the border child
      ClayCR::ImageCommand,     # the image child
      ClayCR::CustomCommand,    # the custom child
      ClayCR::ClipStartCommand, # the clip child opens
      ClayCR::RectangleCommand, # ...its child draws inside the clip
      ClayCR::ClipEndCommand,   # ...and the clip closes
      ClayCR::RectangleCommand, # the floating element, a separate root
    ])
  end

  it "hands out variants whose command_type agrees with their Crystal type" do
    # The tag and the type are two encodings of the same fact. If they
    # ever disagree, `RenderCommand.from` built the wrong variant — which
    # is the exact bug this layer exists to make impossible.
    snapshot.map(&.command_type).should eq([
      LibClay::RenderCommandType::Rectangle,
      LibClay::RenderCommandType::Text,
      LibClay::RenderCommandType::Border,
      LibClay::RenderCommandType::Image,
      LibClay::RenderCommandType::Custom,
      LibClay::RenderCommandType::ScissorStart,
      LibClay::RenderCommandType::Rectangle,
      LibClay::RenderCommandType::ScissorEnd,
      LibClay::RenderCommandType::Rectangle,
    ])
  end

  describe "draw order" do
    it "is already sorted ascending by z index" do
      # clay.h:711's promise, checked rather than trusted. The floating
      # element is the only non-zero z in the frame and it is last; drop
      # it and this assertion would pass for a frame that was never
      # sorted at all.
      snapshot.map(&.z_index).should eq([0, 0, 0, 0, 0, 0, 0, 0, 3])
      RenderCommandSpecFrame.commands.z_ordered?.should be_true
    end

    it "iterates in index order, which is draw order" do
      seen = [] of Int32
      RenderCommandSpecFrame.commands.each_in_draw_order { |command| seen << command.z_index.to_i }
      seen.should eq([0, 0, 0, 0, 0, 0, 0, 0, 3])
    end

    it "gives #each and #each_in_draw_order the same traversal" do
      plain = [] of UInt32
      named = [] of UInt32
      RenderCommandSpecFrame.commands.each { |command| plain << command.id }
      RenderCommandSpecFrame.commands.each_in_draw_order { |command| named << command.id }
      named.should eq(plain)
      plain.size.should eq(9)
    end
  end

  describe "indexing" do
    it "reads through the bounds-checked C accessor" do
      RenderCommandSpecFrame.commands[0].should be_a(ClayCR::RectangleCommand)
      RenderCommandSpecFrame.commands[8].should be_a(ClayCR::RectangleCommand)
    end

    it "raises rather than returning C's zeroed default for a bad index" do
      # `Clay_RenderCommandArray_Get` hands back a pointer to a shared
      # zeroed command for an out-of-range index (clay.h:894), which
      # would surface as a legitimate NONE command and draw nothing.
      # Drawing nothing silently is the failure mode of this whole file.
      expect_raises(IndexError) { RenderCommandSpecFrame.commands[9] }
      expect_raises(IndexError) { RenderCommandSpecFrame.commands[-1] }
      RenderCommandSpecFrame.commands[9]?.should be_nil
      RenderCommandSpecFrame.commands[-1]?.should be_nil
    end

    it "is not empty" do
      RenderCommandSpecFrame.commands.empty?.should be_false
    end
  end
end

describe ClayCR::RectangleCommand do
  it "reads back the colour that was declared, channel for channel" do
    # Four distinct channel values on purpose: `Clay_Color` is four
    # consecutive floats and equal values would hide a rotation.
    command = rectangle_command
    command.background_color.r.should eq(255.0_f32)
    command.background_color.g.should eq(64.0_f32)
    command.background_color.b.should eq(32.0_f32)
    command.background_color.a.should eq(255.0_f32)
  end

  it "reads back all four corner radii in the right corners" do
    command = rectangle_command
    command.corner_radius.top_left.should eq(2.0_f32)
    command.corner_radius.top_right.should eq(4.0_f32)
    command.corner_radius.bottom_left.should eq(6.0_f32)
    command.corner_radius.bottom_right.should eq(8.0_f32)
  end

  it "reads back the geometry the layout produced" do
    # 16px of container padding, then a fixed 100x50. Predicted before
    # the frame was ever run.
    command = rectangle_command
    command.x.should eq(16.0_f32)
    command.y.should eq(16.0_f32)
    command.width.should eq(100.0_f32)
    command.height.should eq(50.0_f32)
    command.bounding_box.x.should eq(16.0_f32)
  end

  it "passes the element's user_data through untouched" do
    rectangle_command.user_data.address.should eq(0x1111_u64)
  end

  it "carries a non-zero element id" do
    rectangle_command.id.should_not eq(0_u32)
  end

  it "reads the floating element's own colour, not its parent's" do
    # The second-to-last thing a wrong-arm bug would get right.
    command = floating_rectangle_command
    command.background_color.r.should eq(77.0_f32)
    command.background_color.g.should eq(88.0_f32)
    command.background_color.b.should eq(99.0_f32)
    command.z_index.should eq(3_i16)
    command.width.should eq(20.0_f32)
    command.height.should eq(20.0_f32)
  end

  it "reads the clipped child's colour" do
    command = snapshot[6].as(ClayCR::RectangleCommand)
    command.background_color.r.should eq(9.0_f32)
    command.background_color.a.should eq(255.0_f32)
    command.x.should eq(16.0_f32)
    command.y.should eq(205.0_f32)
    command.width.should eq(10.0_f32)
    command.height.should eq(10.0_f32)
  end
end

describe ClayCR::TextCommand do
  it "reads back the exact characters, and only those characters" do
    # `Clay_StringSlice` is not null terminated. A `String.new(chars)`
    # that looked for a NUL would run past the end of a 9-byte malloc
    # and come back longer than this.
    text_command.text.should eq("HelloClay")
    text_command.text.bytesize.should eq(9)
  end

  it "owns its characters, so destroying the source text changes nothing" do
    # This is ADR-0001 item 8's copy, doing the job it was bought for.
    #
    # `RenderCommandSpecFrame.build` overwrote the malloc'd text buffer
    # with 'Z' *after* taking this snapshot. Clay never copied those
    # bytes — it stored the pointer — so a `TextCommand` that exposed a
    # borrowed `Bytes` would now be reading nine 'Z's out of memory it
    # does not own.
    text_command.text.should eq("HelloClay")
  end

  it "demonstrates what borrowing would have cost" do
    # The counter-proof, read live through the raw FFI layer: the same
    # command, in the same arena, whose slice now points at the
    # scribbled-over buffer. This is precisely what a renderer would
    # draw if this layer had handed out the borrowed slice instead of a
    # copy — and it fails no assertion, throws nothing, and is visible
    # only as wrong glyphs.
    raw = RenderCommandSpecFrame.commands.raw
    live = LibClay.render_command_array_get(pointerof(raw), 1)
    live.value.command_type.should eq(LibClay::RenderCommandType::Text)
    slice = live.value.render_data.text.string_contents
    String.new(slice.chars, slice.length).should eq("ZZZZZZZZZ")

    # ...while the copy taken at the boundary is untouched.
    text_command.text.should eq("HelloClay")
  end

  it "reads back the text colour" do
    command = text_command
    command.text_color.r.should eq(10.0_f32)
    command.text_color.g.should eq(20.0_f32)
    command.text_color.b.should eq(30.0_f32)
    command.text_color.a.should eq(255.0_f32)
  end

  it "reads back the four uint16 font fields without transposing them" do
    # Four adjacent `uint16_t`, four different values. If
    # `Clay_TextRenderData` were transcribed with a field out of order
    # these would come back rotated, and every one of them is a number
    # a renderer would use.
    command = text_command
    command.font_id.should eq(7_u16)
    command.font_size.should eq(13_u16)
    command.letter_spacing.should eq(2_u16)
    command.line_height.should eq(24_u16)
  end

  it "reads back the line geometry the measure function implies" do
    # Predicted, then corrected against clay.h — the correction is the
    # interesting part and is left in deliberately.
    #
    # First prediction was width 88: `Clay__MeasureTextCached` sums the
    # measured words and subtracts `letterSpacing` once (clay.h:1677),
    # so 9 chars * 10 - 2 = 88, which is the element's *preferred*
    # width. It came back 90, because the same function records
    # `minWidth` as the widest single word with **no** letter-spacing
    # subtraction (clay.h:1650), and `Clay__SizeContainersAlongAxis`
    # will not shrink an element below its min width. 90 it is.
    #
    # The y is the other one worth writing down: the element sits at
    # 16 + 50 + 8 = 74, but a text render command is offset by
    # `(lineHeight - naturalLineHeight) / 2` (clay.h:2837) to centre the
    # line in its leading — (24 - 20) / 2 = 2 — so the command's box
    # starts at 76 and is 24 tall, i.e. it deliberately overhangs the
    # element by 2px at the bottom.
    command = text_command
    command.x.should eq(16.0_f32)
    command.y.should eq(76.0_f32)
    command.width.should eq(90.0_f32)
    command.height.should eq(24.0_f32)
  end

  it "carries the text config's user_data, not the element's" do
    # clay.h:2861 — text commands take `userData` from the text config,
    # every other command takes it from the shared element config.
    # Binding this by analogy with the others would read the wrong
    # pointer, so the frame sets a different value for each.
    text_command.user_data.address.should eq(0x2222_u64)
    rectangle_command.user_data.address.should eq(0x1111_u64)
  end
end

describe ClayCR::BorderCommand do
  it "reads back the border colour" do
    command = border_command
    command.color.r.should eq(0.0_f32)
    command.color.g.should eq(0.0_f32)
    command.color.b.should eq(255.0_f32)
    command.color.a.should eq(255.0_f32)
  end

  it "reads back five distinct border widths in the right fields" do
    command = border_command
    command.widths.left.should eq(1_u16)
    command.widths.right.should eq(2_u16)
    command.widths.top.should eq(3_u16)
    command.widths.bottom.should eq(4_u16)
    command.widths.between_children.should eq(5_u16)
  end

  it "takes its corner radius from the shared config, as clay.h does" do
    # clay.h:2979: the border command's `cornerRadius` comes from the
    # element's shared config, not from the border declaration — which
    # is why the frame sets `corner_radius` on the element and asserts
    # it here.
    command = border_command
    command.corner_radius.top_left.should eq(3.0_f32)
    command.corner_radius.bottom_right.should eq(3.0_f32)
  end

  it "reads back the geometry the layout produced" do
    # 16 padding + 50 rect + 8 gap + 24 text + 8 gap = 106.
    command = border_command
    command.x.should eq(16.0_f32)
    command.y.should eq(106.0_f32)
    command.width.should eq(60.0_f32)
    command.height.should eq(40.0_f32)
  end
end

describe ClayCR::ImageCommand do
  it "passes image_data through as the same pointer" do
    image_command.image_data.address.should eq(0xABCD_u64)
  end

  it "reads back the tint colour and corner radius" do
    command = image_command
    command.background_color.r.should eq(11.0_f32)
    command.background_color.g.should eq(22.0_f32)
    command.background_color.b.should eq(33.0_f32)
    command.corner_radius.top_left.should eq(1.0_f32)
  end

  it "reads back the geometry the layout produced" do
    # 106 + 40 + 8 = 154.
    command = image_command
    command.x.should eq(16.0_f32)
    command.y.should eq(154.0_f32)
    command.width.should eq(30.0_f32)
    command.height.should eq(20.0_f32)
  end
end

describe ClayCR::CustomCommand do
  it "passes custom_data through as the same pointer" do
    custom_command.custom_data.address.should eq(0xBEEF_u64)
  end

  it "reads back the background colour" do
    command = custom_command
    command.background_color.r.should eq(44.0_f32)
    command.background_color.g.should eq(55.0_f32)
    command.background_color.b.should eq(66.0_f32)
  end

  it "reads back the geometry the layout produced" do
    # 154 + 20 + 8 = 182.
    command = custom_command
    command.x.should eq(16.0_f32)
    command.y.should eq(182.0_f32)
    command.width.should eq(25.0_f32)
    command.height.should eq(15.0_f32)
  end
end

describe ClayCR::ClipStartCommand do
  it "reads the two clip flags without swapping them" do
    # `Clay_ClipRenderData` is two adjacent C `bool`s. Set to different
    # values so a swap cannot pass.
    clip_start_command.horizontal?.should be_true
    clip_start_command.vertical?.should be_false
  end

  it "carries the rectangle to clip to" do
    # 182 + 15 + 8 = 205.
    command = clip_start_command
    command.x.should eq(16.0_f32)
    command.y.should eq(205.0_f32)
    command.width.should eq(40.0_f32)
    command.height.should eq(40.0_f32)
  end
end

describe ClayCR::ClipEndCommand do
  it "is a different Crystal type from the start command" do
    # One C union arm, two Crystal types. `ClipEndCommand` has no
    # `horizontal?` at all, so a renderer cannot read the flags off it —
    # which matters because clay.h:3030 emits this command with the
    # whole `renderData` union zeroed, so those flags would be a
    # confident, wrong `false`.
    clip_end_command.should be_a(ClayCR::ClipEndCommand)
    clip_end_command.should_not be_a(ClayCR::ClipStartCommand)
    clip_end_command.command_type.should eq(LibClay::RenderCommandType::ScissorEnd)
  end

  it "has the zeroed bounding box clay.h gives it" do
    command = clip_end_command
    command.x.should eq(0.0_f32)
    command.y.should eq(0.0_f32)
    command.width.should eq(0.0_f32)
    command.height.should eq(0.0_f32)
  end
end

describe ClayCR::RenderCommand do
  it "switches exhaustively, checked by the compiler" do
    # This block is the type-level half of item 8, and it is an
    # assertion even though it looks like a formality: `case`/`in` over
    # `AnyRenderCommand` will not compile with an arm missing. Delete
    # one and the suite stops building.
    #
    # Note also what each arm can reach: `command.background_color`
    # exists only inside the arms where it means something. Moving that
    # call into the `TextCommand` arm is a compile error, not a wrong
    # pixel — which is the whole of "make reading the wrong arm
    # impossible".
    described = RenderCommandSpecFrame.snapshot.map do |command|
      case command
      in ClayCR::RectangleCommand then "rectangle:#{command.background_color.r}"
      in ClayCR::BorderCommand    then "border:#{command.widths.left}"
      in ClayCR::TextCommand      then "text:#{command.text}"
      in ClayCR::ImageCommand     then "image:#{command.image_data.address}"
      in ClayCR::CustomCommand    then "custom:#{command.custom_data.address}"
      in ClayCR::ClipStartCommand then "clip_start:#{command.horizontal?}"
      in ClayCR::ClipEndCommand   then "clip_end"
      in ClayCR::NoneCommand      then "none"
      end
    end

    described.should eq([
      "rectangle:255.0",
      "text:HelloClay",
      "border:1",
      "image:43981",
      "custom:48879",
      "clip_start:true",
      "rectangle:9.0",
      "clip_end",
      "rectangle:77.0",
    ])
  end

  it "raises on a command type this binding does not know" do
    # The version-bump guard. v0.14 has eight command types and all
    # eight are handled, so this has to be forged: a tag that adds a
    # ninth must stop the suite here rather than have `.from` pick some
    # default arm and hand a renderer another command's bytes.
    forged = LibClay::RenderCommand.new
    forged.command_type = LibClay::RenderCommandType.new(200_u8)

    error = expect_raises(ClayCR::UnknownRenderCommandTypeError) do
      ClayCR::RenderCommand.from(pointerof(forged))
    end
    error.value.should eq(200_u8)
  end

  it "yields an empty string for a zero-length text slice" do
    # `String.new(null, 0)` is not something to find out about in
    # production. A text command with no characters is legal — clay.h
    # skips zero-length wrapped lines, but nothing stops the struct
    # existing.
    forged = LibClay::RenderCommand.new
    forged.command_type = LibClay::RenderCommandType::Text

    command = ClayCR::RenderCommand.from(pointerof(forged))
    command.should be_a(ClayCR::TextCommand)
    command.as(ClayCR::TextCommand).text.should eq("")
  end

  it "exposes the same box through #bounding_box and the x/y/w/h shorthand" do
    command = rectangle_command
    command.x.should eq(command.bounding_box.x)
    command.y.should eq(command.bounding_box.y)
    command.width.should eq(command.bounding_box.width)
    command.height.should eq(command.bounding_box.height)
  end
end
