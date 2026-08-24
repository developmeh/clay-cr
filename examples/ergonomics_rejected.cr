# The three spellings burl #212 rejected, and the measurement that
# rejected each one.
#
#     nix develop -c crystal run examples/ergonomics_rejected.cr
#
# ADR-0001's 2026-08-23 amendment quotes the numbers this program prints.
# It exists so those numbers stay checkable rather than remembered: every
# claim in that amendment about a rejected spelling is a claim about
# behaviour, and behaviour is what changes under a version bump.
#
# Each candidate below is implemented far enough to lay out a real tree and
# no further. None of them is part of the shard, and none is required by
# anything -- deleting this file costs the ADR its evidence and costs the
# library nothing.
#
# The two surfaces judged are `examples/burl_pane_row.cr` and
# `examples/burl_settings_diff.cr`. This file uses the smallest tree that
# reproduces each failure, because a failure buried in 52 elements is a
# demonstration nobody checks.

require "../src/clay-cr"

RED  = ClayCR.color(255, 0, 0)
BLUE = ClayCR.color(0, 0, 255)
ROW  = ClayCR.color(20, 20, 20)
CTRL = ClayCR.color(40, 40, 40)

def rect(context : ClayCR::Context, label : String, index : Int = 0) : String
  wanted = ClayCR.id(label, index).id
  context.command_count.times do |i|
    command = context.command(i)
    next unless command.command_type == LibClay::RenderCommandType::Rectangle
    next unless command.id == wanted
    box = command.bounding_box
    return "(%.0f, %.0f) %.0fx%.0f" % [box.x, box.y, box.width, box.height]
  end
  "MISSING"
end

def rectangle_ids(context : ClayCR::Context) : Array(UInt32)
  ids = [] of UInt32
  context.command_count.times do |i|
    command = context.command(i)
    next unless command.command_type == LibClay::RenderCommandType::Rectangle
    ids << command.id
  end
  ids
end

# ===========================================================================
# 1. NESTED NAMEDTUPLE -- a misspelled key is silently ignored
# ===========================================================================
#
# ADR-0001 item 3's own sketch was `Clay.element(id: "Outer", layout:
# {padding: 16})`. Typed exactly, a NamedTuple parameter demands every key,
# so the only spelling that allows a partial tuple is an untyped one read
# with `layout[:key]?` -- and that is what swallows the typo.

module RejectedNamedTuple
  extend self

  def element(id : String? = nil, layout = NamedTuple.new, background : LibClay::Color? = nil, &) : Nil
    config = ClayCR.layout(
      width: layout[:width]? || LibClay::SizingAxis.new,
      height: layout[:height]? || LibClay::SizingAxis.new,
      padding: (all = layout[:padding]?) ? ClayCR.padding(all) : LibClay::Padding.new,
      child_gap: layout[:child_gap]? || 0,
      direction: layout[:direction]? || LibClay::LayoutDirection::LeftToRight,
    )
    ClayCR.element(ClayCR.declaration(
      id: id ? ClayCR.id(id) : LibClay::ElementId.new,
      layout: config,
      background_color: background || LibClay::Color.new)) { yield }
  end

  def element(id : String? = nil, layout = NamedTuple.new, background : LibClay::Color? = nil) : Nil
    element(id: id, layout: layout, background: background) { }
  end
end

puts "1. NESTED NAMEDTUPLE"
puts
puts "   spec/element_spec.cr's asserted tree: Outer padding 16, childGap 8,"
puts "   sizing FIT; A fixed 100x50, B fixed 60x40."
puts "   Correct: Outer (0, 0) 200x82   A (16, 16) 100x50   B (124, 16) 60x40"
puts

ClayCR::Context.open(width: 800, height: 600) do |context|
  context.measure_text { |_, _| LibClay::Dimensions.new(width: 0.0_f32, height: 0.0_f32) }
  context.layout do
    RejectedNamedTuple.element(id: "Outer", layout: {padding: 16, child_gap: 8}, background: RED) do
      RejectedNamedTuple.element(id: "A", layout: {width: ClayCR.fixed(100), height: ClayCR.fixed(50)}, background: BLUE)
      RejectedNamedTuple.element(id: "B", layout: {width: ClayCR.fixed(60), height: ClayCR.fixed(40)}, background: BLUE)
    end
  end
  puts "   child_gap: 8   Outer #{rect(context, "Outer")}   A #{rect(context, "A")}   B #{rect(context, "B")}"
