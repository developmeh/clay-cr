require "./spec_helper"
require "../src/clay-cr"

# The ergonomics layer, asserted against the layer it sits on.
#
# The point of nearly every example here is **equivalence**: the sugar must
# produce the identical `Clay_ElementDeclaration`, and therefore the
# identical frame, as the transliterated spelling underneath it. A sugar
# that quietly means something slightly different is worse than no sugar,
# because the transliteration is what the struct-layout assertions were
# established against.
#
# The exceptions are the last two describes, and they are the ones that
# would catch a *redesign* rather than a typo:
#
#   - the `ensure`-close still balances the element stack, which is the
#     property ADR-0001 names non-negotiable (v0.14 runs no balance check, so
#     an escaped open is a silently wrong frame);
#   - configure still runs before any child is opened, which is what keeps
#     anonymous child ids distinct. A deferred-configure design -- the
#     block-configured builder ADR-0001 rejected -- passes every geometry
#     example above and fails that one.
#
# No display, no GPU (ADR-0001's decision driver).
private alias RectTuple = Tuple(Float32, Float32, Float32, Float32)

private def rectangle(context : ClayCR::Context, label : String, index : Int = 0) : RectTuple
  wanted = ClayCR.id(label, index).id
  context.command_count.times do |command_index|
    command = context.command(command_index)
    next unless command.command_type == LibClay::RenderCommandType::Rectangle
    next unless command.id == wanted
    found = command.bounding_box
    return {found.x, found.y, found.width, found.height}
  end
  raise "no rectangle render command with id #{label.inspect}/#{index} among #{context.command_count} commands"
end

private def box(x, y, width, height) : RectTuple
  {x.to_f32, y.to_f32, width.to_f32, height.to_f32}
end

# Every rectangle command's id, in emission order.
private def rectangle_ids(context : ClayCR::Context) : Array(UInt32)
  ids = [] of UInt32
  context.command_count.times do |index|
    command = context.command(index)
    next unless command.command_type == LibClay::RenderCommandType::Rectangle
    ids << command.id
  end
  ids
end

private RED  = ClayCR.color(255, 0, 0)
private BLUE = ClayCR.color(0, 0, 255)

