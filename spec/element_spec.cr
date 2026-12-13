require "./spec_helper"
require "../src/clay-cr/element"

# ADR-0001 item 3 -- element nesting as a Crystal block, closing in `ensure`.
#
# Everything here runs a real frame through the real C library and asserts
# **numbers computed by hand**, because the failure mode item 3 exists to
# prevent is a layout that is quietly wrong rather than one that crashes. A
# spec that only checked "three commands came back" would pass for an
# unbalanced frame too.
#
# No display, no GPU, no window: layout is arithmetic (a decision driver in
# ADR-0001).
private alias RectTuple = Tuple(Float32, Float32, Float32, Float32)

# The bounding box of the rectangle command Clay emitted for `label`, as
# {x, y, width, height}. A tuple rather than the `Clay_BoundingBox` itself,
# so a mismatch prints all four numbers.
private def rectangle(context : ClayCR::Context, label : String) : RectTuple
  wanted = ClayCR.id(label).id
  context.command_count.times do |index|
    command = context.command(index)
    next unless command.command_type == LibClay::RenderCommandType::Rectangle
    next unless command.id == wanted
    found = command.bounding_box
    return {found.x, found.y, found.width, found.height}
  end
  raise "no rectangle render command with id #{label.inspect} (#{wanted}) among #{context.command_count} commands"
end

private def box(x, y, width, height) : RectTuple
  {x.to_f32, y.to_f32, width.to_f32, height.to_f32}
end

private RED  = ClayCR.color(255, 0, 0)
private BLUE = ClayCR.color(0, 0, 255)

