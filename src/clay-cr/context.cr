# The Clay context and the frame (ADR-0001 items 4 and 6).
#
# A `Context` owns an `Arena`, holds Clay's `Clay_Context*`, installs the
# error handler, installs the measure-text function, and is where a frame
# begins and ends. It is the object that makes the manual pieces of items 4
# and 6 sequence correctly without the caller having to remember the order.
#
# ## Errors arrive as data, never as a raise
#
# `Clay_ErrorHandler` is **not shaped like the measure-text callback**, and
# ADR-0001 item 4 is emphatic about it:
#
#     typedef struct {
#         void (*errorHandlerFunction)(Clay_ErrorData errorText);
#         void *userData;
#     } Clay_ErrorHandler;
#
# The function takes *only* `Clay_ErrorData`. There is no second `userData`
# parameter -- the pointer arrives **inside the struct**, as
# `Clay_ErrorData.userData`, having been copied there by Clay from
# `Clay_ErrorHandler.userData`. Binding this by analogy with
# `Clay_SetMeasureTextFunction`, which really does take a separate
# `userData`, reads a garbage second argument.
#
# What the handler does with an error is append it to `#errors` and, if one
# is set, hand it to `#on_error`. It does not raise:
# `ErrorType::ArenaCapacityExceeded` is a runtime condition a caller has to
# be able to act on, not a programmer error to panic over. And a raise here
# would be worse than useless -- the frame underneath is C.
#
# ## One context is current, and `Context` does not switch back
#
# `Clay_Initialize` calls `Clay_SetCurrentContext` internally, so the most
# recently constructed `Context` is the one Clay will act on.
# `LibClay.set_current_context` is bound at the FFI layer, but `Context`
# does not use it to switch back to an older context: Clay's measure
# function is process-global (see below), so the older context's would have
# to be restored with it, and nothing here does that yet. Rather than let
# that be a silent wrong-context frame -- exactly the class of
# silent-wrong-answer failure this shard is built to avoid -- `#layout`
# raises `Context::NotCurrent` when it is not the live one.
#
# ## Clay's measure function is process-global
#
# See the header of `text.cr`. Because `Clay__MeasureText` is a file-scope
# global rather than a context field, constructing a `Context` clears it: a
# fresh context measures nothing until you tell it how, which is both the
# honest default and what makes
# `ErrorType::TextMeasurementFunctionNotProvided` reachable at all.
#
# ## Why freeing the current context does not free its arena immediately
#
# `Clay__currentContext` is a raw `Clay_Context *` into the arena, and
# `#free` does not reset it. Two exported functions then read through that
# pointer before any new context exists:
#
#     Clay_MinMemorySize()   ext/clay.h:3875 -- currentContext->maxElementCount
#     Clay_Initialize(...)   ext/clay.h:3992 -- oldContext->maxElementCount
#
# The arena is 6133248 bytes, which is well past glibc's mmap threshold, so
# `LibC.free` **unmaps** it. Reading the stale pointer afterwards is not a
# garbage value, it is a segfault -- measured, not assumed: freeing a
# current context's arena and then calling `Clay_MinMemorySize()` crashes
# inside `Clay_MinMemorySize`.
#
# So `#free` on the *current* context retires its arena instead of
# releasing it, and the retired arena is released by the next
# `Clay_Initialize`, once Clay's global points somewhere else. The cost is
# one arena's worth of address space held after the last context is freed.
# The alternative is a crash in a function that looks like a pure query.
#
# `LibClay.set_current_context` has been bound since this was written, and
# calling it with a null pointer before releasing the arena makes both of
# those functions safe again. `#free` could do that and release the arena
# at once; the retired-arena path is kept for 0.1.0 because it is the one
# the spec suite covers.
require "./lib_clay"
require "./arena"
require "./text"

