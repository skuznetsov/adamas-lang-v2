module AdamasV2
  # A bounded half-open byte interval on one source revision. Unlike
  # SourceSpan, this remains available when the revision contains invalid UTF-8.
  class RawByteRange
    getter start_byte : Int64
    getter end_byte : Int64

    @revision_id : SourceRevisionId

    def initialize(revision : SourceRevision, @start_byte : Int64, @end_byte : Int64)
      if @start_byte < 0 || @end_byte < @start_byte || @end_byte > revision.byte_size
        raise ArgumentError.new("raw byte range is invalid")
      end
      @revision_id = revision.id
    end

    def validate_for!(revision : SourceRevision) : Nil
      unless @revision_id == revision.id
        raise ArgumentError.new("raw byte range belongs to a different source revision")
      end
    end

    def raw_bytes(revision : SourceRevision) : Bytes
      validate_for!(revision)
      length = (@end_byte - @start_byte).to_i32
      bytes = Bytes.new(length)
      length.times do |index|
        bytes[index] = revision.byte_at(@start_byte.to_i64 + index.to_i64)
      end
      bytes
    end

    def ==(other : self) : Bool
      @revision_id == other.@revision_id &&
        @start_byte == other.@start_byte &&
        @end_byte == other.@end_byte
    end

    def hash(hasher)
      @revision_id.hash(hasher)
      @start_byte.hash(hasher)
      @end_byte.hash(hasher)
    end
  end
end
