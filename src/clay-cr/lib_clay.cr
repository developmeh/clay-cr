# Raw FFI surface for Clay, transcribed by hand from `ext/clay.h` at tag
# v0.14 (commit b25a31c1a152915cd7dd6796e6592273e5a10aac, 4393 lines).
#
# Every declaration below carries the `clay.h:LINE` it was read from. That
# is not decoration: ADR-0001 item 1 pins this binding to the tag because
# `main` has drifted 665 lines past it and exports functions v0.14 does
# not have (`Clay__OpenElementWithId`). When the pin moves, the way to
# re-verify this file is to walk the line references, not to re-read it.
#
# Nothing here is ergonomic and nothing here is meant to be. Element
# nesting as a Crystal block (ADR-0001 item 3), the render-command variant
# (item 8) and the `Bytes`-over-borrowed-memory view of a string slice
# (item 5) all live one layer up. This file is the boundary itself.
#
# Naming, per the build contract:
#   - types drop the `Clay_` prefix, verbatim otherwise
#     (`Clay_ElementDeclaration` -> `LibClay::ElementDeclaration`)
#   - struct fields are the C names in snake_case
#     (`backgroundColor` -> `background_color`)
#   - `fun` names are snake_case bound to the exact C symbol
#
# The one place that rule cannot be followed literally is Clay's own
# double-underscore internal types: `Clay__SizingType` would become
# `_SizingType`, which is not a legal Crystal constant. It is `SizingType`
# here. There is exactly one such type.
#
# ## Packed enums are one byte, and that is load-bearing
#
# clay.h:168 defines `CLAY_PACKED_ENUM` as
# `enum __attribute__((__packed__))`, so every enum below that Clay
# declares with it is `UInt8`-wide, not the C default `int`. Transcribing
# one as Crystal's default `Int32` silently adds three bytes and shifts
# every field after it -- `Clay_LayoutConfig` would come out 48 rather
# than 40, and the corruption would present as garbled layout rather than
# as a build error. Each such enum is annotated below.
#
# ## Struct sizes, verified against the C compiler
#
# `sizeof` of every struct here was compared against gcc on
# x86_64-linux and agrees. See the report accompanying this file; the
# authoritative check lives in the spec suite (ADR-0001 item 7).