module ClayCR
  # One error Clay reported, as data.
  #
  # `type` is the discriminator worth branching on (`ArenaCapacityExceeded`
  # is recoverable by re-initialising with a bigger arena;
  # `TextMeasurementFunctionNotProvided` is a setup bug); `message` is
  # Clay's own English, copied out of the `Clay_String` before the pointer
  # goes anywhere.
  struct Error
    getter type : LibClay::ErrorType
    getter message : String

    def initialize(@type : LibClay::ErrorType, @message : String)
    end

    def to_s(io : IO) : Nil
      io << type << ": " << message
    end

    def inspect(io : IO) : Nil
      io << "#<ClayCR::Error " << type << " " << message.inspect << '>'
    end
  end

  class Context
    # What actually rides through `Clay_ErrorHandler.userData`.
    #
    # It would be simpler to box the `Context` itself, and that is what an
    # earlier draft did. It does not compile: the boxed pointer has to exist
    # *before* `Clay_Initialize`, because it goes into the handler struct
    # that call takes -- and letting `self` escape before every instance
    # variable is assigned makes Crystal abandon its direct-initialization
    # analysis ("Indirect initialization is not supported", reported against
    # whichever ivar happens to be assigned last, which is a thoroughly
    # misleading place to be sent).
    #
    # So this is boxed instead. It is constructed without `self`, handed to
    # Clay, and only pointed back at the `Context` once the constructor is
    # otherwise done. `#free` nulls it, which also means a stale callback
    # cannot reach a freed context.
    class ErrorSink
      property context : Context?
    end

    # Raised on any use of a context whose arena has been freed.
    class Freed < Exception
    end

    # Raised by `#layout` when Clay's current context is some other
    # `Context`. See the note at the top of this file.
    class NotCurrent < Exception
    end

    # Raised by `#layout` when a frame is already open on this context.
    class Reentrant < Exception
    end

    # The error handler Clay is given. Captures nothing -- the `Context`
    # rides through `userData`, which for *this* callback means
    # `ErrorData#user_data` and not a second parameter.
    #
    # Ends in a `rescue` (ADR-0001 item 4): the caller of this proc is a C
    # frame, and a Crystal exception unwinding into it is undefined
    # behaviour rather than an error you get to see.
    ERROR_HANDLER = ->(data : LibClay::ErrorData) do
      begin
        unless data.user_data.null?
          Box(ErrorSink).unbox(data.user_data).context.try &.record_error(data)
        end
      rescue
        # Deliberately swallowed. There is nowhere to put it.
      end
      nil
    end

    @@current : Context? = nil

    # An arena whose `Context` has been freed but which Clay's global
    # `Clay__currentContext` may still be pointing into. See the note at the
    # top of this file. At most one exists at a time.
    @@retired : Arena? = nil

    # The context Clay will actually act on, or nil if none has been made.
    def self.current : Context?
      @@current
    end

    # True while an arena is being held mapped purely because Clay's global
    # still points into it. Exposed so the situation is observable rather
    # than folklore.
    def self.retired_arena? : Bool
      !@@retired.nil?
    end

    # :ditto:
    def self.current! : Context
      @@current || raise NotCurrent.new(
        "No ClayCR::Context is live: none has been created, or the current " \
        "one was freed. Clay's element functions all read a current context " \
        "and dereference it without a null check."
      )
    end

    getter arena : Arena

    # Every error Clay has reported since the last `#clear_errors`, oldest
    # first. Errors are data (ADR-0001 item 4); nothing here raises on your
    # behalf.
    getter errors : Array(Error)

    # Called as each error arrives, in addition to `#errors` accumulating
    # it. Runs inside a C callback, so anything it raises is caught and
    # dropped -- put nothing load-bearing in it.
    property on_error : Proc(Error, Nil)?

    # The measurer currently installed, if any. Held strongly so that the
    # box Clay is pointing at cannot be collected.
    getter measurer : Measurer?

    # The render commands produced by the most recent `#layout`, including
    # a `#layout` whose block raised.
    getter commands : LibClay::RenderCommandArray

    getter width : Float32
    getter height : Float32

    @pointer : LibClay::Context
    # `@sink` and `@measurer` are the *strong references*; `@sink_box` and
    # `@measurer_box` are those same objects as the `Void*` Clay stores.
    #
    # Both halves matter, and the reason is a sharp edge in `Box`: for a
    # reference type `T`, `Box.box(x)` is `x.as(Void*)` and
    # `Box(T).unbox(p)` is `p.as(T)` -- there is **no wrapper object at
    # all**. Holding a `Box(T).new(x)` instance and giving Clay a pointer to
    # *it* type-confuses the unbox on the way back: the callback reads a
    # `Box` as though it were a `Measurer`, and the first ivar access
    # segfaults. Measured, from a `Box(T).new(x)` that never round-tripped.
    #
    # So the pointer Clay gets is the object's own address, and keeping the
    # object reachable from Crystal is the only thing that keeps that
    # address valid -- the GC cannot see Clay's copy.
    @sink : ErrorSink
    @sink_box : Void*
    @measurer_box : Void*
    @retained : Array(String)
    @in_layout : Bool
    @freed : Bool

    def initialize(width : Number, height : Number, @arena : Arena = Arena.new)
      @errors = [] of Error
      @retained = [] of String
      @in_layout = false
      @freed = false
      @width = width.to_f32
      @height = height.to_f32
      @commands = LibClay::RenderCommandArray.new
      @measurer = nil
      @measurer_box = Pointer(Void).null
      @on_error = nil

      sink = ErrorSink.new
      @sink = sink
      @sink_box = Box.box(sink)

      handler = LibClay::ErrorHandler.new
      handler.error_handler_function = ERROR_HANDLER
      handler.user_data = @sink_box

      pointer = LibClay.initialize(
        @arena,
        LibClay::Dimensions.new(width: @width, height: @height),
        handler
      )
      raise "Clay_Initialize returned NULL for a #{@arena.capacity}-byte arena" if pointer.null?
      @pointer = pointer

      # Every instance variable is assigned by this line, and not before it.
      # See `ErrorSink` -- letting `self` escape any earlier does not
      # compile.
      sink.context = self
      @@current = self

      # `Clay_Initialize` has just read the previous context (for
      # `maxElementCount`) and moved Clay's global into *this* arena, so the
      # retired one is finally unreachable from C and can go back to the OS.
      if retired = @@retired
        @@retired = nil
        retired.free
      end

      # Clay's measure function is a process-wide global, so a new context
      # would otherwise inherit whatever the previous one installed --
      # along with a `userData` pointing at the previous context's measurer.
      LibClay.set_measure_text_function(Text::NULL_CALLBACK, Pointer(Void).null)
    end

    # Construct, yield, free in an `ensure`.
    def self.open(width : Number, height : Number, arena : Arena = Arena.new, &)
      context = new(width, height, arena)
      begin
        yield context
      ensure
        context.free
      end
    end

    # True once `#free` has run. Not the same as `arena.freed?` -- a freed
    # current context keeps its arena mapped until the next
    # `Clay_Initialize`.
    def freed? : Bool
      @freed
    end

    def current? : Bool
      @@current == self
    end

    def in_layout? : Bool
      @in_layout
    end

    # Resize the layout root. Cheap; call it on every window resize.
    def resize(width : Number, height : Number) : Nil
      check_usable!
      @width = width.to_f32
      @height = height.to_f32
      LibClay.set_layout_dimensions(LibClay::Dimensions.new(width: @width, height: @height))
    end

    # Install the function Clay calls to measure a run of text.
    #
    # The block receives a `TextSlice` -- a view over borrowed, **not
    # null-terminated** bytes, valid only for the duration of the call --
    # and a copy of the `Clay_TextElementConfig` that applies. It must
    # return a `LibClay::Dimensions`.
    #
    # The config is passed **by value** rather than as the `*` Clay hands
    # over, for the same reason `TextSlice` expires: a pointer that is only
    # valid inside the callback is a use-after-free waiting to be kept.
    # It is 40 bytes.
    def measure_text(record : Bool = false, &block : Measurer::Fn) : Measurer
      check_usable!
      require_current!
      measurer = Measurer.new(block, record)
      @measurer = measurer
      @measurer_box = Box.box(measurer)
      LibClay.set_measure_text_function(Text::CALLBACK, @measurer_box)
      measurer
    end

    # Put Clay back into its "no measure function" state -- which is what
    # produces `ErrorType::TextMeasurementFunctionNotProvided` on a frame
    # containing text.
    def clear_measure_text_function : Nil
      check_usable!
      require_current!
      @measurer = nil
      @measurer_box = Pointer(Void).null
      LibClay.set_measure_text_function(Text::NULL_CALLBACK, Pointer(Void).null)
    end

    # Run one frame: `Clay_BeginLayout`, the block, `Clay_EndLayout`.
    #
    # `Clay_EndLayout` is in an `ensure`, so a raise escaping the block
    # still ends the frame. That matters less than it looks --
    # `Clay_BeginLayout` re-allocates all of Clay's ephemeral state
    # (`ext/clay.h:2150`), so the *next* frame would have been clean
    # regardless -- but it means the exception arrives with Clay in a
    # defined state rather than mid-frame, and `#commands` still reflects
    # what was built.
    #
    # The `ensure` that actually earns its keep is the one in
    # `ClayCR.element`; see `element.cr`.
    def layout(&) : LibClay::RenderCommandArray
      check_usable!
      require_current!
      raise Reentrant.new("A layout frame is already open on this context") if @in_layout

      @in_layout = true
      LibClay.begin_layout
      begin
        yield self
      ensure
        @in_layout = false
        @commands = LibClay.end_layout
        @retained.clear
      end
      @commands
    end

    # Number of render commands from the last frame.
    def command_count : Int32
      @commands.length
    end

    # Bounds-checked access to the last frame's commands, through Clay's own
    # `Clay_RenderCommandArray_Get`.
    #
    # Deliberately raw. ADR-0001 item 8's Crystal variant lives in
    # `render_command.cr`, which this file does not depend on.
    def command(index : Int32) : LibClay::RenderCommand
      raise IndexError.new if index < 0 || index >= @commands.length
      array = @commands
      LibClay.render_command_array_get(pointerof(array), index).value
    end

    def errors? : Bool
      !@errors.empty?
    end

    def clear_errors : Nil
      @errors.clear
    end

    # True if Clay reported at least one error of this type since the last
    # `#clear_errors`.
    def error?(type : LibClay::ErrorType) : Bool
      @errors.any? { |error| error.type == type }
    end

    # Keep a Crystal `String` alive until the end of the current frame.
    #
    # Clay stores the `char *` out of every `Clay_String` it is given --
    # element id strings land in `layoutElementIdStrings`, text bodies in
    # `textElementData` -- and reads them again in `Clay_EndLayout`. Crystal
    # *literals* are statically allocated and safe, but an interpolated
    # string is GC memory with no reference Clay's arena can be scanned for.
    #
    # Cleared at the end of each frame, so a string retained before a frame
    # survives that frame and not the one after it.
    def retain(string : String) : String
      @retained << string
      string
    end

    # How many strings this frame is holding on Clay's behalf.
    #
    # Exposed so `spec/text_spec.cr` can assert the retention *mechanism*
    # deterministically. A GC-based spec cannot: Crystal's collector scans
    # the stack conservatively, so a string whose only reference is a dead
    # stack slot usually survives a `GC.collect` anyway, and the spec passes
    # whether or not this list exists. That makes "it did not crash"
    # worthless as evidence here, and this counter the real check.
    def retained_count : Int32
      @retained.size
    end

    # Drop the context and release its arena.
    #
    # Idempotent. Clears Clay's measure function first, because its
    # `userData` points at a box owned by this context, and the function
    # pointer is a process-wide global that would otherwise outlive us.
    #
    # If this is Clay's current context the arena is **retired rather than
    # freed** -- see the note at the top of this file. It is released by the
    # next `Context.new`, or by `Context.release_retired_arena` if you know
    # no further Clay call is coming.
    def free : Bool
      return false if @freed
      @freed = true
      # Clay's copy of the handler's `userData` outlives this call; nulling
      # the sink is what stops a late error callback reaching a dead context.
      @sink.context = nil
      @measurer = nil
      @measurer_box = Pointer(Void).null
      @retained.clear
      @commands = LibClay::RenderCommandArray.new

      if current?
        LibClay.set_measure_text_function(Text::NULL_CALLBACK, Pointer(Void).null)
        @@current = nil
        # Anything previously retired is not what Clay's global points at
        # any more -- this arena is -- so the older one can go now.
        previous = @@retired
        @@retired = @arena
        previous.free if previous
      else
        @arena.free
      end
      true
    end

    # Release a retired arena, asserting that no further Clay call will be
    # made until a new `Context` exists.
    #
    # Calling `Clay_MinMemorySize` or `Clay_Initialize` after this and
    # before a new context is a segfault, not a wrong answer. It is here for
    # shutdown, and for making the retention visible in a spec.
    def self.release_retired_arena : Bool
      retired = @@retired
      return false unless retired
      @@retired = nil
      retired.free
    end

    # :nodoc:
    #
    # Called from `ERROR_HANDLER`, inside a C frame. Everything it touches
    # has to be allocation-safe and raise-free; `on_error` is called inside
    # its own `rescue` for that reason.
    def record_error(data : LibClay::ErrorData) : Nil
      text = data.error_text
      message =
        if text.chars.null? || text.length <= 0
          ""
        else
          String.new(Pointer(UInt8).new(text.chars.address), text.length)
        end
      error = Error.new(data.error_type, message)
      @errors << error
      if handler = @on_error
        begin
          handler.call(error)
        rescue
          # An `on_error` that raises must not take the C frame with it.
        end
      end
    end

    private def check_usable! : Nil
      raise Freed.new("This ClayCR::Context has been freed") if @freed
    end

    private def require_current! : Nil
      return if current?
      raise NotCurrent.new(
        "Another ClayCR::Context was created after this one and is the one " \
        "Clay will act on. ClayCR::Context does not switch back to an " \
        "older context."
      )
    end

    def to_s(io : IO) : Nil
      io << "#<ClayCR::Context " << @width << 'x' << @height
      io << " errors=" << @errors.size
      io << " freed" if freed?
      io << '>'
    end
  end
end
