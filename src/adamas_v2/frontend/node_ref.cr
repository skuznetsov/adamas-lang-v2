require "sync/mutex"

module AdamasV2
  # An arena owner bound to one valid source revision and an opaque role.
  # Every creation receives a distinct process-local nonce.
  class ArenaId
    @@mutex = Sync::Mutex.new
    @@next_nonce = 0_u64

    @unit : SourceUnitKey
    @source_revision_id : SourceRevisionId
    @role : String
    @nonce : UInt64

    def self.create(revision : SourceRevision, role : String) : ArenaId
      raise ArgumentError.new("arena requires a valid UTF-8 source revision") unless revision.valid_utf8?

      new(revision, role, issue_nonce)
    end

    private def self.issue_nonce : UInt64
      @@mutex.synchronize do
        raise OverflowError.new("arena identity space exhausted") if @@next_nonce == UInt64::MAX

        @@next_nonce += 1_u64
      end
    end

    private def initialize(revision : SourceRevision, @role : String, @nonce : UInt64)
      @unit = revision.unit
      @source_revision_id = revision.id
    end

    def validate_for!(revision : SourceRevision) : Nil
      unless @unit == revision.unit && @source_revision_id == revision.id
        raise ArgumentError.new("arena belongs to a different source revision")
      end
    end

    def ==(other : self) : Bool
      @unit == other.@unit &&
        @source_revision_id == other.@source_revision_id &&
        @role == other.@role &&
        @nonce == other.@nonce
    end

    def hash(hasher)
      @unit.hash(hasher)
      @source_revision_id.hash(hasher)
      @role.hash(hasher)
      @nonce.hash(hasher)
    end
  end

  # A candidate arena reference. The owner and index are immutable; a table
  # must call validate_for! before indexing with it.
  class NodeRef
    class OwnerMismatchError < ArgumentError
    end

    class InvalidIndexError < ArgumentError
    end

    getter owner : ArenaId
    getter index : Int64

    def initialize(@owner : ArenaId, @index : Int64)
    end

    def ==(other : self) : Bool
      @owner == other.@owner && @index == other.@index
    end

    def hash(hasher)
      @owner.hash(hasher)
      @index.hash(hasher)
    end

    def validate_for!(expected_owner : ArenaId, node_count : Int64) : Nil
      unless @owner == expected_owner
        raise OwnerMismatchError.new("node reference belongs to a different arena")
      end

      if @index < 0 || @index >= node_count
        raise InvalidIndexError.new("node reference index is out of range")
      end
    end
  end
end