describe "ClayCR.element" do
  describe "geometry" do
    # Outer: padding 16 on all sides, childGap 8, left-to-right, sizing FIT.
    #   A: fixed 100x50   B: fixed 60x40
    #
    # By hand, from `Clay__CloseElement` (ext/clay.h:1815-1836):
    #   Outer.width  = 16 + 100 + 8 + 60 + 16 = 200
    #   Outer.height = max(50, 40) + 16 + 16   =  82
    #   A at (0+16, 0+16); B at (16+100+8, 16) = (124, 16)
    it "lays out two nested boxes with padding and childGap" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(ClayCR.declaration(
            id: ClayCR.id("Outer"),
            layout: ClayCR.layout(padding: ClayCR.padding(16), child_gap: 8),
            background_color: RED,
          )) do
            ClayCR.element(ClayCR.declaration(
              id: ClayCR.id("A"),
              layout: ClayCR.layout(width: ClayCR::Sizing.fixed(100), height: ClayCR::Sizing.fixed(50)),
              background_color: BLUE,
            )) { }

            ClayCR.element(ClayCR.declaration(
              id: ClayCR.id("B"),
              layout: ClayCR.layout(width: ClayCR::Sizing.fixed(60), height: ClayCR::Sizing.fixed(40)),
              background_color: BLUE,
            )) { }
          end
        end

        context.errors.should be_empty
        rectangle(context, "Outer").should eq box(0, 0, 200, 82)
        rectangle(context, "A").should eq box(16, 16, 100, 50)
        rectangle(context, "B").should eq box(124, 16, 60, 40)
      end
    end

    # Same two children, stacked. padding 10, childGap 4.
    #   Outer.width  = 10 + max(100, 60) + 10       = 120
    #   Outer.height = 10 + 50 + 4 + 40 + 10        = 114
    #   B.y = 10 + 50 + 4 = 64
    it "lays them out top-to-bottom with the same arithmetic on the other axis" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(ClayCR.declaration(
            id: ClayCR.id("Outer"),
            layout: ClayCR.layout(
              padding: ClayCR.padding(10),
              child_gap: 4,
              direction: LibClay::LayoutDirection::TopToBottom,
            ),
            background_color: RED,
          )) do
            ClayCR.element(ClayCR.declaration(
              id: ClayCR.id("A"),
              layout: ClayCR.layout(width: ClayCR::Sizing.fixed(100), height: ClayCR::Sizing.fixed(50)),
              background_color: BLUE,
            )) { }

            ClayCR.element(ClayCR.declaration(
              id: ClayCR.id("B"),
              layout: ClayCR.layout(width: ClayCR::Sizing.fixed(60), height: ClayCR::Sizing.fixed(40)),
              background_color: BLUE,
            )) { }
          end
        end

        rectangle(context, "Outer").should eq box(0, 0, 120, 114)
        rectangle(context, "A").should eq box(10, 10, 100, 50)
        rectangle(context, "B").should eq box(10, 64, 60, 40)
      end
    end

    it "gives a GROW child the whole root, so SetLayoutDimensions is observable" do
      ClayCR::Context.open(800, 600) do |context|
        build = -> do
          context.layout do
            ClayCR.element(ClayCR.declaration(
              id: ClayCR.id("Fill"),
              layout: ClayCR.layout(width: ClayCR::Sizing.grow, height: ClayCR::Sizing.grow),
              background_color: RED,
            )) { }
          end
        end

        build.call
        rectangle(context, "Fill").should eq box(0, 0, 800, 600)

        context.resize(1024, 400)
        build.call
        rectangle(context, "Fill").should eq box(0, 0, 1024, 400)
      end
    end

    it "puts the element's own hashed id on its render command" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(ClayCR.declaration(id: ClayCR.id("Solo"), background_color: RED)) { }
        end

        context.command_count.should eq 1
        context.command(0).id.should eq ClayCR.id("Solo").id
        context.command(0).command_type.should eq LibClay::RenderCommandType::Rectangle
      end
    end

    it "emits no rectangle for an element with alpha 0" do
      # Clay__ConfigureOpenElementPtr only attaches a background when a > 0.
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(ClayCR.declaration(
            id: ClayCR.id("Invisible"),
            background_color: ClayCR.color(255, 0, 0, 0),
          )) { }
        end
        context.command_count.should eq 0
      end
    end
  end

  # This is the point of item 3, and it is the assertion the ADR's correction
  # makes load-bearing: at v0.14 `Clay_EndLayout` performs **no** balance
  # check, so an element left open by a raise produces no diagnostic at all.
  # The subtree that should be its sibling silently becomes its child.
  describe "closing in ensure" do
    it "keeps the next element a sibling after a raise inside a block" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(ClayCR.declaration(
            id: ClayCR.id("Outer"),
            background_color: RED,
          )) do
            begin
              ClayCR.element(ClayCR.declaration(
                id: ClayCR.id("Raiser"),
                layout: ClayCR.layout(width: ClayCR::Sizing.fixed(60), height: ClayCR::Sizing.fixed(40)),
                background_color: BLUE,
              )) do
                raise "boom, mid-layout"
              end
            rescue error
              error.message.should eq "boom, mid-layout"
            end

            ClayCR.element(ClayCR.declaration(
              id: ClayCR.id("After"),
              layout: ClayCR.layout(width: ClayCR::Sizing.fixed(30), height: ClayCR::Sizing.fixed(20)),
              background_color: BLUE,
            )) { }
          end
        end

        # Siblings, left to right, no padding and no gap:
        #   Raiser at x=0 (60 wide), After at x=60.
        # Nested instead -- which is what a trailing close would produce --
        # After would start at x=0 and Outer would be 60 wide, not 90.
        rectangle(context, "Raiser").should eq box(0, 0, 60, 40)
        rectangle(context, "After").should eq box(60, 0, 30, 20)
        rectangle(context, "Outer").should eq box(0, 0, 90, 40)
      end
    end

    it "leaves the next frame correct when the raise escapes the frame entirely" do
      ClayCR::Context.open(800, 600) do |context|
        expect_raises(Exception, "escaped") do
          context.layout do
            ClayCR.element(ClayCR.declaration(id: ClayCR.id("Outer"), background_color: RED)) do
              ClayCR.element(ClayCR.declaration(id: ClayCR.id("A"), background_color: BLUE)) do
                raise "escaped"
              end
            end
          end
        end

        context.in_layout?.should be_false

        # The exact same frame as the first geometry example, and the exact
        # same numbers.
        context.layout do
          ClayCR.element(ClayCR.declaration(
            id: ClayCR.id("Outer"),
            layout: ClayCR.layout(padding: ClayCR.padding(16), child_gap: 8),
            background_color: RED,
          )) do
            ClayCR.element(ClayCR.declaration(
              id: ClayCR.id("A"),
              layout: ClayCR.layout(width: ClayCR::Sizing.fixed(100), height: ClayCR::Sizing.fixed(50)),
              background_color: BLUE,
            )) { }

            ClayCR.element(ClayCR.declaration(
              id: ClayCR.id("B"),
              layout: ClayCR.layout(width: ClayCR::Sizing.fixed(60), height: ClayCR::Sizing.fixed(40)),
              background_color: BLUE,
            )) { }
          end
        end

        rectangle(context, "Outer").should eq box(0, 0, 200, 82)
        rectangle(context, "A").should eq box(16, 16, 100, 50)
        rectangle(context, "B").should eq box(124, 16, 60, 40)
      end
    end

    it "propagates the exception rather than swallowing it" do
      ClayCR::Context.open(800, 600) do |context|
        expect_raises(ArgumentError, "from inside") do
          context.layout do
            ClayCR.element { raise ArgumentError.new("from inside") }
          end
        end
      end
    end
  end

  describe "value constructors" do
    it "transliterates CLAY_SIZING_FIXED" do
      axis = ClayCR::Sizing.fixed(120)
      axis.sizing_type.should eq LibClay::SizingType::Fixed
      axis.size.min_max.min.should eq 120.0
      axis.size.min_max.max.should eq 120.0
    end

    it "transliterates CLAY_SIZING_GROW's unbounded default" do
      # A max of 0 is Clay's "unset"; it substitutes CLAY__MAXFLOAT at
      # ext/clay.h:1864 rather than clamping to zero.
      axis = ClayCR::Sizing.grow
      axis.sizing_type.should eq LibClay::SizingType::Grow
      axis.size.min_max.max.should eq 0.0
    end

    it "transliterates CLAY_PADDING_ALL" do
      value = ClayCR.padding(7)
      {value.left, value.right, value.top, value.bottom}.should eq({7_u16, 7_u16, 7_u16, 7_u16})
    end

    it "hashes ids the way CLAY_ID does, contents not pointer" do
      # Same characters, different Crystal String objects.
      first = ClayCR.id("Duplicate")
      second = ClayCR.id(String.build { |io| io << "Dup" << "licate" })
      second.id.should eq first.id
      first.id.should_not eq ClayCR.id("Different").id
    end

    it "offsets ids the way CLAY_IDI does" do
      ClayCR.id("Row", 1).id.should_not eq ClayCR.id("Row", 2).id
      ClayCR.id("Row", 3).offset.should eq 3_u32
    end
  end

  describe "with no live context" do
    # `Clay__OpenElement` and `Clay__OpenTextElement` dereference
    # `Clay__currentContext` without a null check, so before this was
    # guarded the two calls below were a segfault, not a failing example.
    it "raises from element instead of reaching Clay" do
      ClayCR::Context.current.should be_nil
      expect_raises(ClayCR::Context::NotCurrent) do
        ClayCR.element(id: "Orphan", width: 10, height: 10)
      end
    end

    it "raises from text instead of reaching Clay" do
      ClayCR::Context.current.should be_nil
      expect_raises(ClayCR::Context::NotCurrent) do
        ClayCR.text("orphan")
      end
    end

    it "raises after the only context has been freed" do
      context = ClayCR::Context.new(100, 100)
      context.free
      expect_raises(ClayCR::Context::NotCurrent) do
        ClayCR.element { }
      end
    end
  end
end
