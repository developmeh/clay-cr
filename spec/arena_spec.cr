require "./spec_helper"
require "../src/clay-cr/arena"

# ADR-0001 item 6. The arena is `LibC.malloc`, freed explicitly, invisible to
# the GC -- and the two ways manual memory goes wrong have to be made hard
# rather than merely documented, because getting it wrong here *presents as
# garbled layout rather than as a crash*.
describe ClayCR::Arena do
  describe ".min_capacity" do
    it "is Clay_MinMemorySize, not a guess" do
      ClayCR::Arena.min_capacity.should eq LibClay.min_memory_size
    end

    it "is 6133248 at this build's settings" do
      # Recorded so that a Clay configuration change (maxElementCount,
      # maxMeasureTextCacheWordCount) shows up as a failing spec rather than
      # as a quietly bigger allocation.
      ClayCR::Arena.min_capacity.should eq 6133248_u32
    end
  end

  describe "#to_unsafe" do
    it "hands Clay a Clay_Arena with the malloc'd block and the full capacity" do
      ClayCR::Arena.open do |arena|
        value = arena.to_unsafe
        value.capacity.should eq arena.capacity
        value.memory.null?.should be_false
        value.next_allocation.should eq 0
      end
    end

    it "is the only way to the memory, so use-after-free raises here" do
      arena = ClayCR::Arena.new
      arena.free
      expect_raises(ClayCR::Arena::Freed) { arena.to_unsafe }
    end
  end

  describe "#free" do
    it "is idempotent, which is what makes a double free impossible" do
      arena = ClayCR::Arena.new
      arena.freed?.should be_false
      arena.free.should be_true
      arena.freed?.should be_true
      # The second, third and fourth calls reach LibC.free zero times.
      arena.free.should be_false
      arena.free.should be_false
      arena.free.should be_false
    end
  end

  describe ".open" do
    it "frees on the way out" do
      captured = nil.as(ClayCR::Arena?)
      ClayCR::Arena.open { |arena| captured = arena }
      captured.not_nil!.freed?.should be_true
    end

    it "frees even when the block raises" do
      captured = nil.as(ClayCR::Arena?)
      expect_raises(Exception, "boom") do
        ClayCR::Arena.open do |arena|
          captured = arena
          raise "boom"
        end
      end
      captured.not_nil!.freed?.should be_true
    end
  end

  describe "sizing" do
    it "refuses a capacity below Clay_MinMemorySize" do
      # Clay would accept this and report ArenaCapacityExceeded through the
      # error handler, at runtime, after it had already failed to allocate.
      # Failing at construction is strictly earlier.
      expect_raises(ArgumentError, /at least #{LibClay.min_memory_size} bytes/) do
        ClayCR::Arena.new(1024)
      end
    end

    it "accepts a capacity above the minimum" do
      ClayCR::Arena.open(LibClay.min_memory_size + 4096) do |arena|
        arena.capacity.should eq LibClay.min_memory_size + 4096
      end
    end
  end
end