end

ClayCR::Context.open(width: 800, height: 600) do |context|
  context.measure_text { |_, _| LibClay::Dimensions.new(width: 0.0_f32, height: 0.0_f32) }
  context.layout do
    # One character. Compiles. Runs. Reports nothing.
    RejectedNamedTuple.element(id: "Outer", layout: {padding: 16, chld_gap: 8}, background: RED) do
      RejectedNamedTuple.element(id: "A", layout: {width: ClayCR.fixed(100), height: ClayCR.fixed(50)}, background: BLUE)
      RejectedNamedTuple.element(id: "B", layout: {width: ClayCR.fixed(60), height: ClayCR.fixed(40)}, background: BLUE)
    end
  end
  puts "   chld_gap: 8    Outer #{rect(context, "Outer")}   A #{rect(context, "A")}   B #{rect(context, "B")}"
  puts "   errors: #{context.errors? ? context.errors.to_s : "none"}"
end

puts
puts "   8px, silently, from a one-character typo. At burl's MAX_DIFF_PIXELS=0"
puts "   that is every golden containing the surface."
puts
puts "   The chosen spelling, for comparison:"
puts "     ClayCR.element(chld_gap: 8) { }"
puts "     => Error: no overload matches 'ClayCR.element', chld_gap: Int32"
puts "        ...with every accepted parameter printed underneath."
puts

# ===========================================================================
# 2. BLOCK-CONFIGURED BUILDER -- configure cannot run before the children
# ===========================================================================
#
# A builder is not finished until its block returns, and the block is also
# where the children are. So `Clay__ConfigureOpenElementPtr` runs last.
#
# The geometry survives that, which is the trap: it is everything *else*
# configure does that does not. An anonymous element's id is
# `Clay__HashNumber(childIndex, parentElement->id)` (ext/clay.h:1757), and
# the parent's id is attached inside configure (:2115).

module RejectedBuilder
  extend self

  class Builder
    property id : String = ""
    property padding : Int32 = 0
    property child_gap : Int32 = 0
    property background : LibClay::Color = LibClay::Color.new
    property width : LibClay::SizingAxis = LibClay::SizingAxis.new
    property height : LibClay::SizingAxis = LibClay::SizingAxis.new
  end

  def element(&) : Nil
    builder = Builder.new
    LibClay.open_element
    begin
      yield builder
      declaration = ClayCR.declaration(
        id: builder.id.empty? ? LibClay::ElementId.new : ClayCR.id(builder.id),
        layout: ClayCR.layout(width: builder.width, height: builder.height,
          padding: ClayCR.padding(builder.padding), child_gap: builder.child_gap),
        background_color: builder.background)
      configuration = declaration
      LibClay.configure_open_element_ptr(pointerof(configuration))
    ensure
      LibClay.close_element
    end
  end
end

puts "2. BLOCK-CONFIGURED BUILDER"
puts
puts "   The same asserted tree, built by a block-configured builder:"

ClayCR::Context.open(width: 800, height: 600) do |context|
  context.measure_text { |_, _| LibClay::Dimensions.new(width: 0.0_f32, height: 0.0_f32) }
  context.layout do
    RejectedBuilder.element do |outer|
      outer.id = "Outer"
      outer.padding = 16
      outer.child_gap = 8
      outer.background = RED

      RejectedBuilder.element do |a|
        a.id = "A"
        a.width = ClayCR.fixed(100)
        a.height = ClayCR.fixed(50)
        a.background = BLUE
      end
      RejectedBuilder.element do |b|
        b.id = "B"
        b.width = ClayCR.fixed(60)
        b.height = ClayCR.fixed(40)
        b.background = BLUE
      end
    end
  end
  puts "   geometry: Outer #{rect(context, "Outer")}   A #{rect(context, "A")}   B #{rect(context, "B")}"
  puts "   ...correct. Which is exactly why this one is dangerous."
end

puts
puts "   Now two named parents with one ANONYMOUS leaf each. The leaves'"
puts "   ids are hashed against their parent's id, and the parent has not"
puts "   got one yet."
puts

