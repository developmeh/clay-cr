# Text measurement (ADR-0001 items 4 and 5).
#
# Clay does not know how to measure text and does not want to. It calls back
# out, during layout, once per uncached word plus once for the space
# character, and asks how wide and tall a run of bytes is. Two constraints
# shape everything in this file.
#
# **The bytes are borrowed.** `Clay_StringSlice` is `{length, chars,
# baseChars}` and is **not null-terminated**; `chars` points into the string
# the caller handed to `Clay__OpenTextElement`, and is valid only for the
# duration of the call. `String.new(chars, length)` -- the obvious thing --
# allocates a Crystal `String` per measurement on Clay's hot path, which
# ADR-0001 item 5 rejects. So the callback receives a `TextSlice`: a view
# over the borrowed bytes, from which `#bytes` hands out a `Bytes` that costs
# nothing (`Slice` is a struct).
#
# A `Bytes` that outlives the callback is a use-after-free, and item 5 says
# the API must make retaining one hard. It cannot make it *impossible* --
# `Bytes` is copyable -- so instead every `TextSlice` carries the generation
# it was created in, and `SliceGuard` invalidates that generation when the
# call returns. Retaining the slice is allowed; *reading* it afterwards
# raises `TextSlice::Expired`. The failure is loud and at the call site,
# instead of silent and in freed memory.
#
# **The callback may not capture and may not raise.** Crystal converts only
# non-closure procs to C function pointers, so `CALLBACK` below closes over
# nothing and the real measuring function rides through `userData` as a
# boxed `Measurer` (ADR-0001 item 4). And a Crystal exception unwinding into
# a C frame is undefined behaviour, so `Measurer#call` ends in a `rescue`
# that yields zero dimensions rather than letting anything escape.
#
# ## Clay's measure function is a global, not a context field
#
# `Clay_SetMeasureTextFunction` (`ext/clay.h:1309`, `:3897`) writes the
# function pointer to the file-scope `Clay__MeasureText` and only the
# `userData` to `context->measureTextUserData`. So the function pointer is
# shared by every context in the process, and the last call wins. It also
# dereferences the current context, so it cannot be called before
# `Clay_Initialize` -- doing so segfaults. `Context` handles both facts;
# they are recorded here because neither is visible in the header's
# signature.
require "./lib_clay"