@[Link(ldflags: "#{__DIR__}/../../ext/libclay.a")]
lib LibClay
  # -- Opaque handles ------------------------------------------------

  # clay.h:204 -- `typedef struct Clay_Context Clay_Context;`
  # Incomplete type in C; Clay only ever hands back a pointer to it.
  type Context = Void*

  # -- Utility structs -----------------------------------------------

  # clay.h:187
  #
  # Not guaranteed to be null terminated. `is_statically_allocated` is
  # present at this tag (clay.h:190) and is the *first* field, ahead of
  # `length` -- assuming the two-field shape older Clay had, or ordering
  # them the other way, misreads every string that crosses the boundary.
  # `CLAY_STRING` (clay.h:99) sets it true for literals.
  struct String
    is_statically_allocated : Bool
    length : Int32
    chars : LibC::Char*
  end

  # clay.h:198
  #
  # A non-owning slice, and *not* null terminated (ADR-0001 item 5).
  # `chars` is borrowed and valid only for the duration of the call that
  # handed it over; retaining it past the measure callback is a
  # use-after-free.
  struct StringSlice
    length : Int32
    chars : LibC::Char*
    base_chars : LibC::Char*
  end

  # clay.h:208
  #
  # `next_allocation` is `uintptr_t` and `capacity` is `size_t`; both are
  # pointer-width, which `LibC::SizeT` is on every target Crystal builds
  # for. The memory behind `memory` must be `LibC.malloc`, not a Crystal
  # `Bytes` -- the GC cannot see across this boundary and a collected
  # arena presents as garbled layout, not as a crash (ADR-0001 item 6).
  struct Arena
    next_allocation : LibC::SizeT
    capacity : LibC::SizeT
    memory : LibC::Char*
  end

  # clay.h:214
  struct Dimensions
    width : Float32
    height : Float32
  end

  # clay.h:218
  struct Vector2
    x : Float32
    y : Float32
  end

  # clay.h:223 -- conventionally 0-255 per channel, but they are floats
  # and interpretation is the renderer's business.
  struct Color
    r : Float32
    g : Float32
    b : Float32
    a : Float32
  end

  # clay.h:227
  struct BoundingBox
    x : Float32
    y : Float32
    width : Float32
    height : Float32
  end

  # clay.h:234
  struct ElementId
    id : UInt32
    offset : UInt32
    base_id : UInt32
    string_id : String
  end

  # clay.h:242 -- returned by `Clay_GetPointerOverIds`.
  struct ElementIdArray
    capacity : Int32
    length : Int32
    internal_array : ElementId*
  end

  # clay.h:251
  struct CornerRadius
    top_left : Float32
    top_right : Float32
    bottom_left : Float32
    bottom_right : Float32
  end

  # -- Layout enums (all CLAY_PACKED_ENUM, all one byte) --------------

  # clay.h:261
  enum LayoutDirection : UInt8
    LeftToRight = 0
    TopToBottom = 1
  end

  # clay.h:269
  enum LayoutAlignmentX : UInt8
    Left   = 0
    Right  = 1
    Center = 2
  end

  # clay.h:279
  enum LayoutAlignmentY : UInt8
    Top    = 0
    Bottom = 1
    Center = 2
  end

  # clay.h:289 -- `Clay__SizingType` in C; see the naming note above.
  enum SizingType : UInt8
    Fit     = 0
    Grow    = 1
    Percent = 2
    Fixed   = 3
  end

  # -- Layout config -------------------------------------------------

  # clay.h:301
  struct ChildAlignment
    x : LayoutAlignmentX
    y : LayoutAlignmentY
  end

  # clay.h:308
  struct SizingMinMax
    min : Float32
    max : Float32
  end

  # clay.h:315 -- the anonymous `union { ... } size;` inside
  # `Clay_SizingAxis`. C names the field but not the type; Crystal needs
  # a named type, so this is it.
  union SizingAxisSize
    min_max : SizingMinMax
    percent : Float32
  end

  # clay.h:314
  #
  # The C field is `type`; it is `sizing_type` here purely for readability.
  # `type` is in fact a legal `lib` struct field name and `offsetof(X, @type)`
  # resolves against it -- that was checked, not assumed, because an earlier
  # note here claimed `type` was a Crystal keyword and it is not. The rename
  # is a preference, so a future transcription is free to undo it; what is
  # not free is `tools/gen_layout_spec.sh`, which carries the matching entry
  # in its rename table and must move at the same time.
  #
  # Layout is unaffected -- 8-byte union, 1-byte packed enum, 4-byte
  # alignment, 12 bytes total.
  struct SizingAxis
    size : SizingAxisSize
    sizing_type : SizingType
  end

  # clay.h:323
  struct Sizing
    width : SizingAxis
    height : SizingAxis
  end

  # clay.h:330
  struct Padding
    left : UInt16
    right : UInt16
    top : UInt16
    bottom : UInt16
  end

  # clay.h:341 -- 40 bytes. The trailing `layout_direction` is one byte
  # followed by three of tail padding.
  struct LayoutConfig
    sizing : Sizing
    padding : Padding
    child_gap : UInt16
    child_alignment : ChildAlignment
    layout_direction : LayoutDirection
  end

  # -- Text ----------------------------------------------------------

  # clay.h:354
  enum TextElementConfigWrapMode : UInt8
    Words    = 0
    Newlines = 1
    None     = 2
  end

  # clay.h:364
  enum TextAlignment : UInt8
    Left   = 0
    Center = 1
    Right  = 2
  end

  # clay.h:374
  #
  # Note `user_data` is first, ahead of the color -- and that a pointer to
  # one of these is what `Clay__OpenTextElement` wants. The pointer must
  # outlive the frame, which is what `Clay__StoreTextElementConfig` is
  # for: it copies the config into Clay's arena and returns a pointer that
  # is valid for the layout. A pointer to a Crystal-stack value is a
  # dangling read by `Clay_EndLayout`.
  struct TextElementConfig
    user_data : Void*
    text_color : Color
    font_id : UInt16
    font_size : UInt16
    letter_spacing : UInt16
    line_height : UInt16
    wrap_mode : TextElementConfigWrapMode
    text_alignment : TextAlignment
  end

  # -- Element configs -----------------------------------------------

  # clay.h:405
  struct AspectRatioElementConfig
    aspect_ratio : Float32
  end

  # clay.h:414
  struct ImageElementConfig
    image_data : Void*
  end

  # clay.h:424 -- packed.
  enum FloatingAttachPointType : UInt8
    LeftTop      = 0
    LeftCenter   = 1
    LeftBottom   = 2
    CenterTop    = 3
    CenterCenter = 4
    CenterBottom = 5
    RightTop     = 6
    RightCenter  = 7
    RightBottom  = 8
  end

  # clay.h:437
  struct FloatingAttachPoints
    element : FloatingAttachPointType
    parent : FloatingAttachPointType
  end

  # clay.h:443 -- packed. Note the gap: `CLAY_POINTER_CAPTURE_MODE_PARENT`
  # is commented out upstream, so `Passthrough` is 1, not 2.
  enum PointerCaptureMode : UInt8
    Capture     = 0
    Passthrough = 1
  end

  # clay.h:453 -- packed.
  enum FloatingAttachToElement : UInt8
    None          = 0
    Parent        = 1
    ElementWithId = 2
    Root          = 3
  end

  # clay.h:465 -- packed.
  enum FloatingClipToElement : UInt8
    None           = 0
    AttachedParent = 1
  end

  # clay.h:474 -- 28 bytes: four packed enums and an int16 pack into the
  # tail with only one byte of padding.
  struct FloatingElementConfig
    offset : Vector2
    expand : Dimensions
    parent_id : UInt32
    z_index : Int16
    attach_points : FloatingAttachPoints
    pointer_capture_mode : PointerCaptureMode
    attach_to : FloatingAttachToElement
    clip_to : FloatingClipToElement
  end

  # clay.h:511
  struct CustomElementConfig
    custom_data : Void*
  end

  # clay.h:522 -- C `bool` is one byte and Crystal's `Bool` in a lib
  # struct matches it; the two bools are followed by two bytes of padding
  # before `child_offset`.
  struct ClipElementConfig
    horizontal : Bool
    vertical : Bool
    child_offset : Vector2
  end

  # clay.h:533
  struct BorderWidth
    left : UInt16
    right : UInt16
    top : UInt16
    bottom : UInt16
    between_children : UInt16
  end

  # clay.h:545
  struct BorderElementConfig
    color : Color
    width : BorderWidth
  end

  # -- Render command data -------------------------------------------

  # clay.h:555
  struct TextRenderData
    string_contents : StringSlice
    text_color : Color
    font_id : UInt16
    font_size : UInt16
    letter_spacing : UInt16
    line_height : UInt16
  end

  # clay.h:571
  struct RectangleRenderData
    background_color : Color
    corner_radius : CornerRadius
  end

  # clay.h:580
  struct ImageRenderData
    background_color : Color
    corner_radius : CornerRadius
    image_data : Void*
  end

  # clay.h:593
  struct CustomRenderData
    background_color : Color
    corner_radius : CornerRadius
    custom_data : Void*
  end

  # clay.h:605 -- the C struct tag is `Clay_ScrollRenderData` but the
  # typedef, and the union arm, are `Clay_ClipRenderData`. The typedef
  # name is the one that matters.
  struct ClipRenderData
    horizontal : Bool
    vertical : Bool
  end

  # clay.h:611
  struct BorderRenderData
    color : Color
    corner_radius : CornerRadius
    width : BorderWidth
  end

  # clay.h:623 -- a genuine C union, discriminated by
  # `RenderCommand#command_type`. This is the faithful raw shape; reading
  # the wrong arm draws garbage silently, which is why ADR-0001 item 8
  # has the layer above switch on the tag once and hand out a variant.
  #
  # Widest arm is `text` at 48 bytes, which sets the union's size.
  union RenderData
    rectangle : RectangleRenderData
    text : TextRenderData
    image : ImageRenderData
    custom : CustomRenderData
    border : BorderRenderData
    clip : ClipRenderData
  end

  # -- Render commands -----------------------------------------------

  # clay.h:664 -- packed.
  enum RenderCommandType : UInt8
    None         = 0
    Rectangle    = 1
    Border       = 2
    Text         = 3
    Image        = 4
    ScissorStart = 5
    ScissorEnd   = 6
    Custom       = 7
  end

  # clay.h:683 -- 80 bytes.
  struct RenderCommand
    bounding_box : BoundingBox
    render_data : RenderData
    user_data : Void*
    id : UInt32
    z_index : Int16
    command_type : RenderCommandType
  end

  # clay.h:708
  #
  # Already sorted in ascending z order, so drawing in naive index order
  # is correct and the first binding needs no batching (ADR-0001 item 8).
  # Index it through `render_command_array_get`, which is bounds checked;
  # indexing `internal_array` directly is not.
  struct RenderCommandArray
    capacity : Int32
    length : Int32
    internal_array : RenderCommand*
  end

  # -- Pointer state (ADR-0001 defers this; see the funs below) -------

  # clay.h:718 -- packed.
  enum PointerDataInteractionState : UInt8
    PressedThisFrame  = 0
    Pressed           = 1
    ReleasedThisFrame = 2
    Released          = 3
  end

  # clay.h:730
  struct PointerData
    position : Vector2
    state : PointerDataInteractionState
  end

  # -- The element declaration ----------------------------------------

  # clay.h:741 -- 208 bytes, the largest struct crossing this boundary
  # and the reason the binding calls `Clay__ConfigureOpenElementPtr`
  # rather than the by-value `Clay__ConfigureOpenElement` (contract
  # amendment to ADR-0001 item 2). Field order here is exact; this is the
  # struct ADR-0001 item 7 says to assert first.
  struct ElementDeclaration
    id : ElementId
    layout : LayoutConfig
    background_color : Color
    corner_radius : CornerRadius
    aspect_ratio : AspectRatioElementConfig
    image : ImageElementConfig
    floating : FloatingElementConfig
    custom : CustomElementConfig
    clip : ClipElementConfig
    border : BorderElementConfig
    user_data : Void*
  end

  # -- Errors ---------------------------------------------------------

  # clay.h:773 -- packed.
  enum ErrorType : UInt8
    TextMeasurementFunctionNotProvided = 0
    ArenaCapacityExceeded              = 1
    ElementsCapacityExceeded           = 2
    TextMeasurementCapacityExceeded    = 3
    DuplicateId                        = 4
    FloatingContainerParentNotFound    = 5
    PercentageOver1                    = 6
    InternalError                      = 7
  end

  # clay.h:794
  #
  # `ArenaCapacityExceeded` is a condition a caller must be able to act
  # on, so errors are surfaced as data rather than as a panic (ADR-0001
  # item 4).
  struct ErrorData
    error_type : ErrorType
    error_text : String
    user_data : Void*
  end

  # clay.h:812
  #
  # **This is not shaped like the measure-text callback and the difference
  # is the whole point.** `error_handler_function` takes *only* an
  # `ErrorData` -- there is no second `user_data` parameter. The pointer
  # arrives inside the struct as `ErrorData#user_data`, having been
  # carried through from `user_data` here. Binding it by analogy with
  # `set_measure_text_function` below reads a garbage second argument.
  #
  # The proc may not capture (Crystal converts only non-closure procs to
  # C function pointers) and may not raise -- a Crystal exception
  # unwinding into a C frame is undefined behaviour, so the body ends in
  # a `rescue` that returns.
  struct ErrorHandler
    error_handler_function : (ErrorData ->)
    user_data : Void*
  end

  # ==================================================================
  # Functions
  # ==================================================================
  #
  # The surface ADR-0001 item 2 specifies, as amended by the build
  # contract. Everything here is `CLAY_DLL_EXPORT`ed at this tag.

  # -- Lifecycle ------------------------------------------------------

  # clay.h:824 -- 6133248 at default settings on x86_64-linux. Size the
  # arena from this, never from a guess.
  fun min_memory_size = Clay_MinMemorySize : UInt32

  # clay.h:829 -- `memory` must be at least `capacity` bytes and must
  # outlive the context. Upstream's own example passes `malloc(...)`.
  fun create_arena_with_capacity_and_memory = Clay_CreateArenaWithCapacityAndMemory(
    capacity : LibC::SizeT, memory : Void*,
  ) : Arena

  # clay.h:837 -- takes the arena and the error handler *by value*. Only
  # needs to be called once.
  fun initialize = Clay_Initialize(
    arena : Arena, layout_dimensions : Dimensions, error_handler : ErrorHandler,
  ) : Context

  # clay.h:852 -- call on window/container resize.
  fun set_layout_dimensions = Clay_SetLayoutDimensions(dimensions : Dimensions) : Void

  # clay.h:4015 / clay.h:4020 -- get and set the process-wide
  # `Clay__currentContext`. Neither is in ADR-0001 item 2's list; both
  # were added 2026-08-23 because leaving them out is a segfault, not an
  # inconvenience.
  #
  # **`Clay_Context` is allocated inside the arena** (clay.h:1284-1286
  # takes it from `arena->memory`). So freeing the arena unmaps the
  # context struct itself, and `Clay__currentContext` is then non-null
  # and dangling.
  #
  # That matters because functions which read like pure queries are not:
  # `Clay_MinMemorySize` (clay.h:3873) dereferences the current context
  # to pick up `maxElementCount`. Its `if (currentContext)` guard
  # (clay.h:3874) cannot save you here -- the pointer is not null, it is
  # dead -- so `Clay_MinMemorySize()` after freeing an arena faults
  # inside what looks like a constant.
  #
  # `set_current_context(nil)` before freeing is the fix.
  fun get_current_context = Clay_GetCurrentContext : Context
  fun set_current_context = Clay_SetCurrentContext(context : Context) : Void

  # -- The frame ------------------------------------------------------

  # clay.h:854
  fun begin_layout = Clay_BeginLayout : Void

  # clay.h:857 -- computes the layout and returns the command array by
  # value.
  #
  # **It does not check that opens and closes balanced.** clay.h:4180
  # calls `Clay__CloseElement()` once, unconditionally, for the implicit
  # root, and then goes straight to `Clay__CalculateFinalLayout`. There
  # is no count, no error and no warning: an element left open produces
  # a silently wrong frame, or a segfault inside
  # `Clay__SizeContainersAlongAxis`, depending on how wrong the stack is.
  #
  # `CLAY_ERROR_TYPE_UNBALANCED_OPEN_CLOSE` exists on `main` and **not**
  # at this tag, so no version of that diagnostic is available here.
  # This is the whole reason the Crystal wrapper closes elements in
  # `ensure` (ADR-0001 item 3, and its 2026-08-23 correction).
  fun end_layout = Clay_EndLayout : RenderCommandArray

  # clay.h:894 -- bounds-checked accessor for the array above. Returns a
  # pointer to a shared zeroed default rather than null when `index` is
  # out of range, so a bad index reads as an empty command, not a crash.
  fun render_command_array_get = Clay_RenderCommandArray_Get(
    array : RenderCommandArray*, index : Int32,
  ) : RenderCommand*

  # -- Text measurement ------------------------------------------------

  # clay.h:889
  #
  # The callback receives the slice by value, a pointer to the config,
  # and the `user_data` passed here -- a *separate* parameter, unlike the
  # error handler above. That channel is how a boxed Crystal object rides
  # through without the proc capturing anything (ADR-0001 item 4).
  #
  # Clay calls this during layout, once per uncached word. Building a
  # Crystal `String` from the slice allocates on that hot path; measure
  # off the bytes instead (ADR-0001 item 5).
  fun set_measure_text_function = Clay_SetMeasureTextFunction(
    measure_text_function : (StringSlice, TextElementConfig*, Void* -> Dimensions),
    user_data : Void*,
  ) : Void

  # -- Element declaration (the `Clay__` surface) ----------------------
  #
  # clay.h:917-923. These carry Clay's double-underscore "implementation
  # detail" convention and are exported anyway, because bindings are what
  # they exist for -- Clay has no non-macro public element API. ADR-0001
  # item 2 accepts that knowingly: this surface may move without upstream
  # counting it as a public break, which is exactly why item 1 pins the
  # tag. `Clay__OpenElementWithId` appearing on `main` is the proof that
  # it does move.

  # clay.h:917
  fun open_element = Clay__OpenElement : Void

  # clay.h:919
  #
  # The pointer form, deliberately. `Clay__ConfigureOpenElement`
  # (clay.h:918) takes the 208-byte `ElementDeclaration` **by value**,
  # which is the single largest ABI exposure available here and precisely
  # the raylib-cr failure mode ADR-0001 item 7 exists to catch. It is not
  # bound; the pointer form is present at this tag and does the same job
  # with the struct staying on our side of the boundary.
  fun configure_open_element_ptr = Clay__ConfigureOpenElementPtr(
    config : ElementDeclaration*,
  ) : Void

  # clay.h:920 -- must be called exactly once per `open_element`, from an
  # `ensure`. Missing one corrupts the element stack for the rest of the
  # frame and surfaces as `ErrorType::UnbalancedOpenClose`... which does
  # not exist at this tag: v0.14's `ErrorType` has no such member, so an
  # unbalanced stack is reported, if at all, as `InternalError`. Closing
  # in `ensure` is not defensive style, it is the only guard there is.
  fun close_element = Clay__CloseElement : Void

  # clay.h:921 -- `CLAY_ID(label)` is `Clay__HashString(str, 0, 0)`;
  # `CLAY_ID_LOCAL` passes `Clay__GetParentElementId()` as the seed
  # (clay.h:82-92).
  fun hash_string = Clay__HashString(
    key : String, offset : UInt32, seed : UInt32,
  ) : ElementId

  # clay.h:922 -- `text_config` must point at memory that survives until
  # `end_layout`. Use `store_text_element_config` to get one.
  fun open_text_element = Clay__OpenTextElement(
    text : String, text_config : TextElementConfig*,
  ) : Void

  # clay.h:923
  #
  # Not in ADR-0001 item 2's list, and bound anyway: it is what the
  # `CLAY_TEXT_CONFIG` macro (clay.h:56) expands to, and without it
  # `open_text_element` has no source of a config pointer that outlives
  # the call. Copies the config into Clay's arena and returns a pointer
  # valid for the frame.
  fun store_text_element_config = Clay__StoreTextElementConfig(
    config : TextElementConfig,
  ) : TextElementConfig*

  # -- Deferred: pointer state and scroll ------------------------------
  #
  # ADR-0001 defers these deliberately -- needed before burl's
  # hit-testing question is answered, not needed to prove the surface.
  # They are declared because a `fun` costs nothing until it is called,
  # but **none of them is exercised by the spec suite**, so treat them as
  # transcription that has been read and not run. In particular
  # `hovered` and `pointer_over` return meaningful answers only after
  # `set_pointer_state` has been called this frame.

  # clay.h:832 -- not yet exercised.
  fun set_pointer_state = Clay_SetPointerState(position : Vector2, pointer_down : Bool) : Void

  # clay.h:847 -- not yet exercised.
  fun update_scroll_containers = Clay_UpdateScrollContainers(
    enable_drag_scrolling : Bool, scroll_delta : Vector2, delta_time : Float32,
  ) : Void

  # clay.h:871 -- not yet exercised. Valid during element declaration.
  fun hovered = Clay_Hovered : Bool

  # clay.h:878 -- not yet exercised.
  fun pointer_over = Clay_PointerOver(element_id : ElementId) : Bool
end