ClayCR::Context.open(width: 800, height: 600) do |context|
  context.measure_text { |_, _| LibClay::Dimensions.new(width: 0.0_f32, height: 0.0_f32) }
  context.layout do
    ClayCR.element(id: "P1", background: RED) { ClayCR.element(width: 100, height: 50, background: BLUE) }
    ClayCR.element(id: "P2", background: RED) { ClayCR.element(width: 100, height: 50, background: BLUE) }
  end
  ids = rectangle_ids(context)
  puts "   chosen spelling: ids #{ids}"
  puts "                    distinct: #{ids.uniq.size == ids.size}, errors: #{context.errors? ? context.errors.to_s : "none"}"
end

ClayCR::Context.open(width: 800, height: 600) do |context|
  context.measure_text { |_, _| LibClay::Dimensions.new(width: 0.0_f32, height: 0.0_f32) }
  context.layout do
    RejectedBuilder.element do |p|
      p.id = "P1"
      p.background = RED
      RejectedBuilder.element do |c|
        c.background = BLUE
        c.width = ClayCR.fixed(100)
        c.height = ClayCR.fixed(50)
      end
    end
    RejectedBuilder.element do |p|
      p.id = "P2"
      p.background = RED
      RejectedBuilder.element do |c|
        c.background = BLUE
        c.width = ClayCR.fixed(100)
        c.height = ClayCR.fixed(50)
      end
    end
  end
  ids = rectangle_ids(context)
  puts "   builder:         ids #{ids}"
  puts "                    distinct: #{ids.uniq.size == ids.size}, errors: #{context.errors? ? context.errors.to_s : "none"}"
end

puts
puts "   The two anonymous leaves collide. `clip` and `floating` have the"
puts "   same dependency -- both push onto stacks inside configure that the"
puts "   children are supposed to be inside. spec/sugar_spec.cr asserts the"
puts "   id property so reintroducing this fails there, not in a golden."
puts
puts "   (The chained builder -- ClayCR.build.id(..).width(..) handed to"
puts "   element -- is NOT disqualified: it never opens anything, so the"
puts "   `ensure` is untouched, and it reproduced both burl surfaces"
puts "   exactly. It is rejected on cost: an object per element per frame,"
puts "   for the same information Crystal's named arguments already carry"
puts "   and already check.)"
puts

# ===========================================================================
# 3. MAPPED STRUCT -- whether a field assignment lands depends on how the
#    value was reached, and nothing at the write site says which
# ===========================================================================

module RejectedMappedStruct
  struct Layout
    property width : LibClay::SizingAxis = LibClay::SizingAxis.new
    property height : LibClay::SizingAxis = LibClay::SizingAxis.new
    property padding : LibClay::Padding = LibClay::Padding.new
    property child_align_y : LibClay::LayoutAlignmentY = LibClay::LayoutAlignmentY::Top
    property direction : LibClay::LayoutDirection = LibClay::LayoutDirection::LeftToRight

    def to_config : LibClay::LayoutConfig
      ClayCR.layout(width: @width, height: @height, padding: @padding,
        child_alignment_y: @child_align_y, direction: @direction)
    end
  end

  struct Decl
    property id : String? = nil
    property index : Int32 = 0
    property layout : Layout = Layout.new
    property background : LibClay::Color = LibClay::Color.new

    def to_declaration : LibClay::ElementDeclaration
      ClayCR.declaration(
        id: (label = @id) ? ClayCR.id(label, @index) : LibClay::ElementId.new,
        layout: @layout.to_config, background_color: @background)
    end
  end

  extend self

  def element(decl : Decl, &) : Nil
    ClayCR.element(decl.to_declaration) { yield }
  end

  def element(decl : Decl) : Nil
    ClayCR.element(decl.to_declaration) { }
  end
end

# The rule, measured rather than argued. `a.b.c = v` lands when every step
# of the path is a variable or a bare @ivar read, and is silently lost as
# soon as one step is a real method call.
puts "3. MAPPED STRUCT"
puts
puts "   Crystal's rule for `a.b.c = v`, measured:"

struct ProbeInner
  property n : Int32 = 0
end

struct ProbeOuter
  property inner : ProbeInner = ProbeInner.new
end

class ProbeHolder
  @outer = ProbeOuter.new

  def outer : ProbeOuter
    @outer
  end

  def outer_computed : ProbeOuter
    copy = @outer
    copy
  end
end

local = ProbeOuter.new
local.inner.n = 1
puts "     local variable                    -> #{local.inner.n == 1 ? "lands" : "LOST"}"

