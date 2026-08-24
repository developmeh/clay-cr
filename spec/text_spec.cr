require "./spec_helper"
require "../src/clay-cr/text"
require "../src/clay-cr/element"

# ADR-0001 item 5 -- measure off the borrowed bytes, do not build a Crystal
# `String`; and item 4 -- the callback captures nothing and raises nothing.
#
# Every assertion here is made *outside* the callback, on data the callback
# collected. That is deliberate: an expectation that fails inside the
# callback raises, and `Measurer` swallows exceptions on purpose (a Crystal
# exception unwinding into a C frame is undefined behaviour), so an
# in-callback `should` would turn a real failure into a silent pass.
private def text_command(context : ClayCR::Context) : LibClay::RenderCommand
  context.command_count.times do |index|
    command = context.command(index)
    return command if command.command_type == LibClay::RenderCommandType::Text
  end
  raise "no text render command among #{context.command_count} commands"
end

# 7 pixels per byte, 11 tall. Chosen so every expected number below is an
# integer and can be checked by hand.
private def monospace(slice : ClayCR::TextSlice) : LibClay::Dimensions
  LibClay::Dimensions.new(width: 7.0_f32 * slice.size, height: 11.0_f32)
end

describe "measure text" do
  describe "invocation" do
    it "is called with the runs Clay actually wants measured" do
      ClayCR::Context.open(800, 600) do |context|
        measurer = context.measure_text(record: true) { |slice, _config| monospace(slice) }

        context.layout do
          ClayCR.element { ClayCR.text("AB", ClayCR::Text.config(font_size: 12)) }
        end

        context.errors.should be_empty
        # Clay measures the space character once to find its width
        # (ext/clay.h:1631) and then each word.
        measurer.calls.should eq [" ", "AB"]
      end
    end

    it "sees the config it was declared with, by value" do
      ClayCR::Context.open(800, 600) do |context|
        seen = [] of Tuple(UInt16, UInt16, UInt16)
        context.measure_text do |slice, config|
          seen << {config.font_id, config.font_size, config.letter_spacing}
          monospace(slice)
        end

        context.layout do
          ClayCR.element do
            ClayCR.text("AB", ClayCR::Text.config(font_id: 3, font_size: 12))
          end
        end

        seen.should eq [{3_u16, 12_u16, 0_u16}, {3_u16, 12_u16, 0_u16}]
      end
    end

    it "stops being called after #clear_measure_text_function" do
      ClayCR::Context.open(800, 600) do |context|
        measurer = context.measure_text(record: true) { |slice, _config| monospace(slice) }
        context.layout { ClayCR.element { ClayCR.text("AB", ClayCR::Text.config(font_size: 12)) } }
        measurer.calls.size.should eq 2

        context.clear_measure_text_function
        context.clear_errors
        # A different string, so the measurement cache cannot answer it.
        context.layout { ClayCR.element { ClayCR.text("CD", ClayCR::Text.config(font_size: 12)) } }

        measurer.calls.size.should eq 2
        context.error?(LibClay::ErrorType::TextMeasurementFunctionNotProvided).should be_true
      end
    end
  end

  describe "the measured dimensions" do
    # Container: padding 5 all round, FIT. Text "AB" at 7px/byte, 11 tall.
    #   text element   = 14 x 11
    #   container      = 5 + 14 + 5 = 24 wide, 5 + 11 + 5 = 21 tall
    #   text at (5, 5), 14 x 11
    it "flows into the text command's bounding box" do
      ClayCR::Context.open(800, 600) do |context|
        context.measure_text { |slice, _config| monospace(slice) }

        context.layout do
          ClayCR.element(ClayCR.declaration(
            id: ClayCR.id("Label"),
            layout: ClayCR.layout(padding: ClayCR.padding(5)),
            background_color: ClayCR.color(10, 20, 30),
          )) do
            ClayCR.text("AB", ClayCR::Text.config(font_size: 12))
          end
        end

        context.errors.should be_empty

        container = context.command(0)
        container.command_type.should eq LibClay::RenderCommandType::Rectangle
        {container.bounding_box.width, container.bounding_box.height}.should eq({24.0_f32, 21.0_f32})

        text = text_command(context)
        box = text.bounding_box
        {box.x, box.y, box.width, box.height}.should eq({5.0_f32, 5.0_f32, 14.0_f32, 11.0_f32})
      end
    end

    it "changes the box when the measurer changes its answer" do
      # Same layout, a measurer that says every byte is 20 wide and 30 tall.
      ClayCR::Context.open(800, 600) do |context|
        context.measure_text do |slice, _config|
          LibClay::Dimensions.new(width: 20.0_f32 * slice.size, height: 30.0_f32)
        end

        context.layout do
          ClayCR.element(ClayCR.declaration(layout: ClayCR.layout(padding: ClayCR.padding(5)))) do
            ClayCR.text("AB", ClayCR::Text.config(font_size: 12))
          end
        end

        box = text_command(context).bounding_box
        {box.x, box.y, box.width, box.height}.should eq({5.0_f32, 5.0_f32, 40.0_f32, 30.0_f32})
      end
    end

    it "carries the stored text config through to Clay_EndLayout" do
      # Clay__StoreTextElementConfig copies the config into its arena; a
      # pointer to a Crystal stack value would have dangled by the time
      # Clay_EndLayout read these back out.
      ClayCR::Context.open(800, 600) do |context|
        context.measure_text { |slice, _config| monospace(slice) }

        context.layout do
          ClayCR.element do
            ClayCR.text("AB", ClayCR::Text.config(
              font_id: 7,
              font_size: 12,
              color: ClayCR.color(11, 22, 33, 255),
            ))
          end
        end

        data = text_command(context).render_data.text
        data.font_id.should eq 7_u16
        data.font_size.should eq 12_u16
        data.string_contents.length.should eq 2
        {data.text_color.r, data.text_color.g, data.text_color.b}.should eq({11.0_f32, 22.0_f32, 33.0_f32})
      end
    end

    # Clay never copies text bytes. `Clay__OpenTextElement` stores the
    # `Clay_String` as given (ext/clay.h:2004), the wrapped lines point into
    # the same buffer (:2507), and the render command's `stringContents`
    # takes both `chars` and `baseChars` from those (:2855). So the caller's
    # buffer must stay alive until `Clay_EndLayout` returns -- and the only
    # reference to it on Clay's side is a raw pointer the collector cannot
    # see. `Context#retain` is the Crystal-side reference that keeps it.
    it "holds every text buffer for exactly the frame that used it" do
      # The deterministic half. Crystal's collector scans the stack
      # conservatively, so the GC spec below passes with or without the
      # retention list; this one does not. If a future cleanup deletes
      # `@retained` as dead weight, this is the spec that fails.
      ClayCR::Context.open(800, 600) do |context|
        context.measure_text { |slice, _config| monospace(slice) }
        context.retained_count.should eq 0

        during = 0
        context.layout do
          ClayCR.element(ClayCR.declaration(id: ClayCR.id("Holder"))) do
            ClayCR.text(String.build { |io| io << "one" }, ClayCR::Text.config(font_size: 12))
            ClayCR.text(String.build { |io| io << "two" }, ClayCR::Text.config(font_size: 12))
          end
          during = context.retained_count
        end

        # Two text bodies plus the "Holder" id string.
        during.should eq 3
        # ...and released once Clay is done reading them.
        context.retained_count.should eq 0
      end
    end

    it "survives a collection between ClayCR.text and Clay_EndLayout" do
      ClayCR::Context.open(800, 600) do |context|
        context.measure_text { |slice, _config| monospace(slice) }

        context.layout do
          ClayCR.element do
            ClayCR.text(String.build { |io| io << "GC" << "safe" }, ClayCR::Text.config(font_size: 12))
          end
          GC.collect
        end

        data = text_command(context).render_data.text
        data.string_contents.length.should eq 6
        String.new(
          Pointer(UInt8).new(data.string_contents.chars.address),
          data.string_contents.length
        ).should eq "GCsafe"
      end
    end

    it "keeps an interpolated string alive for the frame" do
      # A Crystal literal is statically allocated, so a spec built only from
      # literals would pass even without Context#retain. This one is built
      # at runtime.
      ClayCR::Context.open(800, 600) do |context|
        context.measure_text { |slice, _config| monospace(slice) }
        body = String.build { |io| io << "AB" << "CD" }

        context.layout do
          ClayCR.element { ClayCR.text(body, ClayCR::Text.config(font_size: 12)) }
        end

        data = text_command(context).render_data.text
        data.string_contents.length.should eq 4
        String.new(
          Pointer(UInt8).new(data.string_contents.chars.address),
          data.string_contents.length
        ).should eq "ABCD"
      end
    end
  end

  describe ClayCR::TextSlice do
    it "views the borrowed bytes without copying them" do
      ClayCR::Context.open(800, 600) do |context|
        sizes = [] of Int32
        bytes = [] of Array(UInt8)
        read_only = [] of Bool

        context.measure_text do |slice, _config|
          sizes << slice.size
          bytes << slice.bytes.to_a
          read_only << slice.bytes.read_only?
          monospace(slice)
        end

        context.layout do
          ClayCR.element { ClayCR.text("AB", ClayCR::Text.config(font_size: 12)) }
        end

        sizes.should eq [1, 2]
        bytes.should eq [[0x20_u8], [0x41_u8, 0x42_u8]]
        read_only.should eq [true, true]
      end
    end

    it "raises rather than reading freed memory once the callback has returned" do
      # This is the use-after-free ADR-0001 item 5 warns about. The slice can
      # be retained -- `Bytes` is copyable and no API can prevent that -- but
      # reading it afterwards fails loudly instead of silently.
      escaped = nil.as(ClayCR::TextSlice?)

      ClayCR::Context.open(800, 600) do |context|
        valid_inside = [] of Bool
        context.measure_text do |slice, _config|
          escaped = slice
          valid_inside << slice.valid?
          monospace(slice)
        end

        context.layout do
          ClayCR.element { ClayCR.text("AB", ClayCR::Text.config(font_size: 12)) }
        end

        valid_inside.should eq [true, true]
      end

      slice = escaped.not_nil!
      slice.valid?.should be_false
      expect_raises(ClayCR::TextSlice::Expired, /use-after-free/) { slice.bytes }
      expect_raises(ClayCR::TextSlice::Expired) { slice.to_s }
      expect_raises(ClayCR::TextSlice::Expired) { slice[0] }
      # `#size` stays readable: it is a copied Int32, not borrowed memory.
      slice.size.should eq 2
    end

    it "expires a slice from an earlier call even while a later one is live" do
      # The guard is a generation counter, not a live/dead flag, so a slice
      # kept from call N is stale during call N+1 rather than looking valid
      # again.
      ClayCR::Context.open(800, 600) do |context|
        previous = nil.as(ClayCR::TextSlice?)
        stale = [] of Bool

        context.measure_text do |slice, _config|
          if kept = previous
            stale << kept.valid?
          end
          previous = slice
          monospace(slice)
        end

        context.layout do
          ClayCR.element { ClayCR.text("AB", ClayCR::Text.config(font_size: 12)) }
        end

        stale.should eq [false]
      end
    end
  end

  describe "a measurer that raises" do
    it "does not unwind into C, and the frame still completes" do
      ClayCR::Context.open(800, 600) do |context|
        measurer = context.measure_text do |_slice, _config|
          raise ArgumentError.new("no font loaded")
        end

        context.layout do
          ClayCR.element(ClayCR.declaration(
            id: ClayCR.id("Label"),
            background_color: ClayCR.color(1, 2, 3),
          )) do
            ClayCR.text("AB", ClayCR::Text.config(font_size: 12))
          end
        end

        # Kept as data, the same way Clay's own errors are.
        measurer.last_error.should be_a ArgumentError
        measurer.last_error.not_nil!.message.should eq "no font loaded"

        # Zero dimensions, not garbage, and the layout carried on.
        box = text_command(context).bounding_box
        {box.width, box.height}.should eq({0.0_f32, 0.0_f32})
        context.command(0).id.should eq ClayCR.id("Label").id
      end
    end
  end

  describe ClayCR::Text do
    it "transliterates CLAY_TEXT_CONFIG" do
      config = ClayCR::Text.config(
        font_id: 1,
        font_size: 24,
        letter_spacing: 2,
        line_height: 30,
        color: ClayCR.color(255, 255, 255),
        alignment: LibClay::TextAlignment::Center,
      )
      config.font_id.should eq 1_u16
      config.font_size.should eq 24_u16
      config.letter_spacing.should eq 2_u16
      config.line_height.should eq 30_u16
      config.text_alignment.should eq LibClay::TextAlignment::Center
      config.wrap_mode.should eq LibClay::TextElementConfigWrapMode::Words
      config.user_data.null?.should be_true
    end

    it "has a null callback that is not a Crystal closure" do
      # Crystal will not convert a capturing proc to a C function pointer,
      # which is exactly why userData exists (ADR-0001 item 4).
      ClayCR::Text::NULL_CALLBACK.closure?.should be_false
      ClayCR::Text::CALLBACK.closure?.should be_false
      ClayCR::Context::ERROR_HANDLER.closure?.should be_false
    end
  end
end