module ClayCR
  # Tracks whether the borrowed bytes handed to a measure callback are still
  # inside that callback.
  #
  # One guard is allocated per `Measurer` and reused for every call, so the
  # hot path allocates nothing. Freshness is a monotonic counter rather than
  # a per-call object: a `TextSlice` kept from call N still holds generation
  # N, and by call N+1 that no longer matches.
  class SliceGuard
    getter generation : UInt64 = 0_u64
    @active : Bool = false

    # :nodoc:
    def begin_call : UInt64
      @generation &+= 1_u64
      @active = true
      @generation
    end

    # :nodoc:
    def end_call : Nil
      @active = false
    end

    def valid?(generation : UInt64) : Bool
      @active && generation == @generation
    end
  end

  # A view over the bytes Clay is asking about. Borrowed, not owned, and
  # only readable for the duration of the measure callback.
  #
  # A `struct`, so handing one to the measuring proc costs no allocation.
  struct TextSlice
    # Raised when a `TextSlice` is read after the callback that produced it
    # has returned -- i.e. exactly the use-after-free ADR-0001 item 5 warns
    # about, converted into an exception.
    class Expired < Exception
    end

    # Number of bytes in the run. Not a character count: Clay slices on
    # spaces and newlines and knows nothing about UTF-8.
    getter size : Int32

    # :nodoc:
    def initialize(@chars : LibC::Char*, @size : Int32, @guard : SliceGuard, @generation : UInt64)
    end

    # True while the owning callback is still on the stack.
    def valid? : Bool
      @guard.valid?(@generation)
    end

    # The borrowed bytes.
    #
    # `Slice` is a struct built from a pointer and a length, so this
    # allocates nothing -- which is the point of item 5. It is `read_only`
    # because the memory belongs to whoever passed the string to
    # `ClayCR.text`.
    #
    # Raises `Expired` if the callback has returned.
    def bytes : Bytes
      check!
      Slice.new(Pointer(UInt8).new(@chars.address), @size, read_only: true)
    end

    # :ditto:
    def to_slice : Bytes
      bytes
    end

    def [](index : Int) : UInt8
      check!
      raise IndexError.new if index < 0 || index >= @size
      @chars[index].unsafe_as(UInt8)
    end

    def each_byte(& : UInt8 ->) : Nil
      check!
      @size.times { |i| yield @chars[i].unsafe_as(UInt8) }
    end

    def empty? : Bool
      @size == 0
    end

    # Copies the borrowed bytes into a Crystal `String`.
    #
    # **This is the allocation ADR-0001 item 5 exists to keep off the hot
    # path.** It is here because a spec, an error message or a debug print
    # is a perfectly good reason to want one; it is not here so that a
    # measuring function can start with it.
    def to_s : String
      check!
      String.new(Pointer(UInt8).new(@chars.address), @size)
    end

    def to_s(io : IO) : Nil
      io << to_s
    end

    def ==(other : String) : Bool
      return false unless valid?
      return false unless other.bytesize == @size
      bytes == other.to_slice
    end

    private def check! : Nil
      return if @guard.valid?(@generation)
      raise Expired.new(
        "This TextSlice is borrowed from Clay and is only valid inside the " \
        "measure-text callback that produced it. Reading it here would be a " \
        "use-after-free (ADR-0001 item 5). Copy what you need with #to_s or " \
        "#bytes.dup before returning."
      )
    end
  end

  # What actually rides through Clay's `userData`.
  #
  # Holds the user's measuring proc plus the one reusable `SliceGuard`, and
  # is the layer where "no Crystal exception may cross back into C" is
  # enforced.
  class Measurer
    alias Fn = Proc(TextSlice, LibClay::TextElementConfig, LibClay::Dimensions)

    # Every measurement this measurer was asked for, when `record?` is on.
    # Off by default: it is a spec/debugging affordance, and recording on
    # the hot path is the opposite of what item 5 asks for.
    getter calls : Array(String)

    # The last exception the user's proc raised, if any. Kept as data for
    # the same reason `Context` keeps errors as data: a raise inside a C
    # callback cannot be propagated, but it must not be swallowed silently
    # either.
    getter last_error : Exception?

    property? record : Bool

    def initialize(@fn : Fn, @record : Bool = false)
      @guard = SliceGuard.new
      @calls = [] of String
      @last_error = nil
    end

    # :nodoc:
    #
    # Called from the C callback. Returns zero dimensions rather than
    # raising, always.
    def call(slice : LibClay::StringSlice, config : LibClay::TextElementConfig*) : LibClay::Dimensions
      generation = @guard.begin_call
      begin
        text = TextSlice.new(slice.chars, slice.length, @guard, generation)
        @calls << text.to_s if @record
        configuration = config.null? ? LibClay::TextElementConfig.new : config.value
        @fn.call(text, configuration)
      rescue error
        @last_error = error
        LibClay::Dimensions.new(width: 0.0_f32, height: 0.0_f32)
      ensure
        @guard.end_call
      end
    end
  end

  module Text
    extend self

    # The C function pointer Clay is handed. Captures nothing; the
    # `Measurer` arrives as `user_data`.
    #
    # ADR-0001 item 4: the body ends in a `rescue`. `Measurer#call` already
    # rescues, so the only thing left that can raise here is `Box.unbox`
    # against a pointer that is not a boxed `Measurer` -- which is exactly
    # the case worth surviving rather than crashing on.
    CALLBACK = ->(slice : LibClay::StringSlice, config : LibClay::TextElementConfig*, user_data : Void*) do
      dimensions = LibClay::Dimensions.new(width: 0.0_f32, height: 0.0_f32)
      begin
        unless user_data.null?
          dimensions = Box(Measurer).unbox(user_data).call(slice, config)
        end
      rescue
        # Deliberately swallowed: this frame's caller is C.
      end
      dimensions
    end

    # A null function pointer, for putting Clay back into its "no measure
    # function has been set" state.
    #
    # Needed because `Clay__MeasureText` is a process-wide global (see the
    # header comment): without this, one context that sets a measure
    # function leaves every later context measuring through it, and
    # `ErrorType::TextMeasurementFunctionNotProvided` becomes unreachable.
    NULL_CALLBACK = Proc(LibClay::StringSlice, LibClay::TextElementConfig*, Void*, LibClay::Dimensions)
      .new(Pointer(Void).null, Pointer(Void).null)

    # A `Clay_TextElementConfig`, spelled out.
    #
    # This mirrors Clay's own `CLAY_TEXT_CONFIG` macro rather than proposing
    # an ergonomics scheme -- ADR-0001 leaves config ergonomics
    # (NamedTuple vs builder vs mapped struct) open on purpose, and this
    # file does not close it.
    def config(
      font_id : Int = 0,
      font_size : Int = 0,
      letter_spacing : Int = 0,
      line_height : Int = 0,
      color : LibClay::Color = LibClay::Color.new,
      wrap_mode : LibClay::TextElementConfigWrapMode = LibClay::TextElementConfigWrapMode::Words,
      alignment : LibClay::TextAlignment = LibClay::TextAlignment::Left,
      user_data : Void* = Pointer(Void).null,
    ) : LibClay::TextElementConfig
      configuration = LibClay::TextElementConfig.new
      configuration.user_data = user_data
      configuration.text_color = color
      configuration.font_id = font_id.to_u16
      configuration.font_size = font_size.to_u16
      configuration.letter_spacing = letter_spacing.to_u16
      configuration.line_height = line_height.to_u16
      configuration.wrap_mode = wrap_mode
      configuration.text_alignment = alignment
      configuration
    end
  end
end
