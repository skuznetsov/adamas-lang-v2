require "sync/mutex"

module AdamasV2
  # Opaque identity for one captured source revision. Callers cannot select its
  # ordinal; SourceRevision exposes the token for identity comparisons.
  private class SourceRevisionId
    @@mutex = Sync::Mutex.new
    @@next_ordinal = 0_u64

    @ordinal : UInt64

    def self.issue : self
      ordinal = @@mutex.synchronize do
        raise OverflowError.new("source revision identity space exhausted") if @@next_ordinal == UInt64::MAX

        @@next_ordinal += 1_u64
      end

      new(ordinal)
    end

    private def initialize(@ordinal : UInt64)
    end

    def ==(other : SourceRevisionId) : Bool
      @ordinal == other.@ordinal
    end

    def hash(hasher)
      @ordinal.hash(hasher)
    end
  end

  # Caller-supplied workspace, URI, and resolution-root identities. Values are
  # treated as opaque strings and never normalized or parsed. Crystal strings
  # are immutable through their public API, so returning them cannot mutate the
  # key's state.
  struct SourceUnitKey
    @workspace_id : String
    @uri : String
    @resolution_root_id : String

    def initialize(workspace_id : String, uri : String, resolution_root_id : String)
      @workspace_id = workspace_id
      @uri = uri
      @resolution_root_id = resolution_root_id
    end

    def workspace_id : String
      @workspace_id
    end

    def uri : String
      @uri
    end

    def resolution_root_id : String
      @resolution_root_id
    end

    def ==(other : self) : Bool
      @workspace_id == other.@workspace_id &&
        @uri == other.@uri &&
        @resolution_root_id == other.@resolution_root_id
    end

    def hash(hasher)
      @workspace_id.hash(hasher)
      @uri.hash(hasher)
      @resolution_root_id.hash(hasher)
    end
  end

  # A captured source revision with privately owned bytes.
  class SourceRevision
    getter unit : SourceUnitKey
    getter id : SourceRevisionId

    @bytes : Bytes
    @valid_utf8 : Bool

    def self.capture(unit : SourceUnitKey, bytes : Bytes) : SourceRevision
      new(unit, bytes)
    end

    private def initialize(@unit : SourceUnitKey, bytes : Bytes)
      @id = SourceRevisionId.issue
      @bytes = bytes.dup
      @valid_utf8 = String.new(@bytes).valid_encoding?
    end

    def bytes : Bytes
      @bytes.dup
    end

    def valid_utf8? : Bool
      @valid_utf8
    end

    def byte_size : Int64
      @bytes.size.to_i64
    end

    def byte_at(offset : Int64) : UInt8
      raise IndexError.new("source byte offset is out of range") if offset < 0 || offset >= @bytes.size.to_i64

      @bytes[offset.to_i32]
    end
  end
end
