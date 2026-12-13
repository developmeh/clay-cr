# The ergonomics layer ADR-0001 deferred, chosen against real call sites.
#
# ADR-0001's "deferred, deliberately" listed three candidates -- NamedTuple
# vs builder vs mapped struct -- and said to decide "after the spike, when
# there is a real call site to judge against". All three were written
# against the two application surfaces in `examples/` (`pane_row.cr` and
# `settings_form.cr`), and the ADR's sixth dated block records what the
# other two did. This file is the one that won:
# **flattened keyword arguments, checked by the compiler, on top of the
# transliteration rather than instead of it.**
#
#     ClayCR.element(id: "Panel", width: 300, height: 182,
#                    direction: :top_to_bottom, background: PANEL) do
#       ClayCR.element(id: "Row", index: row, width: 300, height: 26,
#                      child_align_y: :center) do
#         ClayCR.element(id: "Label", index: row, width: 150, height: 26)
#       end
#     end
#
# ## Three properties, and each was a rejection criterion for the other two
#
# **The control flow is unchanged.** Every method here ends by calling
# `ClayCR.element(declaration) { ... }` in `element.cr`, so open, configure,
# yield and the `ensure`-close are the *same code*, not a re-implementation
# of it. That is the disqualifier the ADR names as non-negotiable: v0.14
# runs no open/close balance check, so a spelling that can leak an open
# element produces a silently wrong frame or a segfault inside
# `Clay__SizeContainersAlongAxis`. This spelling cannot leak one, for the
# structural reason that it never opens an element itself. There is no
# public `open`/`close` pair to get wrong, and adding one is what a builder
# would have required.
#
# **A typo is a compile error, with the accepted spelling printed.**
# Crystal checks named arguments against the signature, so `chld_gap: 8` is
# rejected at compile time and the message lists every parameter that *is*
# accepted. Enum-valued arguments get the same treatment for free: Crystal
# autocasts a symbol literal to an enum member, so `direction: :top_to_bttom`
# is `Error: no overload matches` rather than a silently-default frame.
# Measured, not assumed -- both messages are quoted in the ADR block.
#
# **Nothing here changes a signature that already existed.** Every method
# below is a new overload; `element(declaration)` and `text(string, config)`
# keep their defaults and their behaviour. `ClayCR.element { }` and
# `ClayCR.text("Hello")` still resolve to the transliterated overloads, and
# would build identical declarations if they resolved here instead. That is
# deliberate: code written against the transliteration keeps compiling and
# keeps meaning the same thing.
#
# ## Where the sugar stops
#
# The flattened arguments cover `id`, `layout` and `backgroundColor` --
# the fields the two example surfaces actually set. The other six config
# structs (`clip`, `border`, `floating`, `image`, `aspectRatio`, `custom`) are
# forwarded **as their `LibClay` structs**, not flattened, because
# flattening them collides: `border` has a `width` and so does `sizing`,
# and one `width:` argument meaning two things is precisely the
# silently-wrong-frame class this layer is supposed to close. Anything
# more exotic than that spells the declaration out with
# `ClayCR.declaration`, which still works and is still the layer
# underneath.
#
# ## The naming, and the one place it deviates on purpose
#
# `background` is `backgroundColor`, `direction` is `layoutDirection`,
# `width`/`height` are `sizing.width`/`sizing.height`. Those are
# abbreviations of one obvious thing.
#
# `child_align_x` / `child_align_y` are **not** abbreviated to `align_x` /
# `align_y`, and that is the deviation worth its four characters. Clay's
# `childAlignment` aligns an element's *children* inside it, not the
# element inside its parent. `align_y: :center` on a row reads like "centre
# this row", which is the wrong half of the relationship -- and getting it
# wrong is a layout that is quietly off rather than one that fails. Reading
# correctly beats reading short.
require "./element"