describe "ClayCR.element, keyword form" do
  describe "equivalence with the transliteration" do
    # element_spec's first example, in the sugar. Same numbers, computed by
    # hand from Clay__CloseElement (ext/clay.h:1815-1836):
    #   Outer.width  = 16 + 100 + 8 + 60 + 16 = 200
    #   Outer.height = max(50, 40) + 16 + 16   =  82
    it "lays out the transliteration's own example identically" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(id: "Outer", padding: 16, child_gap: 8, background: RED) do
            ClayCR.element(id: "A", width: 100, height: 50, background: BLUE)
            ClayCR.element(id: "B", width: 60, height: 40, background: BLUE)
          end
        end

        context.errors.should be_empty
        rectangle(context, "Outer").should eq box(0, 0, 200, 82)
        rectangle(context, "A").should eq box(16, 16, 100, 50)
        rectangle(context, "B").should eq box(124, 16, 60, 40)
      end
    end

    # The same tree written both ways in one process, so the assertion is
    # "these agree" rather than "both match a number I typed twice".
    it "produces the same rectangles as the declaration form, tree for tree" do
      sugar = {} of String => RectTuple
      raw = {} of String => RectTuple

      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(id: "Outer", padding: 12, child_gap: 6,
            direction: :top_to_bottom, child_align_x: :center, background: RED) do
            ClayCR.element(id: "A", width: 100, height: 50, background: BLUE)
            ClayCR.element(id: "B", width: 60, height: 40, background: BLUE)
          end
        end
        context.errors.should be_empty
        %w[Outer A B].each { |label| sugar[label] = rectangle(context, label) }
      end

      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(ClayCR.declaration(
            id: ClayCR.id("Outer"),
            layout: ClayCR.layout(
              padding: ClayCR.padding(12),
              child_gap: 6,
              direction: LibClay::LayoutDirection::TopToBottom,
              child_alignment_x: LibClay::LayoutAlignmentX::Center,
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
        context.errors.should be_empty
        %w[Outer A B].each { |label| raw[label] = rectangle(context, label) }
      end

      sugar.should eq raw
    end

    # `ClayCR.element { }` and `ClayCR.text("Hello")` predate this layer and
    # resolve to the transliterated overloads. Asserted because code written
    # against the transliteration already exists: adding overloads must not
    # move an existing call site.
    it "leaves the pre-existing no-argument spellings alone" do
      ClayCR::Context.open(800, 600) do |context|
        context.measure_text do |slice, config|
          LibClay::Dimensions.new(width: (slice.size * config.font_size).to_f32,
            height: config.font_size.to_f32)
        end
        context.layout { ClayCR.element { ClayCR.text("Hello") } }
        context.errors.should be_empty
        context.command_count.should be > 0
      end
    end
  end

  describe "the coercions" do
    it "reads a bare number as CLAY_SIZING_FIXED" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(id: "Bare", width: 100, height: 50, background: RED)
          ClayCR.element(id: "Spelled", width: ClayCR.fixed(100), height: ClayCR.fixed(50), background: RED)
        end
        # Siblings, so the origins differ by design; it is the dimensions
        # the coercion is responsible for.
        bare = rectangle(context, "Bare")
        spelled = rectangle(context, "Spelled")
        {bare[2], bare[3]}.should eq({spelled[2], spelled[3]})
        bare.should eq box(0, 0, 100, 50)
        spelled.should eq box(100, 0, 100, 50)
      end
    end

    it "reads a bare number as CLAY_PADDING_ALL" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(id: "Outer", padding: 16, background: RED) do
            ClayCR.element(id: "Inner", width: 20, height: 20, background: BLUE)
          end
        end
        rectangle(context, "Outer").should eq box(0, 0, 52, 52)
        rectangle(context, "Inner").should eq box(16, 16, 20, 20)
      end
    end

    # A zeroed `Clay_SizingAxis` is FIT with an unset max, which Clay reads
    # as unbounded (ext/clay.h:1864) -- *not* zero-sized. Omitting `width:`
    # has to mean that and not "0 wide".
    it "reads an omitted axis as fit-to-content, not as zero" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(id: "Outer", background: RED) do
            ClayCR.element(id: "Inner", width: 70, height: 30, background: BLUE)
          end
        end
        rectangle(context, "Outer").should eq box(0, 0, 70, 30)
      end
    end

    it "takes an ElementId as readily as a label, for the CLAY_IDI case" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(id: "Row", index: 1, width: 40, height: 10, background: RED)
          ClayCR.element(id: ClayCR.id("Row", 2), width: 40, height: 10, background: RED)
        end
        rectangle(context, "Row", 1).should eq box(0, 0, 40, 10)
        rectangle(context, "Row", 2).should eq box(40, 0, 40, 10)
      end
    end

    # An element with alpha 0 emits no rectangle at all
    # (Clay__ConfigureOpenElementPtr, ext/clay.h:2041), which is what makes
    # `ClayCR.element(width: 20)` usable as a spacer -- it occupies space
    # and produces nothing to filter out of the command list.
    # `examples/pane_row.cr` uses exactly this for the gutter beside its
    # fixed right-hand column.
    it "emits no rectangle for an element with no background" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(id: "Left", width: 10, height: 10, background: RED)
          ClayCR.element(id: "Spacer", width: 20, height: 10)
          ClayCR.element(id: "Right", width: 10, height: 10, background: RED)
        end
        rectangle(context, "Right").should eq box(30, 0, 10, 10)
        rectangle_ids(context).size.should eq 2
      end
    end
  end

  describe "symbols reaching the enums" do
    it "stacks children when direction is :top_to_bottom" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(id: "Column", direction: :top_to_bottom, background: RED) do
            ClayCR.element(id: "A", width: 40, height: 10, background: BLUE)
            ClayCR.element(id: "B", width: 40, height: 10, background: BLUE)
          end
        end
        rectangle(context, "B").should eq box(0, 10, 40, 10)
      end
    end

    # `examples/settings_form.cr` centres its controls with `child_align_y:
    # :center`, and that one argument is the whole reason its geometry
    # reproduces. A symbol that reached the wrong member would put every
    # control at the top of its row.
    it "centres a child on the cross axis when child_align_y is :center" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(id: "Row", width: 100, height: 26, child_align_y: :center, background: RED) do
            ClayCR.element(id: "Control", width: 40, height: 22, background: BLUE)
          end
        end
        rectangle(context, "Control").should eq box(0, 2, 40, 22)
      end
    end
  end

  describe "the leaf form" do
    it "closes the element, so what follows is a sibling and not a child" do
      ClayCR::Context.open(800, 600) do |context|
        context.layout do
          ClayCR.element(id: "Outer", child_gap: 4, background: RED) do
            ClayCR.element(id: "A", width: 30, height: 10, background: BLUE)
            ClayCR.element(id: "B", width: 30, height: 10, background: BLUE)
          end
        end
        # Siblings: B is 30 + 4 to the right of A. A child would be at A's
        # origin and Outer would be 30 wide rather than 64.
        rectangle(context, "B").should eq box(34, 0, 30, 10)
        rectangle(context, "Outer").should eq box(0, 0, 64, 10)
      end
    end
  end
end

describe "ClayCR.text, keyword form" do
  it "produces the same measurement as the config form" do
    sugar = 0.0_f32
    raw = 0.0_f32

    ClayCR::Context.open(800, 600) do |context|
      context.measure_text do |slice, config|
        LibClay::Dimensions.new(width: (slice.size * config.font_size).to_f32,
          height: config.font_size.to_f32)
      end
      context.layout do
        ClayCR.element(id: "Box", background: RED) { ClayCR.text("ABC", font_size: 10) }
      end
      sugar = rectangle(context, "Box")[2]
    end

    ClayCR::Context.open(800, 600) do |context|
      context.measure_text do |slice, config|
        LibClay::Dimensions.new(width: (slice.size * config.font_size).to_f32,
          height: config.font_size.to_f32)
      end
      context.layout do
        ClayCR.element(ClayCR.declaration(id: ClayCR.id("Box"), background_color: RED)) do
          ClayCR.text("ABC", ClayCR::Text.config(font_size: 10))
        end
      end
      raw = rectangle(context, "Box")[2]
    end

    sugar.should eq raw
    sugar.should eq 30.0_f32
  end

  # ADR-0001 item 5's correction: Clay never copies text, so the buffer must
  # stay reachable until Clay_EndLayout returns. An interpolated string has
  # no other referent -- the sugar must forward to the retaining overload
  # rather than build its own Clay_String.
  it "retains an interpolated string for the frame" do
    ClayCR::Context.open(800, 600) do |context|
      context.measure_text do |slice, config|
        LibClay::Dimensions.new(width: (slice.size * config.font_size).to_f32,
          height: config.font_size.to_f32)
      end
      context.layout do
        3.times { |index| ClayCR.element { ClayCR.text("Row #{index}", font_size: 10) } }
        # Three bodies plus the three ids the elements did not ask for.
        context.retained_count.should eq 3
      end
      # Cleared at the end of the frame, not leaked across frames.
      context.retained_count.should eq 0
    end
  end
end

describe "what the sugar must not change" do
  # ADR-0001's non-negotiable. Identical in shape to element_spec's assertion,
  # against the sugar, because the sugar is what a caller will actually
  # write: raise inside a nested block, catch it *inside the same frame*,
  # and check that the next element is the open element's sibling and not
  # its child.
  #
  # If this ever fails, the frame is not merely missing an element -- v0.14
  # performs no open/close balance check at all, so the whole remainder of
  # the tree has silently moved one level deeper.
  it "closes an element whose block raised, in ensure" do
    ClayCR::Context.open(800, 600) do |context|
      context.layout do
        ClayCR.element(id: "Outer", child_gap: 4, background: RED) do
          begin
            ClayCR.element(id: "Boom", width: 30, height: 10, background: BLUE) do
              raise ArgumentError.new("from inside")
            end
          rescue ArgumentError
          end

          ClayCR.element(id: "After", width: 30, height: 10, background: BLUE)
        end
      end

      # A sibling of Boom, so 30 + 4 to its right. If the close had been a
      # trailing call rather than an `ensure`, Boom would still be open and
      # After would be its child at (0, 0).
      rectangle(context, "After").should eq box(34, 0, 30, 10)
      rectangle(context, "Outer").should eq box(0, 0, 64, 10)
    end
  end

  # The property that rejected the block-configured builder, asserted so
  # that reintroducing one fails here rather than in a consumer's golden
  # images.
  #
  # An anonymous element's id is `Clay__HashNumber(childIndex, parent->id)`
  # (ext/clay.h:1757), and the parent's id is attached during
  # `Clay__ConfigureOpenElementPtr` (:2115). Configure the parent *after*
  # its children -- the only order a builder filled by a block allows --
  # and every anonymous child is hashed against a parent id of 0, so the
  # first anonymous child of every parent collides with the next.
  #
  # Measured, on the candidate: the two leaves below came back with the
  # same id and Clay reported ErrorType::DuplicateId, while the geometry
  # was correct. Geometry alone would not have caught it.
  it "configures a parent before opening its children, so anonymous ids stay distinct" do
    ClayCR::Context.open(800, 600) do |context|
      context.layout do
        ClayCR.element(id: "P1", background: RED) do
          ClayCR.element(width: 100, height: 50, background: BLUE)
        end
        ClayCR.element(id: "P2", background: RED) do
          ClayCR.element(width: 100, height: 50, background: BLUE)
        end
      end

      context.error?(LibClay::ErrorType::DuplicateId).should be_false
      ids = rectangle_ids(context)
      ids.size.should eq 4
      ids.uniq.size.should eq 4
    end
  end
end
