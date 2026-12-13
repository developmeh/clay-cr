# Element nesting as a Crystal block (ADR-0001 item 3).
#
# Clay's element API is a C macro with block syntax:
#
#     CLAY({ .id = CLAY_ID("Outer"), .layout = { .padding = ... } }) {
#         CLAY_TEXT(CLAY_STRING("Hello"), CLAY_TEXT_CONFIG({ .fontSize = 24 }));
#     }
#
# which expands to `Clay__OpenElement()`, `Clay__ConfigureOpenElementPtr(&d)`,
# the body, `Clay__CloseElement()`. Crystal's FFI cannot use macros, and
# Crystal has blocks, so item 3 rebuilds the nesting rather than reaching for
# the macro.
#
# ## The close is in `ensure`, and at v0.14 it is the only guard there is
#
# ADR-0001 item 3 originally justified `ensure` by citing
# `CLAY_ERROR_TYPE_UNBALANCED_OPEN_CLOSE` -- **which does not exist at the
# pinned tag**; it is a `main`-only member, and the ADR now carries a
# correction saying so. What v0.14 actually does (`ext/clay.h:4180`) is:
#
#     Clay_RenderCommandArray Clay_EndLayout(void) {
#         Clay_Context* context = Clay_GetCurrentContext();
#         Clay__CloseElement();
#         ...
#
# one unconditional close, for the implicit root, and **no balance check of
# any kind**. So an element left open by a raise mid-block is not reported
# late and far from the cause. It is not reported at all. The subtree that
# should have been the open element's sibling becomes its child instead, the
# frame computes a different layout, and nothing anywhere says so.
#
# That is why `#element` closes in `ensure` and not with a trailing call, and
# it is what `spec/element_spec.cr` asserts with numbers: raise inside a
# nested block, catch it *inside the same frame*, and check that the next
# element's bounding box is a sibling's and not a child's.
#
# ## This file is the transliteration; the ergonomics sit on top of it
#
# ADR-0001 deferred the NamedTuple-vs-builder-vs-mapped-struct question to
# "after the spike, when there is a real call site to judge against". The
# ADR's 2026-08-23 amendment answered it and the answer is `sugar.cr`,
# **which did not change one line of this file** -- exactly as this
# paragraph used to predict it would not.
#
# What is here is the raw `LibClay::ElementDeclaration` plus
# **transliterations of Clay's own macros** -- `Sizing.fixed` is
# `CLAY_SIZING_FIXED`, `padding` is `CLAY_PADDING_ALL`, `id` is `CLAY_ID`.
# Those are not an ergonomics scheme; they are the same values spelled in
# Crystal.
#
# A call site at *this* layer still looks like:
#
#     decl = ClayCR.declaration(
#       id: ClayCR.id("Outer"),
#       layout: ClayCR.layout(padding: ClayCR.padding(16), child_gap: 8),
#       background_color: ClayCR.color(255, 0, 0),
#     )
#     ClayCR.element(decl) do
#       ClayCR.text("Hello", ClayCR::Text.config(font_size: 24))
#     end
#
# which is verbose, and stays reachable on purpose: it is the escape hatch
# for the six config structs `sugar.cr` forwards rather than flattens.
#
# ## A note on nested struct assignment
#
# **Corrected 2026-08-23.** This paragraph used to say that
# `decl.layout.padding = ...` "does not do what it looks like", because
# `decl.layout` returns a copy and the assignment is silently lost. That is
# wrong for the case it showed -- it lands -- and the truth is more awkward
# than either version: whether the write lands depends on **how the outer
# value is reached**, and nothing at the write site says which case you are
# in.
#
# Measured, on a local `LibClay::ElementDeclaration` and on Crystal structs
# with `property`:
#
#     `a.b.c = v`, where `a` is ...                        result
#     ---------------------------------------------------  ------
#     a local variable                                      lands
#     an @ivar, or a getter whose body is a bare @ivar      lands
#     a getter that is anything more than a bare @ivar      LOST
#     an Array or Hash element (`arr[0].b.c = v`)           LOST
#     a struct received as a method parameter               LOST
#
# The rule underneath is Crystal's: the compiler resolves the path in place
# when every step is a variable or a direct ivar read, and otherwise mutates
# the temporary that a real method call returned. The lost cases are silent
# -- no warning, no error, a frame that is merely wrong.
#
# So `#layout` and `#declaration` still take every field at once, and that
# is still the reason: whole-value assignment is the one spelling that does
# not depend on the rule above. ADR-0001 rejected the mapped-struct
# ergonomics candidate on exactly this, after watching a `centre!(decl)`
# helper and an array of row templates silently move all seven settings
# controls two pixels with no error reported -- see ADR-0001's 2026-08-23
# amendment to "Deferred, deliberately".
require "./lib_clay"
require "./context"

