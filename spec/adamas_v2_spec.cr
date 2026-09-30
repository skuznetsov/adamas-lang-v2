require "./spec_helper"

class OpaqueNodeTable
  getter arena_id : AdamasV2::ArenaId
  getter size : Int64

  @values : Array(String)

  def initialize(revision : AdamasV2::SourceRevision, role : String, values : Array(String))
    @arena_id = AdamasV2::ArenaId.create(revision, role)
    @values = values.dup
    @size = @values.size.to_i64
  end

  def ref(index : Int64) : AdamasV2::NodeRef
    AdamasV2::NodeRef.new(@arena_id, index)
  end

  def dereference(reference : AdamasV2::NodeRef) : String
    reference.validate_for!(@arena_id, @size)
    @values[reference.index.to_i32]
  end
end

describe AdamasV2 do
  it "keeps the r0 foundation objects bound while an edited r1 becomes current" do
    unit = AdamasV2::SourceUnitKey.new("workspace-1", "mem://workspace/a.cr", "root-1")
    r0 = AdamasV2::SourceRevision.capture(unit, "old source".to_slice)
    r1 = AdamasV2::SourceRevision.capture(unit, "new source".to_slice)
    r0.id.should_not eq(r1.id)

    r0_span = AdamasV2::SourceSpan.new(r0, 0, 3)
    r1_span = AdamasV2::SourceSpan.new(r1, 0, 3)
    r0_span.validate_for!(r0)
    r1_span.validate_for!(r1)
    expect_raises(ArgumentError) { r0_span.validate_for!(r1) }

    r0_table = OpaqueNodeTable.new(r0, "parse", ["old-root"] of String)
    r1_table = OpaqueNodeTable.new(r1, "parse", ["new-root"] of String)
    r0_ref = r0_table.ref(0)
    r0_table.dereference(r0_ref).should eq("old-root")
    expect_raises(AdamasV2::NodeRef::OwnerMismatchError) do
      r1_table.dereference(r0_ref)
    end
    r0.bytes.should eq("old source".to_slice)
    r0_table.dereference(r0_ref).should eq("old-root")

    malformed = Bytes[0x6f, 0xff, 0x6b]
    invalid_revision = AdamasV2::SourceRevision.capture(unit, malformed)
    invalid_revision.bytes.should eq(malformed)
    invalid_revision.valid_utf8?.should be_false
    expect_raises(ArgumentError) { AdamasV2::SourceSpan.new(invalid_revision, 0, 1) }
    expect_raises(ArgumentError) { AdamasV2::ArenaId.create(invalid_revision, "parse") }
  end

  describe AdamasV2::SourceUnitKey do
    it "compares opaque identity values and preserves the URI verbatim" do
      uri = "mem://workspace/a%2Fb.cr?raw=%2f"
      key = AdamasV2::SourceUnitKey.new("workspace-1", uri, "root-1")

      AdamasV2::SourceUnitKey.new("workspace-1", uri, "root-1").should eq(key)
      AdamasV2::SourceUnitKey.new("workspace-2", uri, "root-1").should_not eq(key)
      AdamasV2::SourceUnitKey.new("workspace-1", "another-uri", "root-1").should_not eq(key)
      AdamasV2::SourceUnitKey.new("workspace-1", uri, "root-2").should_not eq(key)
      key.uri.should eq(uri)
    end
  end

  describe AdamasV2::SourceRevision do
    it "assigns distinct IDs to equal-content revisions" do
      unit = AdamasV2::SourceUnitKey.new("workspace-1", "file:///a.cr", "root-1")
      first = AdamasV2::SourceRevision.capture(unit, Bytes[0x61, 0x62, 0x63])
      second = AdamasV2::SourceRevision.capture(unit, Bytes[0x61, 0x62, 0x63])

      first.id.should_not eq(second.id)
    end

    it "captures bytes independently from caller input" do
      original = Bytes[0x61, 0x62, 0x63]
      input = original.dup
      unit = AdamasV2::SourceUnitKey.new("workspace-1", "file:///a.cr", "root-1")
      revision = AdamasV2::SourceRevision.capture(unit, input)

      input[0] = 0x78

      revision.bytes.should eq(original)
    end

    it "returns an independent mutable byte view" do
      original = Bytes[0x61, 0x62, 0x63]
      input = original.dup
      unit = AdamasV2::SourceUnitKey.new("workspace-1", "file:///a.cr", "root-1")
      revision = AdamasV2::SourceRevision.capture(unit, input)

      revision.bytes[1] = 0x79

      revision.bytes.should eq(original)
    end

    it "retains malformed bytes exactly and marks the revision invalid" do
      original = Bytes[0x66, 0x80, 0x6f]
      input = original.dup
      unit = AdamasV2::SourceUnitKey.new("workspace-1", "file:///a.cr", "root-1")
      revision = AdamasV2::SourceRevision.capture(unit, input)

      input[0] = 0x78

      revision.bytes.should eq(original)
      revision.valid_utf8?.should be_false
    end
  end

  describe AdamasV2::SourceSpan do
    it "accepts empty input and scalar-aligned half-open ranges" do
      unit = AdamasV2::SourceUnitKey.new("workspace-1", "file:///span.cr", "root-1")
      empty_revision = AdamasV2::SourceRevision.capture(unit, Bytes[])
      empty_span = AdamasV2::SourceSpan.new(empty_revision, 0, 0)
      empty_span.start_byte.should eq(0)
      empty_span.end_byte.should eq(0)

      revision = AdamasV2::SourceRevision.capture(unit, "é🧪e\u0301".to_slice)
      ranges = [
        {0_i64, 0_i64},
        {0_i64, 2_i64},
        {2_i64, 2_i64},
        {2_i64, 6_i64},
        {6_i64, 7_i64},
        {6_i64, 9_i64},
        {7_i64, 9_i64},
        {9_i64, 9_i64},
        {0_i64, 9_i64},
      ]

      ranges.each do |range|
        span = AdamasV2::SourceSpan.new(revision, range[0], range[1])
        span.start_byte.should eq(range[0])
        span.end_byte.should eq(range[1])
      end
    end

    it "rejects interior UTF-8 scalar offsets" do
      unit = AdamasV2::SourceUnitKey.new("workspace-1", "file:///span.cr", "root-1")
      revision = AdamasV2::SourceRevision.capture(unit, "é🧪e\u0301".to_slice)

      {1_i64, 3_i64, 5_i64, 8_i64}.each do |offset|
        expect_raises(ArgumentError) do
          AdamasV2::SourceSpan.new(revision, offset, offset)
        end
      end
    end

    it "rejects negative, reversed, and out-of-range byte ranges" do
      unit = AdamasV2::SourceUnitKey.new("workspace-1", "file:///span.cr", "root-1")
      revision = AdamasV2::SourceRevision.capture(unit, "abcd".to_slice)

      expect_raises(ArgumentError) { AdamasV2::SourceSpan.new(revision, -1, 0) }
      expect_raises(ArgumentError) { AdamasV2::SourceSpan.new(revision, 3, 2) }
      expect_raises(ArgumentError) { AdamasV2::SourceSpan.new(revision, 0, 5) }
      expect_raises(ArgumentError) { AdamasV2::SourceSpan.new(revision, 0, Int64::MAX) }
    end

    it "rejects applying a span to a different same-length revision" do
      unit = AdamasV2::SourceUnitKey.new("workspace-1", "file:///span.cr", "root-1")
      original = AdamasV2::SourceRevision.capture(unit, "abcd".to_slice)
      edited = AdamasV2::SourceRevision.capture(unit, "wxyz".to_slice)
      span = AdamasV2::SourceSpan.new(original, 0, 2)

      expect_raises(ArgumentError) { span.validate_for!(edited) }
    end

    it "rejects malformed UTF-8 revisions while retaining their bytes" do
      unit = AdamasV2::SourceUnitKey.new("workspace-1", "file:///span.cr", "root-1")
      invalid_bytes = Bytes[0x61, 0xff, 0x62]
      revision = AdamasV2::SourceRevision.capture(unit, invalid_bytes)

      revision.bytes.should eq(invalid_bytes)
      revision.valid_utf8?.should be_false
      expect_raises(ArgumentError) { AdamasV2::SourceSpan.new(revision, 0, 1) }
    end
  end

  describe AdamasV2::ArenaId do
    it "rejects trusted arena creation for malformed source revisions" do
      unit = AdamasV2::SourceUnitKey.new("workspace-1", "file:///nodes.cr", "root-1")
      revision = AdamasV2::SourceRevision.capture(unit, Bytes[0x61, 0xff, 0x62])

      expect_raises(ArgumentError) { AdamasV2::ArenaId.create(revision, "parse") }
    end
  end

  describe AdamasV2::NodeRef do
    it "resolves a valid reference through its owner-local table" do
      unit = AdamasV2::SourceUnitKey.new("workspace-1", "file:///nodes.cr", "root-1")
      revision = AdamasV2::SourceRevision.capture(unit, "source".to_slice)
      table = OpaqueNodeTable.new(revision, "parse", ["node-a", "node-b"] of String)

      table.dereference(table.ref(1)).should eq("node-b")
    end

    it "compares references by arena owner and slot" do
      unit = AdamasV2::SourceUnitKey.new("workspace-1", "file:///nodes.cr", "root-1")
      revision = AdamasV2::SourceRevision.capture(unit, "source".to_slice)
      first_table = OpaqueNodeTable.new(revision, "parse", ["node-a", "node-b"] of String)
      second_table = OpaqueNodeTable.new(revision, "parse", ["other-a", "other-b"] of String)
      reference = first_table.ref(0)
      same_owner_and_slot = AdamasV2::NodeRef.new(first_table.arena_id, 0)

      reference.should eq(same_owner_and_slot)
      reference.hash.should eq(same_owner_and_slot.hash)
      reference.should_not eq(first_table.ref(1))
      reference.should_not eq(second_table.ref(0))
    end

    it "rejects a same-slot reference from a foreign owner" do
      unit = AdamasV2::SourceUnitKey.new("workspace-1", "file:///nodes.cr", "root-1")
      revision = AdamasV2::SourceRevision.capture(unit, "source".to_slice)
      old_table = OpaqueNodeTable.new(revision, "parse", ["old-node"] of String)
      current_table = OpaqueNodeTable.new(revision, "parse", ["new-node"] of String)
      old_reference = old_table.ref(0)

      expect_raises(AdamasV2::NodeRef::OwnerMismatchError) do
        current_table.dereference(old_reference)
      end
    end

    it "rejects a forged out-of-range reference in the production validator" do
      unit = AdamasV2::SourceUnitKey.new("workspace-1", "file:///nodes.cr", "root-1")
      revision = AdamasV2::SourceRevision.capture(unit, "source".to_slice)
      table = OpaqueNodeTable.new(revision, "parse", ["node-a"] of String)
      empty_table = OpaqueNodeTable.new(revision, "parse", [] of String)

      {-1_i64, table.size, Int64::MAX}.each do |index|
        forged = AdamasV2::NodeRef.new(table.arena_id, index)

        expect_raises(AdamasV2::NodeRef::InvalidIndexError) do
          forged.validate_for!(table.arena_id, table.size)
        end
      end

      empty_ref = AdamasV2::NodeRef.new(empty_table.arena_id, 0)
      expect_raises(AdamasV2::NodeRef::InvalidIndexError) do
        empty_ref.validate_for!(empty_table.arena_id, empty_table.size)
      end
    end
  end
end