module ClayCR
  extend self

  # `CLAY_SIZING_*` at the top level, so a call site reads `width: grow`
  # rather than `width: ClayCR::Sizing.grow`.
  #
  # These are one-line delegations and exist for the call site's sake only.
  # `Sizing` remains the home of the actual construction: this file adds
  # spelling, never behaviour.
  def fixed(size : Number) : LibClay::SizingAxis
    Sizing.fixed(size)
  end

  def grow(min : Number = 0, max : Number = 0) : LibClay::SizingAxis
    Sizing.grow(min, max)
  end

  def fit(min : Number = 0, max : Number = 0) : LibClay::SizingAxis
    Sizing.fit(min, max)
  end

  # 0..1, not 0..100 -- see `Sizing.percent`.
  def percent(fraction : Number) : LibClay::SizingAxis
    Sizing.percent(fraction)
  end

  # Open an element, configure it from flattened keyword arguments, run the
  # block as its children, close it in `ensure`.
  #
  # The body is a single call into `ClayCR.element(declaration)`. That is
  # the whole safety argument for this layer and it is one line long.
  #
  # **This signature and the block-less one below it must stay in step.** A
  # parameter added to one and not the other is not a silent drop -- the
  # leaf call site fails to compile with "no overload matches", which lists
  # both -- but it is a confusing five minutes, so add to both.
  def element(
    *,
    id : String | LibClay::ElementId | Nil = nil,
    index : Int = 0,
    width : LibClay::SizingAxis | Number | Nil = nil,
    height : LibClay::SizingAxis | Number | Nil = nil,
    padding : LibClay::Padding | Number | Nil = nil,
    child_gap : Number = 0,
    child_align_x : LibClay::LayoutAlignmentX = :left,
    child_align_y : LibClay::LayoutAlignmentY = :top,
    direction : LibClay::LayoutDirection = :left_to_right,
    background : LibClay::Color | Nil = nil,
    corner_radius : LibClay::CornerRadius | Number | Nil = nil,
    clip : LibClay::ClipElementConfig = LibClay::ClipElementConfig.new,
    border : LibClay::BorderElementConfig = LibClay::BorderElementConfig.new,
    floating : LibClay::FloatingElementConfig = LibClay::FloatingElementConfig.new,
    image : LibClay::ImageElementConfig = LibClay::ImageElementConfig.new,
    aspect_ratio : LibClay::AspectRatioElementConfig = LibClay::AspectRatioElementConfig.new,
    custom : LibClay::CustomElementConfig = LibClay::CustomElementConfig.new,
    user_data : Void* = Pointer(Void).null,
    &
  ) : Nil
    element(declaration(
      id: to_element_id(id, index),
      layout: layout(
        width: to_sizing(width),
        height: to_sizing(height),
        padding: to_padding(padding),
        child_gap: child_gap,
        child_alignment_x: child_align_x,
        child_alignment_y: child_align_y,
        direction: direction,
      ),
      background_color: background || LibClay::Color.new,
      corner_radius: to_corner_radius(corner_radius),
      clip: clip,
      border: border,
      floating: floating,
      image: image,
      aspect_ratio: aspect_ratio,
      custom: custom,
      user_data: user_data,
    )) do
      yield
    end
  end

  # The same element with no children.
  #
  # Not a convenience: the pane row and settings form in `examples/` are
  # mostly leaves, and `)) { }` at the end of every one of them was a third
  # of what made
  # the transliterated spelling hard to read. A leaf is still opened and
  # closed by the block form below, so it inherits the `ensure` rather than
  # taking a shortcut around it.
  def element(
    *,
    id : String | LibClay::ElementId | Nil = nil,
    index : Int = 0,
    width : LibClay::SizingAxis | Number | Nil = nil,
    height : LibClay::SizingAxis | Number | Nil = nil,
    padding : LibClay::Padding | Number | Nil = nil,
    child_gap : Number = 0,
    child_align_x : LibClay::LayoutAlignmentX = :left,
    child_align_y : LibClay::LayoutAlignmentY = :top,
    direction : LibClay::LayoutDirection = :left_to_right,
    background : LibClay::Color | Nil = nil,
    corner_radius : LibClay::CornerRadius | Number | Nil = nil,
    clip : LibClay::ClipElementConfig = LibClay::ClipElementConfig.new,
    border : LibClay::BorderElementConfig = LibClay::BorderElementConfig.new,
    floating : LibClay::FloatingElementConfig = LibClay::FloatingElementConfig.new,
    image : LibClay::ImageElementConfig = LibClay::ImageElementConfig.new,
    aspect_ratio : LibClay::AspectRatioElementConfig = LibClay::AspectRatioElementConfig.new,
    custom : LibClay::CustomElementConfig = LibClay::CustomElementConfig.new,
    user_data : Void* = Pointer(Void).null,
  ) : Nil
    element(
      id: id, index: index, width: width, height: height, padding: padding,
      child_gap: child_gap, child_align_x: child_align_x, child_align_y: child_align_y,
      direction: direction, background: background, corner_radius: corner_radius,
      clip: clip, border: border, floating: floating, image: image,
      aspect_ratio: aspect_ratio, custom: custom, user_data: user_data,
    ) { }
  end

  # A leaf built from a declaration -- the transliterated spelling's own
  # `)) { }`, spelled without the empty block.
  def element(declaration : LibClay::ElementDeclaration) : Nil
    element(declaration) { }
  end

  # `Clay_TextElementConfig`'s fields, flattened onto the text call.
  #
  # **The string's lifetime is unchanged and that is load-bearing.** This
  # forwards to `ClayCR.text(string, config)`, which retains it on the
  # context for the frame -- Clay never copies text (`ext/clay.h:2004`), so
  # a `"Row #{index}"` built at the call site is a GC object whose only
  # other referent is a pointer the collector cannot see. Building the
  # config here allocates nothing that Clay keeps: `Clay__StoreTextElementConfig`
  # copies it into the arena.
  #
  # `wrap` and `align` are `wrapMode` and `textAlignment`; both take symbols
  # by Crystal's enum autocast, so a misspelled one does not compile.
  def text(
    string : String,
    *,
    font_id : Int = 0,
    font_size : Int = 0,
    letter_spacing : Int = 0,
    line_height : Int = 0,
    color : LibClay::Color | Nil = nil,
    wrap : LibClay::TextElementConfigWrapMode = :words,
    align : LibClay::TextAlignment = :left,
    user_data : Void* = Pointer(Void).null,
  ) : Nil
    text(string, Text.config(
      font_id: font_id,
      font_size: font_size,
      letter_spacing: letter_spacing,
      line_height: line_height,
      color: color || LibClay::Color.new,
      wrap_mode: wrap,
      alignment: align,
      user_data: user_data,
    ))
  end

  # ---------------------------------------------------------------- coercions
  #
  # Each of these is the reason a bare number is allowed where a struct is
  # expected. They are `private` because they are spelling, not API: a
  # caller who wants the struct writes `ClayCR.fixed(300)` and gets the same
  # value.
  #
  # They are named `to_*` rather than after the field they build because
  # `padding`, `corner_radius` and `id` are already methods on this module
  # *and* parameter names above -- inside a method whose parameter is called
  # `padding`, the bare name is the local. Naming the helper `padding` would
  # compile and silently mean the argument.

  # `nil` is Clay's zeroed `Clay_SizingAxis`, which is FIT with an unset max
  # -- "fit to content, unbounded", not zero-sized. See `Sizing`.
  private def to_sizing(value : LibClay::SizingAxis | Number | Nil) : LibClay::SizingAxis
    case value
    when Nil
      LibClay::SizingAxis.new
    when LibClay::SizingAxis
      value
    else
      Sizing.fixed(value)
    end
  end

  # A number is `CLAY_PADDING_ALL`.
  private def to_padding(value : LibClay::Padding | Number | Nil) : LibClay::Padding
    case value
    when Nil
      LibClay::Padding.new
    when LibClay::Padding
      value
    else
      padding(value)
    end
  end

  private def to_corner_radius(value : LibClay::CornerRadius | Number | Nil) : LibClay::CornerRadius
    case value
    when Nil
      LibClay::CornerRadius.new
    when LibClay::CornerRadius
      value
    else
      corner_radius(value)
    end
  end

  # A `String` goes through `ClayCR.id`, which hashes it *and* retains it
  # for the frame -- Clay keeps the `char *` in `layoutElementIdStrings` and
  # reads it again in `Clay_EndLayout`. An already-built `ElementId` was
  # retained when it was built. `nil` is the zeroed id, which is what
  # `ClayCR.declaration` defaults to and what Clay reads as "no id".
  private def to_element_id(value : String | LibClay::ElementId | Nil, index : Int) : LibClay::ElementId
    case value
    when Nil
      LibClay::ElementId.new
    when String
      id(value, index)
    else
      value
    end
  end
end