holder = ProbeHolder.new
holder.outer.inner.n = 1
puts "     getter that is a bare @ivar       -> #{holder.outer.inner.n == 1 ? "lands" : "LOST"}"

holder2 = ProbeHolder.new
holder2.outer_computed.inner.n = 1
puts "     getter that is anything more      -> #{holder2.outer_computed.inner.n == 1 ? "lands" : "LOST"}"

array = [ProbeOuter.new]
array[0].inner.n = 1
puts "     Array or Hash element             -> #{array[0].inner.n == 1 ? "lands" : "LOST"}"

def probe_mutate(value : ProbeOuter)
  value.inner.n = 1
end

argument = ProbeOuter.new
probe_mutate(argument)
puts "     struct received as a parameter    -> #{argument.inner.n == 1 ? "lands" : "LOST"}"

puts
puts "   Now burl's settings panel, with the two helpers a real caller"
puts "   writes: an array of row templates, and a centre! that applies the"
puts "   shared alignment. Both are on the losing side of that rule."
puts

CHECKBOX_ROWS = {4, 6}

def centre!(decl : RejectedMappedStruct::Decl) : Nil
  decl.layout.child_align_y = LibClay::LayoutAlignmentY::Center
end

row_template = [] of RejectedMappedStruct::Decl
7.times do |row|
  decl = RejectedMappedStruct::Decl.new
  decl.id = "Row"
  decl.index = row
  decl.background = ROW
  row_template << decl
end
7.times do |row|
  row_template[row].layout.width = ClayCR.fixed(300)
  row_template[row].layout.height = ClayCR.fixed(26)
end

ClayCR::Context.open(width: 1024, height: 768) do |context|
  context.measure_text { |_, _| LibClay::Dimensions.new(width: 0.0_f32, height: 0.0_f32) }
  context.layout do
    root = RejectedMappedStruct::Decl.new
    root.id = "Root"
    root.layout.padding = ClayCR.padding(left: 40, right: 0, top: 60, bottom: 0)
    root.layout.width = ClayCR.fixed(1024)
    root.layout.height = ClayCR.fixed(768)

    RejectedMappedStruct.element(root) do
      panel = RejectedMappedStruct::Decl.new
      panel.id = "Panel"
      panel.layout.width = ClayCR.fixed(300)
      panel.layout.height = ClayCR.fixed(7 * 26)
      panel.layout.direction = LibClay::LayoutDirection::TopToBottom

      RejectedMappedStruct.element(panel) do
        7.times do |row|
          decl = row_template[row]
          centre!(decl)

          RejectedMappedStruct.element(decl) do
            label = RejectedMappedStruct::Decl.new
            label.id = "Label"
            label.index = row
            label.layout.width = ClayCR.fixed(150)
            label.layout.height = ClayCR.fixed(26)
            RejectedMappedStruct.element(label)

            control = RejectedMappedStruct::Decl.new
            control.id = "Control"
            control.index = row
            control.background = CTRL
            control.layout.width = ClayCR.fixed(CHECKBOX_ROWS.includes?(row) ? 22 : 140)
            control.layout.height = ClayCR.fixed(22)
            RejectedMappedStruct.element(control)
          end
        end
      end
    end
  end

  differing = 0
  puts "   %-12s %-22s %-22s" % ["control", "burl (and candidate A)", "mapped struct"]
  7.times do |row|
    width = CHECKBOX_ROWS.includes?(row) ? 22 : 140
    want = "(190, %d) %dx22" % [60 + row * 26 + 2, width]
    got = rect(context, "Control", row).sub(".0", "")
    got = "(%d, %d) %dx%d" % [190, 0, 0, 0] if got == "MISSING"
    differing += 1 unless want.gsub(" ", "") == got.gsub(" ", "").gsub(".0", "")
    puts "   %-12s %-22s %-22s" % ["row #{row}", want, got]
  end
  puts
  puts "   controls differing: #{differing} of 7"
  puts "   errors: #{context.errors? ? context.errors.to_s : "none"}"
end

puts
puts "   Every control two pixels high, no error, no warning -- because"
puts "   `centre!` received a copy and `row_template[row]` returned one."
puts "   The correct-by-construction version assigns whole structs, which"
puts "   is ClayCR.layout(...) -- the transliteration this candidate was"
puts "   supposed to improve on."
