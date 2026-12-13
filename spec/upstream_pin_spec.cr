require "spec"
require "digest/sha256"
require "../src/clay-cr"

# The pin in `ext/clay.pin` is only worth anything if `ext/clay.h` is the
# file it describes. These run offline, on every `crystal spec`, so a
# header edited by hand or a pin edited without its header fails here.
# `just upstream-verify` is the other half: it compares both with upstream.
describe "the vendored Clay" do
  header = File.join(__DIR__, "..", "ext", "clay.h")

  it "is the file ext/clay.pin describes" do
    Digest::SHA256.new.file(header).hexfinal.should eq(ClayCR::CLAY_SHA256)
  end

  it "is pinned to a full commit id" do
    ClayCR::CLAY_COMMIT.should match(/\A[0-9a-f]{40}\z/)
  end

  it "declares the version its tag names" do
    # A release tag is `v` plus the header's own `// VERSION:` line. A pin
    # that is not a release tag (a branch, for looking ahead) has no such
    # promise to keep, so there is nothing to assert for it.
    if md = ClayCR::CLAY_VERSION.match(/\Av(\d+(\.\d+)*)\z/)
      File.read_lines(header).first.should eq("// VERSION: #{md[1]}")
    end
  end
end

describe "ClayCR::VERSION" do
  it "is the version in shard.yml" do
    shard = File.read(File.join(__DIR__, "..", "shard.yml"))
    shard.should contain("\nversion: #{ClayCR::VERSION}\n")
    ClayCR::VERSION.should match(/\A\d+\.\d+\.\d+\z/)
  end
end