module ClayCR
  # `CLAY_SIZING_*` (`ext/clay.h:66-70`), one function per macro.
  #
  # A zeroed `Clay_SizingAxis` is `FIT` with `{min: 0, max: 0}`, and Clay
  # reads a `max` of 0 as "unset" and substitutes `CLAY__MAXFLOAT`
  # (`ext/clay.h:1864`) -- so the default is "fit to content, unbounded",
  # not "zero-sized".
  module Sizing
    extend self

    def fixed(size : Number) : LibClay::SizingAxis
      axis(size, size, LibClay::SizingType::Fixed)
    end

    def grow(min : Number = 0, max : Number = 0) : LibClay::SizingAxis
      axis(min, max, LibClay::SizingType::Grow)
    end

    def fit(min : Number = 0, max : Number = 0) : LibClay::SizingAxis
      axis(min, max, LibClay::SizingType::Fit)
    end

    # `percent` is 0..1, not 0..100. Over 1.0 makes Clay report
    # `ErrorType::PercentageOver1` (`ext/clay.h:2030`).
    def percent(percent : Number) : LibClay::SizingAxis
      size = LibClay::SizingAxisSize.new
      size.percent = percent.to_f32
      value = LibClay::SizingAxis.new
      value.size = size
      value.sizing_type = LibClay::SizingType::Percent
      value
    end

    private def axis(min : Number, max : Number, type : LibClay::SizingType) : LibClay::SizingAxis
      bounds = LibClay::SizingMinMax.new
      bounds.min = min.to_f32
      bounds.max = max.to_f32
      size = LibClay::SizingAxisSize.new
      size.min_max = bounds
      value = LibClay::SizingAxis.new
      value.size = size
      value.sizing_type = type
      value
    end
  end

  extend self

  # `CLAY_PADDING_ALL` when called with one argument; the four-sided form
  # otherwise.
  def padding(all : Number) : LibClay::Padding
    padding(all, all, all, all)
  end

  def padding(left : Number, right : Number, top : Number, bottom : Number) : LibClay::Padding
    value = LibClay::Padding.new
    value.left = left.to_u16
    value.right = right.to_u16
    value.top = top.to_u16
    value.bottom = bottom.to_u16
    value
  end

  # Conventionally 0-255 per channel, though Clay stores floats and never
  # interprets them -- that is the renderer's business.
  #
  # One thing Clay *does* interpret: `Clay__ConfigureOpenElementPtr`
  # (`ext/clay.h:2041`) only attaches a background at all when `a > 0`, so an
  # element with alpha 0 emits no rectangle render command.
  def color(r : Number, g : Number, b : Number, a : Number = 255) : LibClay::Color
    value = LibClay::Color.new
    value.r = r.to_f32
    value.g = g.to_f32
    value.b = b.to_f32
    value.a = a.to_f32
    value
  end

  def corner_radius(all : Number) : LibClay::CornerRadius
    corner_radius(all, all, all, all)
  end

  def corner_radius(top_left : Number, top_right : Number, bottom_left : Number, bottom_right : Number) : LibClay::CornerRadius
    value = LibClay::CornerRadius.new
    value.top_left = top_left.to_f32
    value.top_right = top_right.to_f32
    value.bottom_left = bottom_left.to_f32
    value.bottom_right = bottom_right.to_f32
    value
  end

  # `Clay_LayoutConfig`, every field at once.
  #
  # Taking all of them is not an ergonomics proposal; it is the workaround
  # for nested `lib` struct assignment silently mutating a copy (see the
  # header of this file).
  def layout(
    width : LibClay::SizingAxis = LibClay::SizingAxis.new,
    height : LibClay::SizingAxis = LibClay::SizingAxis.new,
    padding : LibClay::Padding = LibClay::Padding.new,
    child_gap : Number = 0,
    child_alignment_x : LibClay::LayoutAlignmentX = LibClay::LayoutAlignmentX::Left,
    child_alignment_y : LibClay::LayoutAlignmentY = LibClay::LayoutAlignmentY::Top,
    direction : LibClay::LayoutDirection = LibClay::LayoutDirection::LeftToRight,
  ) : LibClay::LayoutConfig
    sizing = LibClay::Sizing.new
    sizing.width = width
    sizing.height = height

    alignment = LibClay::ChildAlignment.new
    alignment.x = child_alignment_x
    alignment.y = child_alignment_y

    config = LibClay::LayoutConfig.new
    config.sizing = sizing
    config.padding = padding
    config.child_gap = child_gap.to_u16
    config.child_alignment = alignment
    config.layout_direction = direction
    config
  end

  # `CLAY_ID(label)` is `Clay__HashString(CLAY_STRING(label), 0, 0)`;
  # `CLAY_IDI(label, index)` passes the index as the offset
  # (`ext/clay.h:75-82`).
  #
  # `is_statically_allocated` is set **false** even for Crystal literals,
  # which are in fact statically allocated. Clay uses that flag to decide
  # whether to hash the pointer or the contents (`ext/clay.h:1510`), and
  # hashing contents is correct either way -- there is no runtime test that
  # would tell a literal from an interpolation, and getting it wrong the
  # other way would collide unrelated strings that happen to share an
  # address after a GC cycle.
  #
  # The label is retained for the frame: Clay keeps the `char *` in
  # `layoutElementIdStrings` and reads it again in `Clay_EndLayout`.
  def id(label : String, index : Int = 0) : LibClay::ElementId
    Context.current.try &.retain(label)
    LibClay.hash_string(clay_string(label), index.to_u32, 0_u32)
  end

  # A zeroed `Clay_ElementDeclaration` with whatever you name filled in.
  #
  # Every argument corresponds one-for-one to a field of the C struct. The
  # struct is 208 bytes and reaches C **by pointer** -- ADR-0001 item 2's
  # amendment -- so it never crosses the ABI by value.
  def declaration(
    id : LibClay::ElementId = LibClay::ElementId.new,
    layout : LibClay::LayoutConfig = LibClay::LayoutConfig.new,
    background_color : LibClay::Color = LibClay::Color.new,
    corner_radius : LibClay::CornerRadius = LibClay::CornerRadius.new,
    clip : LibClay::ClipElementConfig = LibClay::ClipElementConfig.new,
    border : LibClay::BorderElementConfig = LibClay::BorderElementConfig.new,
    floating : LibClay::FloatingElementConfig = LibClay::FloatingElementConfig.new,
    image : LibClay::ImageElementConfig = LibClay::ImageElementConfig.new,
    aspect_ratio : LibClay::AspectRatioElementConfig = LibClay::AspectRatioElementConfig.new,
    custom : LibClay::CustomElementConfig = LibClay::CustomElementConfig.new,
    user_data : Void* = Pointer(Void).null,
  ) : LibClay::ElementDeclaration
    value = LibClay::ElementDeclaration.new
    value.id = id
    value.layout = layout
    value.background_color = background_color
    value.corner_radius = corner_radius
    value.aspect_ratio = aspect_ratio
    value.image = image
    value.floating = floating
    value.custom = custom
    value.clip = clip
    value.border = border
    value.user_data = user_data
    value
  end

  # Open an element, configure it, run the block as its children, close it.
  #
  # **`Clay__CloseElement` is in `ensure`.** An exception raised in the
  # block propagates, but Clay's element stack is balanced by the time it
  # does, so the rest of the frame is still correct. At v0.14 nothing else
  # would catch it -- see the header of this file.
  #
  # The declaration is copied into a local before `pointerof`, so the
  # pointer C sees is this frame's stack slot and cannot outlive the call.
  # Clay copies everything it wants out of it inside
  # `Clay__ConfigureOpenElementPtr`, so nothing dangles afterwards.
  #
  # Raises `Context::NotCurrent` when no context is live. Without one,
  # `Clay__OpenElement` dereferences a null `Clay__currentContext`, and that
  # is a segfault rather than an error Clay can report.
  def element(declaration : LibClay::ElementDeclaration = LibClay::ElementDeclaration.new, &) : Nil
    Context.current!
    configuration = declaration
    LibClay.open_element
    begin
      LibClay.configure_open_element_ptr(pointerof(configuration))
      yield
    ensure
      LibClay.close_element
    end
  end

  # A text element -- a leaf, so no block.
  #
  # Two lifetime problems, both real, both handled here:
  #
  #   - **The config must outlive the call.** `Clay__OpenTextElement` stores
  #     the `Clay_TextElementConfig *` it is given and dereferences it again
  #     during `Clay_EndLayout`, so a pointer to a Crystal stack value
  #     dangles. `Clay__StoreTextElementConfig` (`ext/clay.h:923`, what
  #     `CLAY_TEXT_CONFIG` expands to) copies it into Clay's arena and hands
  #     back a pointer good for the frame.
  #   - **The text must outlive the call too.** Clay keeps the `char *` in
  #     `textElementData` (`ext/clay.h:2004`) and slices it into the render
  #     commands at the end of the frame. `Context#retain` holds the Crystal
  #     `String` until then.
  #
  # Raises `Context::NotCurrent` when no context is live, for the same
  # reason `element` does.
  def text(text : String, config : LibClay::TextElementConfig = LibClay::TextElementConfig.new) : Nil
    Context.current!.retain(text)
    LibClay.open_text_element(clay_string(text), LibClay.store_text_element_config(config))
  end

  # A `Clay_String` borrowing a Crystal `String`'s bytes.
  #
  # Non-owning and **not null-terminated** -- Crystal strings happen to be,
  # but Clay reads by length and this shard does not rely on it.
  private def clay_string(string : String) : LibClay::String
    value = LibClay::String.new
    value.is_statically_allocated = false
    value.length = string.bytesize
    value.chars = Pointer(LibC::Char).new(string.to_unsafe.address)
    value
  end
end
