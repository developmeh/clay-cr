require "./spec_helper"
require "../src/clay_cr/context"
require "../src/clay_cr/element"

# ADR-0001 items 4 and 6 -- lifecycle, and the error handler.
#
# The error handler is the shape trap item 4 calls out:
# `errorHandlerFunction` takes **only** `Clay_ErrorData`, with `userData`
# arriving *inside* that struct, unlike the measure callback which takes a
# separate `userData` parameter. If that were bound by analogy the unbox
# below would be reading a garbage pointer -- so these specs are how the
# distinction is proved rather than merely commented.
describe ClayCR::Context do
  describe "lifecycle" do
    it "initializes against a Clay_MinMemorySize arena and becomes current" do
      ClayCR::Context.open(800, 600) do |context|
        context.current?.should be_true
        ClayCR::Context.current.should be context
        context.freed?.should be_false
        context.arena.capacity.should eq LibClay.min_memory_size
      end
    end

    it "frees idempotently" do
      context = ClayCR::Context.new(320, 240)
      context.free.should be_true
      context.freed?.should be_true
      context.free.should be_false
      context.free.should be_false
    end

    it "refuses to be used after free" do
      context = ClayCR::Context.new(320, 240)
      context.free
      expect_raises(ClayCR::Context::Freed) { context.layout { } }
      expect_raises(ClayCR::Context::Freed) { context.resize(100, 100) }
    end

    it "retires rather than frees the current context's arena" do
      # Clay's global Clay__currentContext still points into this arena and
      # Clay_SetCurrentContext is not bound, so unmapping it here would turn
      # the next Clay_MinMemorySize() call into a segfault. Measured, not
      # theorised -- see the note in context.cr.
      context = ClayCR::Context.new(320, 240)
      arena = context.arena
      context.free
      context.freed?.should be_true
      arena.freed?.should be_false
      ClayCR::Context.retired_arena?.should be_true

      # ...and the next Clay_Initialize is what actually releases it.
      later = ClayCR::Context.new(320, 240)
      arena.freed?.should be_true
      ClayCR::Context.retired_arena?.should be_false
      later.free
    end

    it "refuses to run a frame on a context Clay is no longer pointing at" do
      first = ClayCR::Context.new(800, 600)
      second = ClayCR::Context.new(400, 300)
      begin
        second.current?.should be_true
        first.current?.should be_false
        expect_raises(ClayCR::Context::NotCurrent, /Clay_SetCurrentContext is not part/) do
          first.layout { }
        end
      ensure
        first.free
        second.free
      end
    end

    it "refuses a reentrant frame" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          expect_raises(ClayCR::Context::Reentrant) { context.layout { } }
        end
      end
    end

    it "tracks whether a frame is open, including after one raises" do
      ClayCR::Context.open(800, 600) do |context|
        context.in_layout?.should be_false
        context.layout { context.in_layout?.should be_true }
        context.in_layout?.should be_false

        expect_raises(Exception, "nope") { context.layout { raise "nope" } }
        context.in_layout?.should be_false
      end
    end
  end

  describe "the error handler" do
    it "fires with the right ErrorType and a readable message" do
      ClayCR::Context.open(800, 600) do |context|
        # A fresh context has no measure function (Clay's is a process-wide
        # global, so Context#initialize clears it), and a frame containing
        # text therefore cannot be laid out.
        context.layout do
          ClayCR.element { ClayCR.text("Hello") }
        end

        context.errors?.should be_true
        context.error?(LibClay::ErrorType::TextMeasurementFunctionNotProvided).should be_true

        error = context.errors.first
        error.type.should eq LibClay::ErrorType::TextMeasurementFunctionNotProvided
        error.message.should eq(
          "Clay's internal MeasureText function is null. You may have forgotten " \
          "to call Clay_SetMeasureTextFunction(), or passed a NULL function " \
          "pointer by mistake."
        )
      end
    end

    it "surfaces the error as data instead of raising through the C frame" do
      ClayCR::Context.open(800, 600) do |context|
        # The frame completes. Nothing is raised. ArenaCapacityExceeded is a
        # runtime condition a caller acts on, so this is a decision and not
        # an oversight (ADR-0001 item 4).
        commands = context.layout do
          ClayCR.element { ClayCR.text("Hello") }
        end

        # Clay carries on with a zero-sized measurement rather than bailing
        # out (`Clay__MeasureTextCacheItem_DEFAULT`, ext/clay.h:1564), so the
        # text command is still emitted -- with an empty box. Which is the
        # argument for surfacing errors as data: the render commands alone
        # do not tell you anything went wrong.
        commands.length.should eq 1
        context.command(0).command_type.should eq LibClay::RenderCommandType::Text
        context.command(0).bounding_box.width.should eq 0.0
        context.errors.size.should eq 1
      end
    end

    it "reports PercentageOver1, proving the handler is not wired to one error" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(ClayCR.declaration(
            layout: ClayCR.layout(width: ClayCR::Sizing.percent(1.5)),
          )) { }
        end
        context.error?(LibClay::ErrorType::PercentageOver1).should be_true
        context.errors.first.message.should contain "CLAY_SIZING_PERCENT"
      end
    end

    it "hands each error to #on_error as it arrives" do
      ClayCR::Context.open(800, 600) do |context|
        seen = [] of ClayCR::Error
        context.on_error = ->(error : ClayCR::Error) { seen << error; nil }

        context.layout { ClayCR.element { ClayCR.text("Hello") } }

        seen.size.should eq 1
        seen.first.type.should eq LibClay::ErrorType::TextMeasurementFunctionNotProvided
        seen.should eq context.errors
      end
    end

    it "does not let an exception from #on_error cross back into C" do
      # The handler runs on a C stack frame. Unwinding through it is
      # undefined behaviour, not an error you get to see, so the raise is
      # caught and the frame finishes normally.
      ClayCR::Context.open(800, 600) do |context|
        context.on_error = ->(_error : ClayCR::Error) { raise "handler exploded" }

        context.layout do
          ClayCR.element { ClayCR.text("Hello") }
          ClayCR.element(ClayCR.declaration(
            id: ClayCR.id("Survivor"),
            layout: ClayCR.layout(width: ClayCR::Sizing.fixed(40), height: ClayCR::Sizing.fixed(20)),
            background_color: ClayCR.color(0, 255, 0),
          )) { }
        end

        context.errors.size.should eq 1

        found = false
        context.command_count.times do |index|
          command = context.command(index)
          next unless command.command_type == LibClay::RenderCommandType::Rectangle
          next unless command.id == ClayCR.id("Survivor").id
          found = true
          command.bounding_box.width.should eq 40.0
          command.bounding_box.height.should eq 20.0
        end
        found.should be_true
      end
    end

    it "accumulates and clears" do
      ClayCR::Context.open(800, 600) do |context|
        context.errors?.should be_false
        context.layout { ClayCR.element { ClayCR.text("Hello") } }
        context.errors.size.should eq 1
        context.clear_errors
        context.errors?.should be_false
      end
    end
  end

  describe "#resize" do
    it "changes the root the next frame is laid out against" do
      ClayCR::Context.open(800, 600) do |context|
        context.width.should eq 800.0
        context.resize(640, 480)
        context.width.should eq 640.0
        context.height.should eq 480.0

        context.layout do
          ClayCR.element(ClayCR.declaration(
            id: ClayCR.id("Fill"),
            layout: ClayCR.layout(width: ClayCR::Sizing.grow, height: ClayCR::Sizing.grow),
            background_color: ClayCR.color(1, 2, 3),
          )) { }
        end

        command = context.command(0)
        {command.bounding_box.width, command.bounding_box.height}.should eq({640.0_f32, 480.0_f32})
      end
    end
  end

  describe "#command" do
    it "is bounds checked" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout { }
        context.command_count.should eq 0
        expect_raises(IndexError) { context.command(0) }
        expect_raises(IndexError) { context.command(-1) }
      end
    end
  end
end
