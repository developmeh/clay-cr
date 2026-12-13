# Render commands as a Crystal variant — ADR-0001 item 8.
#
# `Clay_EndLayout` returns a `Clay_RenderCommandArray` of
# `Clay_RenderCommand`, and each command carries a `Clay_RenderData`
# **union** discriminated by `commandType`. The raw shape is faithfully
# transcribed in `lib_clay.cr`; this file is the layer that switches on
# the tag **once**, per command, and hands back something that cannot be
# read wrong.
#
# ADR-0001 item 8 states the reason as a cost/benefit and it is worth
# restating because it decides the whole shape of this file:
#
#   > A renderer that reads the wrong union arm draws garbage silently;
#   > the copy buys that away.
#
# "Silently" is the operative word. `LibClay::RenderData` is a real C
# union: `command.render_data.rectangle` compiles, runs, and returns
# plausible `Float32`s no matter what `command_type` says. A renderer
# with one missing `when` does not crash — it draws a rectangle whose
# colour is really the first four bytes of a `Clay_StringSlice`, i.e. the
# low half of a pointer reinterpreted as a float. Against a golden-image
# suite that allows zero differing pixels, that is a diff with no stack
# trace attached.
#
# So the job here is not to make the wrong arm *inconvenient*. It is to
# make it **unspeakable**. A `ClayCR::TextCommand` has no
# `background_color` method, so asking for one is a compile error rather
# than a wrong pixel. That is the entire design:
#
#   - one mixin, `ClayCR::RenderCommand`, carrying only the four fields
#     every command genuinely has (bounding box, id, z index, user data)
#     — a module and not an abstract struct, for a reason spelled out at
#     `AnyRenderCommand` below;
#   - one concrete struct per arm, exposing that arm's fields **and
#     nothing else**;
#   - no accessor anywhere on this layer that returns
#     `LibClay::RenderData`. The union does not survive the boundary.
#
# ## Two Crystal types for one union arm, deliberately
#
# `Clay_ClipRenderData` is a single union arm shared by two command
# types, `SCISSOR_START` and `SCISSOR_END`. They are not the same thing
# to a renderer: start pushes a clip rect, end pops it, and confusing
# them corrupts clipping for the rest of the frame. Worse, `SCISSOR_END`
# is emitted (clay.h:3030) with `renderData` left zeroed — its
# `horizontal`/`vertical` are *not* the values the matching start had.
#
# `ClipStartCommand` and `ClipEndCommand` are therefore two Crystal
# types, and only the start one has `horizontal?`/`vertical?`. Reading
# the flags off an end command is, again, a compile error.
#
# ## Naming
#
# The C struct tag at clay.h:605 is `Clay_ScrollRenderData` but the
# typedef and the union arm are `Clay_ClipRenderData` — a leftover from a
# scroll -> clip rename that also left the `SCISSOR_START/END` comment
# above it. The typedef is what the ABI is named by, so `Clip` is what
# this layer uses; the enum members keep Clay's `ScissorStart` /
# `ScissorEnd` spelling because those are the identifiers in the header.
#
# ## What this costs
#
# One copy per command per frame, plus one Crystal `String` per text
# command (see `TextCommand` for why). ADR-0001 lists that under "Bad"
# and it is real: Clay's C consumers do not pay it. It is a per-command
# cost on a per-frame path, not the per-word cost item 5 is about.

require "./lib_clay"

