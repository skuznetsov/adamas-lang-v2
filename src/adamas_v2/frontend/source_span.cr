module AdamasV2
  # A half-open byte range bound to one valid UTF-8 source revision.
  class SourceSpan
    getter start_byte : Int64
    getter end_byte : Int64

    @revision_id : SourceRevisionId

    def initialize(revision : SourceRevision, @start_byte : Int64, @end_byte : Int64)
      validate_range!(revision)
      raise ArgumentError.new("source span requires valid UTF-8") unless revision.valid_utf8?

      validate_boundary!(revision, @start_byte)
      validate_boundary!(revision, @end_byte)
      @revision_id = revision.id
    end

    def validate_for!(revision : SourceRevision) : Nil
      unless @revision_id == revision.id
        raise ArgumentError.new("source span belongs to a different source revision")
      end
    end

    private def validate_range!(revision : SourceRevision) : Nil
      if @start_byte < 0 || @end_byte < 0 || @start_byte > @end_byte || @end_byte > revision.byte_size
        raise ArgumentError.new("source span range is invalid")
      end
    end

    private def validate_boundary!(revision : SourceRevision, offset : Int64) : Nil
      return if offset == 0 || offset == revision.byte_size
      return unless (revision.byte_at(offset) & 0xc0_u8) == 0x80_u8

      raise ArgumentError.new("source span splits a UTF-8 scalar")
    end
  end
end
