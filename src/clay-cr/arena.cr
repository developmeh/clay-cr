# The arena Clay lives in (ADR-0001 item 6).
#
# Clay does one allocation for its whole life: a block of memory the caller
# owns, handed over at `Clay_Initialize` and written into for the life of the
# context. ADR-0001 item 6 decides that block is `LibC.malloc`, sized from
# `Clay_MinMemorySize()`, and never a Crystal `Bytes` -- the GC cannot see
# across the FFI boundary, and an arena collected out from under Clay is a
# use-after-free that **presents as garbled layout rather than as a crash**.
#
# Which is the whole reason this is a class and not a `Void*` in `Context`.
# The two ways to get manual memory wrong both have to be made hard:
#
#   - **double free** -- `#free` is idempotent. It nulls the pointer before
#     handing it to `LibC.free`, so a second call is a no-op that returns
#     `false` rather than a heap corruption.
#   - **use after free** -- every read of the memory goes through
#     `#to_unsafe`, which raises `Arena::Freed`. There is no accessor that
#     hands out the raw pointer without that check.
#
# `#finalize` is present and is deliberately *not* the intended path. A
# finalizer runs at a time the GC picks, and the thing it would free is the
# memory Clay's current context is still pointing at; relying on it is how
# you get the garbled-layout failure by a different route. Use
# `Arena.open`, or `Context#free`, and treat `#finalize` as the backstop for
# a leak rather than as the design.
#
# **Known sharp edge, stated rather than hidden:** a `Context` that is
# dropped without `#free` can have its arena finalized while Clay's global
# still points into it, and the next Clay call then crashes. `Context` has
# no finalizer of its own precisely because adding one would make the
# ordering between the two unspecified rather than merely unlucky. The API
# pushes you at `Context.open`/`Context#free`, which sequence it properly.
require "./lib_clay"

module ClayCR
  class Arena
    # Raised by `#to_unsafe` when the backing memory has already been freed.
    #
    # This exists so that the use-after-free is a Crystal exception at the
    # call site rather than Clay quietly reading freed memory and laying out
    # nonsense.
    class Freed < Exception
    end

    # The number of bytes `Clay_MinMemorySize()` asks for at this build's
    # settings. 6133248 on x86_64-linux at Clay's defaults (8192 elements,
    # 16384 cached measured words).
    #
    # ADR-0001 item 6: size from this, never from a guess. It is read every
    # call rather than memoised because it is a function of Clay's compiled
    # configuration, not of this shard.
    def self.min_capacity : UInt32
      LibClay.min_memory_size
    end

    # Bytes handed to `LibC.malloc`. Never changes for the life of the arena.
    getter capacity : LibC::SizeT

    @memory : Void*

    def initialize(capacity : Int = LibClay.min_memory_size)
      minimum = LibClay.min_memory_size
      if capacity < minimum
        raise ArgumentError.new(
          "Clay needs at least #{minimum} bytes (Clay_MinMemorySize), got #{capacity}. " \
          "An undersized arena is not a build error -- Clay reports it as " \
          "ErrorType::ArenaCapacityExceeded at runtime, after it has already " \
          "failed to allocate."
        )
      end

      @capacity = LibC::SizeT.new(capacity)
      memory = LibC.malloc(@capacity)
      raise "LibC.malloc(#{@capacity}) returned NULL; cannot create a Clay arena" if memory.null?
      @memory = memory
    end

    # Allocate, yield, and free in an `ensure` -- including when the block
    # raises.
    #
    # This is the intended shape. It is the only one where forgetting `#free`
    # is impossible rather than merely discouraged.
    def self.open(capacity : Int = LibClay.min_memory_size, &)
      arena = new(capacity)
      begin
        yield arena
      ensure
        arena.free
      end
    end

    # True once the backing memory has been handed to `LibC.free`.
    def freed? : Bool
      @memory.null?
    end

    # The `Clay_Arena` value to pass to `Clay_Initialize`.
    #
    # Built through `Clay_CreateArenaWithCapacityAndMemory` rather than by
    # filling the struct here, so that whatever that function chooses to do
    # with `nextAllocation` stays Clay's business and not a transcription
    # this shard has to keep in step.
    #
    # Raises `Freed` after `#free`. This is the use-after-free guard and it
    # is the reason `@memory` has no public reader.
    def to_unsafe : LibClay::Arena
      raise Freed.new("Clay arena has already been freed") if freed?
      LibClay.create_arena_with_capacity_and_memory(@capacity, @memory)
    end

    # Release the memory. Idempotent: returns `true` the first time, `false`
    # every time after.
    #
    # The pointer is nulled *before* `LibC.free` so that even a concurrent
    # `#to_unsafe` sees a freed arena rather than a live pointer into a dead
    # block.
    #
    # Freeing an arena a live `Clay_Context` is still using leaves Clay's
    # internal `Clay__currentContext` dangling, and at this size `LibC.free`
    # unmaps rather than recycles -- so the next `Clay_MinMemorySize()`
    # segfaults inside a function that looks like a pure query. Measured.
    # `Context#free` is what sequences this correctly; prefer it.
    def free : Bool
      memory = @memory
      return false if memory.null?
      @memory = Pointer(Void).null
      LibC.free(memory)
      true
    end

    # Backstop only -- see the note at the top of this file. An arena that
    # reaches its finalizer was leaked; the finalizer stops that leak from
    # being permanent, and cannot make it safe.
    def finalize
      free
    end

    def to_s(io : IO) : Nil
      io << "#<ClayCR::Arena capacity=" << @capacity
      io << (freed? ? " freed>" : ">")
    end
  end
end