module ClayCR
  # Raised when a command's `command_type` is not one this binding knows.
  #
  # v0.14's `Clay_RenderCommandType` has exactly eight members and all
  # eight are handled below, so this cannot fire against the pinned
  # header. It exists for the version bump: a tag that adds a ninth
  # command type should stop the suite loudly here, rather than have
  # `RenderCommand.from` quietly pick some default arm and hand a
  # renderer a struct full of another command's bytes.
  class UnknownRenderCommandTypeError < Exception
    getter value : UInt8

    def initialize(@value : UInt8)
      super("unknown Clay_RenderCommandType #{@value} — clay-cr is pinned to \
             v0.14, whose Clay_RenderCommandType has 8 members. If the \
             vendored ext/clay.h has moved, ClayCR::RenderCommand.from needs \
             a new arm (ADR-0001 items 1 and 8).")
    end
  end

  # The common half of every render command, plus the tag switch.
  #
  # A `module`, mixed into all eight command structs, rather than an
  # abstract base class — see `AnyRenderCommand` for why that choice is
  # load-bearing rather than stylistic.
  #
  # These four fields are read off `Clay_RenderCommand` itself rather
  # than out of the union, so they are the same for every command type
  # and safe to hoist. Everything union-shaped lives on the subtypes.
  #
  # `bounding_box` is the *only* geometry Clay gives a renderer, and it
  # is already absolute (relative to the layout root), so no parent
  # transform has to be tracked while drawing.
  module RenderCommand
    # Absolute, root-relative rectangle fully enclosing this element.
    getter bounding_box : LibClay::BoundingBox

    # Clay's element id. Note this is *not* always the id of the element
    # that was declared: border commands (clay.h:2985) and text commands
    # (clay.h:2862) both carry a `Clay__HashNumber`-derived id instead,
    # so this is useful for debugging and for `Clay_PointerOver`-style
    # lookups on rectangle/image/custom commands only.
    getter id : UInt32

    # Draw order. See `RenderCommands#each` — the array is already
    # sorted by this, so a naive renderer never has to look at it.
    getter z_index : Int16

    # Passed through untouched from the element declaration
    # (`ElementDeclaration#user_data`), except on text commands, where it
    # comes from the *text config's* `user_data` (clay.h:2861).
    #
    # Borrowed: this layer copies the pointer, never the pointee.
    getter user_data : Pointer(Void)

    def initialize(@bounding_box : LibClay::BoundingBox, @id : UInt32,
                   @z_index : Int16, @user_data : Pointer(Void))
    end

    # The raw tag this variant was built from. Present for logging and
    # for asserting in specs; a renderer should `case` on the Crystal
    # type instead, which is the only form the compiler can check.
    abstract def command_type : LibClay::RenderCommandType

    def x : Float32
      @bounding_box.x
    end

    def y : Float32
      @bounding_box.y
    end

    def width : Float32
      @bounding_box.width
    end

    def height : Float32
      @bounding_box.height
    end

    # Switch on the tag once, here, so nobody downstream has to.
    #
    # Takes a pointer rather than a value because `RenderCommand` is 80
    # bytes and `Clay_RenderCommandArray_Get` hands one back already;
    # the value is dereferenced exactly once below.
    #
    # **Lifetime:** everything this returns is owned by Crystal except
    # `user_data` and `ImageCommand#image_data` /
    # `CustomCommand#custom_data`, which are opaque pointers the caller
    # supplied in the first place. In particular the text is copied — see
    # `TextCommand`. So the returned variant stays valid after the next
    # `Clay_BeginLayout` reuses the arena, and after the caller's text
    # buffer is gone; the `LibClay::RenderCommand` it came from survives
    # neither.
    def self.from(command : LibClay::RenderCommand*) : AnyRenderCommand
      c = command.value
      box = c.bounding_box
      id = c.id
      z = c.z_index
      data = c.user_data

      case c.command_type
      when LibClay::RenderCommandType::Rectangle
        r = c.render_data.rectangle
        RectangleCommand.new(box, id, z, data, r.background_color, r.corner_radius)
      when LibClay::RenderCommandType::Border
        b = c.render_data.border
        BorderCommand.new(box, id, z, data, b.color, b.corner_radius, b.width)
      when LibClay::RenderCommandType::Text
        t = c.render_data.text
        TextCommand.new(box, id, z, data,
          copy_slice(t.string_contents),
          t.text_color, t.font_id, t.font_size, t.letter_spacing, t.line_height)
      when LibClay::RenderCommandType::Image
        i = c.render_data.image
        ImageCommand.new(box, id, z, data,
          i.image_data, i.background_color, i.corner_radius)
      when LibClay::RenderCommandType::Custom
        u = c.render_data.custom
        CustomCommand.new(box, id, z, data,
          u.custom_data, u.background_color, u.corner_radius)
      when LibClay::RenderCommandType::ScissorStart
        p = c.render_data.clip
        ClipStartCommand.new(box, id, z, data, p.horizontal, p.vertical)
      when LibClay::RenderCommandType::ScissorEnd
        # No arm read on purpose: clay.h:3030 emits this command with
        # `renderData` zeroed, so `clip.horizontal` here would be a
        # confident `false` rather than the matching start's value.
        ClipEndCommand.new(box, id, z, data)
      when LibClay::RenderCommandType::None
        NoneCommand.new(box, id, z, data)
      else
        raise UnknownRenderCommandTypeError.new(c.command_type.value)
      end
    end

    # Copy a borrowed `Clay_StringSlice` into an owned Crystal `String`.
    #
    # `LibC::Char` is `UInt8` in Crystal, so this is
    # `String.new(pointer, bytesize)` — which is the *only* correct way
    # to build a String from this slice, because the slice is explicitly
    # **not null terminated** (ADR-0001 item 5) and any `String.new(ptr)`
    # overload that looks for a NUL would run off the end of whatever
    # buffer the caller's text lives in.
    private def self.copy_slice(slice : LibClay::StringSlice) : String
      len = slice.length
      chars = slice.chars
      return "" if len <= 0 || chars.null?
      String.new(chars, len)
    end
  end

  # `CLAY_RENDER_COMMAND_TYPE_RECTANGLE` — draw a solid filled rect.
  #
  # Also what Clay emits for the "between children" strips of a border
  # element (clay.h:3003), where `corner_radius` is left zeroed.
  struct RectangleCommand
    include RenderCommand

    getter background_color : LibClay::Color
    getter corner_radius : LibClay::CornerRadius

    def initialize(@bounding_box : LibClay::BoundingBox, @id : UInt32,
                   @z_index : Int16, @user_data : Pointer(Void),
                   @background_color : LibClay::Color,
                   @corner_radius : LibClay::CornerRadius)
    end

    def command_type : LibClay::RenderCommandType
      LibClay::RenderCommandType::Rectangle
    end
  end

  # `CLAY_RENDER_COMMAND_TYPE_BORDER` — draw a border *inset* into
  # `bounding_box`, with per-side widths.
  #
  # `corner_radius` comes from the element's shared config rather than
  # from the border config (clay.h:2979), which is why a border can be
  # rounded without the border declaration mentioning a radius.
  struct BorderCommand
    include RenderCommand

    getter color : LibClay::Color
    getter corner_radius : LibClay::CornerRadius

    # The per-side border widths — C's `Clay_BorderRenderData.width`.
    #
    # **Renamed on purpose, and it is the one place this layer breaks
    # the binding's "keep the C name" rule.** As `width` it collided
    # with `RenderCommand#width`, the bounding box's width, and Crystal
    # resolved the collision in favour of the one defined here — so
    # `border.width` silently returned a `LibClay::BorderWidth` where
    # every other command type returns a `Float32` of geometry. That is
    # not hypothetical: this spec's geometry assertion caught it, having
    # been written expecting a number and handed a struct.
    #
    # A renderer looping over commands and reading `.width` for a draw
    # rectangle would have got a struct on exactly one command type. The
    # plural says what it is and leaves `width` meaning geometry
    # everywhere.
    getter widths : LibClay::BorderWidth

    def initialize(@bounding_box : LibClay::BoundingBox, @id : UInt32,
                   @z_index : Int16, @user_data : Pointer(Void),
                   @color : LibClay::Color,
                   @corner_radius : LibClay::CornerRadius,
                   @widths : LibClay::BorderWidth)
    end

    def command_type : LibClay::RenderCommandType
      LibClay::RenderCommandType::Border
    end
  end

  # `CLAY_RENDER_COMMAND_TYPE_TEXT` — draw one **line** of text.
  #
  # One command per wrapped line, not per text element, so a three-line
  # paragraph is three of these with three bounding boxes.
  #
  # ## Why `text` is an owned `String` and not a borrowed `Bytes`
  #
  # This is the one genuine trade in this file, and it is decided
  # against ADR-0001 item 5 rather than in ignorance of it.
  #
  # `Clay_TextRenderData.stringContents` is a `Clay_StringSlice`: a
  # length and a borrowed, **not null terminated** `const char*`. Item 5
  # says measure off those bytes and do not build a String, because the
  # measure callback is Clay's hot path — called once per uncached
  # *word*, several times per frame, during layout.
  #
  # This is not that path, and three things decide it differently:
  #
  # 1. **Whose memory it is, which is worse than the arena.** The
  #    natural assumption is that the slice points into Clay's arena. It
  #    does not. `Clay__OpenTextElement` stores the `Clay_String` it is
  #    handed and never copies the characters (clay.h:2004), and the
  #    wrapped lines point back into that same buffer (clay.h:2507), so
  #    `stringContents.chars` points at **the caller's text** — memory
  #    Clay does not own, did not allocate, and makes no promises about.
  #
  #    In Crystal that is usually a `String` on the GC heap, reached
  #    through `to_unsafe`. A `TextCommand` holding a borrowed `Bytes`
  #    over it would be keeping the collector's own object alive by a
  #    pointer the collector cannot see — the precise hazard ADR-0001
  #    item 6 refuses to accept for the arena, arriving through the back
  #    door. `spec/render_command_spec.cr` demonstrates it: it puts the
  #    text in a `LibC.malloc`'d buffer, ends the layout, overwrites the
  #    buffer with 'Z's, and shows the raw slice now reading
  #    `"ZZZZZZZZZ"` while the copied `TextCommand` still reads
  #    `"HelloClay"`.
  #
  # 2. **Nothing scopes it.** Item 5's `Bytes` is safe because it
  #    *cannot escape*: it exists only for the duration of a callback
  #    Clay is inside of. A render command has no such scope. The array
  #    outlives the call that returned it and `#to_a` hands it to
  #    arbitrary Crystal code. A borrowed `Bytes` here would be a
  #    use-after-free that is *easy* to write, invisible at the call
  #    site, and presents as garbled glyphs rather than as a crash.
  #
  # 3. **Frequency, which is what makes the copy affordable.** Item 5's
  #    cost is per word per layout pass. This is per *rendered line*,
  #    once, after layout is done. For one pane of an editor that is tens of
  #    Strings a frame against thousands of measure calls — two
  #    different orders of magnitude, so importing item 5's conclusion
  #    here would be carrying it past its premise.
  #
  # 3. **The destination wants a String anyway.** Every text renderer
  #    this binding is aimed at takes one, so a borrowed view would just
  #    relocate the allocation into every call site and lose the safety
  #    on the way.
  #
  # So: copied, once, at the boundary. `TextCommand` is fully owned and
  # outliving the frame is legal. There is deliberately **no** accessor
  # exposing the raw slice, `chars`, or `base_chars` — offering both
  # would put the use-after-free back one autocomplete away, and a
  # renderer that truly needs zero-copy can read
  # `LibClay::RenderCommandArray` directly and take the whole raw union
  # along with it.
  struct TextCommand
    include RenderCommand

    # Owned copy of this line's characters. Not necessarily valid UTF-8
    # in the general case — Clay slices by byte offset — but for ASCII
    # and for wrap points that fall on character boundaries it is.
    getter text : String
    getter text_color : LibClay::Color
    getter font_id : UInt16
    getter font_size : UInt16
    getter letter_spacing : UInt16

    # Passed straight through from the text config; **0 means "use the
    # measured height"** (clay.h:2489), in which case `height` is the
    # number to draw against, not this.
    getter line_height : UInt16

    def initialize(@bounding_box : LibClay::BoundingBox, @id : UInt32,
                   @z_index : Int16, @user_data : Pointer(Void),
                   @text : String,
                   @text_color : LibClay::Color,
                   @font_id : UInt16, @font_size : UInt16,
                   @letter_spacing : UInt16, @line_height : UInt16)
    end

    def command_type : LibClay::RenderCommandType
      LibClay::RenderCommandType::Text
    end
  end

  # `CLAY_RENDER_COMMAND_TYPE_IMAGE` — draw `image_data`, tinted.
  #
  # `background_color` is a **tint**, and its default is `0,0,0,0`,
  # which upstream says to read as "untinted" rather than as
  # "transparent black" (clay.h:581).
  struct ImageCommand
    include RenderCommand

    # Opaque, borrowed: whatever the caller put in
    # `ImageElementConfig#image_data`. Its lifetime is the caller's
    # problem, not this struct's.
    getter image_data : Pointer(Void)
    getter background_color : LibClay::Color
    getter corner_radius : LibClay::CornerRadius

    def initialize(@bounding_box : LibClay::BoundingBox, @id : UInt32,
                   @z_index : Int16, @user_data : Pointer(Void),
                   @image_data : Pointer(Void),
                   @background_color : LibClay::Color,
                   @corner_radius : LibClay::CornerRadius)
    end

    def command_type : LibClay::RenderCommandType
      LibClay::RenderCommandType::Image
    end
  end

  # `CLAY_RENDER_COMMAND_TYPE_CUSTOM` — the renderer decides, based on
  # `custom_data`.
  struct CustomCommand
    include RenderCommand

    # Opaque, borrowed. Same ownership note as `ImageCommand#image_data`.
    getter custom_data : Pointer(Void)
    getter background_color : LibClay::Color
    getter corner_radius : LibClay::CornerRadius

    def initialize(@bounding_box : LibClay::BoundingBox, @id : UInt32,
                   @z_index : Int16, @user_data : Pointer(Void),
                   @custom_data : Pointer(Void),
                   @background_color : LibClay::Color,
                   @corner_radius : LibClay::CornerRadius)
    end

    def command_type : LibClay::RenderCommandType
      LibClay::RenderCommandType::Custom
    end
  end

  # `CLAY_RENDER_COMMAND_TYPE_SCISSOR_START` — begin clipping to
  # `bounding_box`.
  #
  # Paired with exactly one `ClipEndCommand` later in the array.
  struct ClipStartCommand
    include RenderCommand

    getter? horizontal : Bool
    getter? vertical : Bool

    def initialize(@bounding_box : LibClay::BoundingBox, @id : UInt32,
                   @z_index : Int16, @user_data : Pointer(Void),
                   @horizontal : Bool, @vertical : Bool)
    end

    def command_type : LibClay::RenderCommandType
      LibClay::RenderCommandType::ScissorStart
    end
  end

  # `CLAY_RENDER_COMMAND_TYPE_SCISSOR_END` — stop clipping.
  #
  # Carries no clip flags on purpose: Clay emits this command with the
  # whole `renderData` union zeroed (clay.h:3029-3034), so any
  # `horizontal?`/`vertical?` here would be a fabricated `false`. Its
  # `bounding_box` is zeroed for the same reason.
  struct ClipEndCommand
    include RenderCommand

    def command_type : LibClay::RenderCommandType
      LibClay::RenderCommandType::ScissorEnd
    end
  end

  # `CLAY_RENDER_COMMAND_TYPE_NONE` — "this command should be skipped"
  # (clay.h:665).
  #
  # Kept in the sequence rather than filtered out so that indexes into
  # `RenderCommands` line up 1:1 with indexes into the C array; dropping
  # it would make `commands[3]` and `Clay_RenderCommandArray_Get(&a, 3)`
  # disagree, which is a nasty thing to discover from a bug report.
  struct NoneCommand
    include RenderCommand

    def command_type : LibClay::RenderCommandType
      LibClay::RenderCommandType::None
    end
  end

  # Every concrete command type, as a union. **This** is what the layer
  # hands out — never the `RenderCommand` mixin.
  #
  # ## Why a mixin and a union alias, rather than an abstract struct
  #
  # The obvious shape for this file is `abstract struct RenderCommand`
  # with eight subtypes. It was written that way first, and it loses the
  # half of the guarantee that matters most in practice:
  #
  #     case command
  #     in RectangleCommand then # ...
  #     in TextCommand      then # ...
  #     end
  #
  # Crystal will not certify that `case` as exhaustive over an abstract
  # struct. Eight subtypes unioned together get merged back into the
  # virtual type `RenderCommand+`, and `RenderCommand` itself then counts
  # as a ninth, unhandled case — the compiler says
  # `case is not exhaustive. Missing types: ClayCR::RenderCommand`, no
  # matter how many arms are written. That is not a guess: it is what
  # Crystal 1.19.1 printed at this file's first draft, and the reason
  # `RenderCommand` below is a `module` rather than an
  # `abstract struct`. Structs that merely *include* a module have no
  # common ancestor to be merged into, so the union survives as a union.
  #
  # With the union, a renderer that forgets an arm **fails to compile**.
  # So this alias carries item 8 one step past what item 8 asks for: the
  # variant makes reading the wrong arm impossible, and exhaustiveness
  # makes forgetting an arm impossible. Together they are the whole of
  # "a renderer that reads the wrong union arm draws garbage silently",
  # closed at compile time from both directions.
  #
  # `RenderCommand.from`, `RenderCommands#[]` and `RenderCommands#each`
  # are therefore all typed to this alias. Typing any of them to the
  # mixin would quietly re-merge the union and take exhaustiveness away
  # again.
  alias AnyRenderCommand = RectangleCommand | BorderCommand | TextCommand |
                           ImageCommand | CustomCommand | ClipStartCommand |
                           ClipEndCommand | NoneCommand

  # A `Clay_RenderCommandArray`, iterated as Crystal variants.
  #
  # ## Draw order is a guarantee, and this type says so out loud
  #
  # clay.h:693 promises the array "is already sorted in ascending order,
  # and will produce correct results if drawn in naive order", which is
  # why ADR-0001 item 8 says the first binding needs no batching. That
  # promise is easy to *use* accidentally and then lose accidentally —
  # someone sorts, someone partitions by type to batch draw calls, and
  # the z ordering quietly stops holding.
  #
  # So it is named here rather than left implicit: `#each` documents
  # that it iterates in draw order, `#each_in_draw_order` is the same
  # traversal under a name that cannot be misread, and `#z_ordered?`
  # makes the guarantee something a spec can *check* rather than
  # something a comment asserts.
  #
  # ## Lifetime
  #
  # This struct holds `Clay_RenderCommandArray` by value, and its
  # `internalArray` points into Clay's arena. The **view is borrowed**:
  # it is valid until the next `Clay_BeginLayout`, which reuses that
  # memory. Individual commands pulled out of it are not — every
  # `RenderCommand` variant is fully owned (the text is copied), so
  # `#to_a` is the supported way to keep a frame's commands around past
  # the frame.
  struct RenderCommands
    include Enumerable(AnyRenderCommand)

    # The raw array, for callers that need to hand it back to C. Reading
    # `internal_array` directly re-opens every hazard this file closes.
    getter raw : LibClay::RenderCommandArray

    def initialize(@raw : LibClay::RenderCommandArray)
    end

    # Number of *initialized* commands. `capacity` is the allocation and
    # is not what to loop to.
    def size : Int32
      @raw.length
    end

    def empty? : Bool
      size == 0
    end

    # Bounds-checked, via `Clay_RenderCommandArray_Get`.
    #
    # Raises `IndexError` rather than mirroring C's behaviour: the C
    # accessor returns a pointer to a shared zeroed default for an
    # out-of-range index (clay.h:894), so an off-by-one there reads as a
    # legitimate `NONE` command and draws nothing. Silently drawing
    # nothing is exactly the failure mode this layer exists to remove,
    # so the Crystal side raises and `#[]?` is available for the cases
    # where absence is expected.
    def [](index : Int) : AnyRenderCommand
      self[index]? || raise IndexError.new(
        "render command index #{index} out of range (size #{size})")
    end

    def []?(index : Int) : AnyRenderCommand?
      return nil unless 0 <= index < size
      # A local copy: `Clay_RenderCommandArray_Get` takes a mutable
      # pointer and this struct is passed by value anyway, so pointing
      # at a temporary is both correct and honest about it. Clay only
      # reads through it.
      array = @raw
      RenderCommand.from(LibClay.render_command_array_get(pointerof(array), index))
    end

    # Iterates **in draw order** — index order, which is the order Clay
    # already sorted by ascending z index. Drawing each command as it
    # arrives, with no reordering and no batching, is correct.
    def each(& : AnyRenderCommand ->) : Nil
      i = 0
      n = size
      while i < n
        yield self[i]
        i += 1
      end
    end

    # `#each` under a name that states the guarantee at the call site.
    #
    # Same traversal, no extra cost. It exists so that a renderer's main
    # loop reads `commands.each_in_draw_order do |cmd|` — after which
    # anyone who later reaches for `.sort_by`, `.group_by(&.class)` or a
    # batching pass has to delete a word that says why they should not.
    def each_in_draw_order(& : AnyRenderCommand ->) : Nil
      each { |command| yield command }
    end

    # Does the z-order guarantee actually hold for this array?
    #
    # True when `z_index` is non-decreasing across the whole sequence,
    # which is the precise content of clay.h:693's promise. Cheap, O(n),
    # and meant for specs and for a debug assertion at the top of a
    # renderer — not for the hot path.
    def z_ordered? : Bool
      previous = Int16::MIN
      each do |command|
        return false if command.z_index < previous
        previous = command.z_index
      end
      true
    end
  end
end
