module AdamasV2
  # A public handle binds an item slot to the specific lexer arena that owns it.
  class LexItemId
    getter node_ref : NodeRef

    def initialize(@node_ref : NodeRef)
    end
  end

  abstract class LexItem
    getter id : LexItemId
    getter span : SourceSpan

    protected def initialize(@id : LexItemId, @span : SourceSpan)
    end

    def raw_bytes(revision : SourceRevision) : Bytes
      span.validate_for!(revision)
      RawByteRange.new(revision, span.start_byte, span.end_byte).raw_bytes(revision)
    end
  end

  class LexToken < LexItem
    getter kind : LexTokenKind
    getter value : String

    def initialize(id : LexItemId, span : SourceSpan, @kind : LexTokenKind, @value : String)
      super(id, span)
    end
  end

  class LexTrivia < LexItem
    getter kind : TriviaKind

    def initialize(id : LexItemId, span : SourceSpan, @kind : TriviaKind)
      super(id, span)
    end
  end

  class LexUnsupported < LexItem
    getter kind : LexUnsupportedKind

    def initialize(id : LexItemId, span : SourceSpan, @kind : LexUnsupportedKind)
      super(id, span)
    end
  end

  class LexError < LexItem
    getter diagnostic : LexDiagnostic

    def initialize(id : LexItemId, span : SourceSpan, @diagnostic : LexDiagnostic)
      super(id, span)
    end
  end

  # Invalid UTF-8 is a raw-byte diagnostic rather than a source-span item.
  class LexInvalidEncoding
    getter covered_raw_range : RawByteRange
    getter diagnostic : LexDiagnostic

    def initialize(@covered_raw_range : RawByteRange, @diagnostic : LexDiagnostic)
    end
  end

  class LexedRevision
    getter status : LexStatus
    getter arena_id : ArenaId?
    getter invalid_encoding : LexInvalidEncoding?

    @revision_id : SourceRevisionId
    @items : Array(LexItem)
    @raw_ledger : Array(RawByteRange)
    @eof : SourceSpan | RawByteRange

    def initialize(revision : SourceRevision, @status : LexStatus, @arena_id : ArenaId?, items : Array(LexItem), raw_ledger : Array(RawByteRange), @eof : SourceSpan | RawByteRange, @invalid_encoding : LexInvalidEncoding? = nil)
      @revision_id = revision.id
      @items = items.dup
      @raw_ledger = raw_ledger.dup
      validate_result!(revision)
    end

    # Materialize dense public identities only from a complete, contiguous
    # private scan history. The checkpoint guard runs before arena creation.
    def self.from_scan_checkpoint(revision : SourceRevision, checkpoint : LexScanCheckpoint) : LexedRevision
      raise ArgumentError.new("invalid UTF-8 revision cannot be published from a source-span scan") unless revision.valid_utf8?
      unless checkpoint.revision_id == revision.id
        raise ArgumentError.new("scan checkpoint belongs to another source revision")
      end
      unless checkpoint.position == revision.byte_size
        raise ArgumentError.new("cannot publish an incomplete scan checkpoint")
      end

      candidates = [] of LexScanCandidate
      node = checkpoint.history
      while current = node
        candidates << current.candidate
        node = current.previous
      end
      candidates.reverse!

      expected_start = 0_i64
      candidates.each do |candidate|
        start_byte = candidate.start_byte.to_i64
        finish_byte = candidate.finish_byte.to_i64
        unless start_byte == expected_start && finish_byte >= start_byte && finish_byte <= revision.byte_size
          raise ArgumentError.new("private scan history is not contiguous source coverage")
        end
        expected_start = finish_byte
      end
      unless expected_start == revision.byte_size
        raise ArgumentError.new("private scan history does not cover the complete source revision")
      end

      arena = ArenaId.create(revision, "lexer")
      items = [] of LexItem
      ledger = [] of RawByteRange
      string_frames = LexStringFrameStack.new
      string_opening : Int32? = nil
      string_depth = 0
      string_error : LexDiagnostic? = nil

      candidates.each do |candidate|
        case candidate.event_kind
        when .string_open?
          unless candidate.finish_byte == candidate.start_byte + 1 && revision.byte_at(candidate.start_byte.to_i64) == 0x22_u8
            raise ArgumentError.new("private string-open event does not match a source quote")
          end
          if string_depth == 0
            raise ArgumentError.new("nested string frame is missing its interpolation parent") unless string_frames.empty?
            string_opening = candidate.start_byte
          else
            parent = string_frames.top? || raise ArgumentError.new("nested string event has no parent frame")
            raise ArgumentError.new("nested string event is outside interpolation code") unless parent.mode.interpolation_code?
          end
          string_depth += 1
          string_frames = string_frames.push_string(candidate.start_byte)
        when .string_text?
          frame = string_frames.top? || raise ArgumentError.new("string text event has no active frame")
          raise ArgumentError.new("string text event is outside string mode") unless frame.mode.string_text?
          run = LexStringInterpolationKernel.scan_text_run(revision, candidate.start_byte)
          unless !run.empty? && run.finish_byte == candidate.finish_byte
            raise ArgumentError.new("string text event is not a maximal source-authentic run")
          end
        when .interpolation_open?
          frame = string_frames.top? || raise ArgumentError.new("interpolation-open event has no string frame")
          unless frame.mode.string_text? && candidate.finish_byte == candidate.start_byte + 2 &&
                 revision.bytes[candidate.start_byte...candidate.finish_byte] == Bytes[0x23_u8, 0x7b_u8]
            raise ArgumentError.new("interpolation-open event does not match a source marker")
          end
          string_frames = string_frames.push_interpolation(candidate.start_byte)
        when .interpolation_close?
          frame = string_frames.top? || raise ArgumentError.new("interpolation-close event has no active frame")
          unless frame.mode.interpolation_code? && candidate.finish_byte == candidate.start_byte + 1 &&
                 revision.byte_at(candidate.start_byte.to_i64) == 0x7d_u8
            raise ArgumentError.new("interpolation-close event does not match a source brace")
          end
          transition = LexStringInterpolationKernel.observe_code_item(
            string_frames,
            LexStringFrameItem.new(LexStringFrameItemKind::CloseBrace, candidate.start_byte)
          )
          raise ArgumentError.new("interpolation-close event is nested under an unmatched brace") unless transition.interpolation_close?
          string_frames = transition.stack.pop
        when .string_close?
          frame = string_frames.top? || raise ArgumentError.new("string-close event has no active frame")
          unless frame.mode.string_text? && candidate.finish_byte == candidate.start_byte + 1 &&
                 revision.byte_at(candidate.start_byte.to_i64) == 0x22_u8
            raise ArgumentError.new("string-close event does not match a source quote")
          end
          string_frames = string_frames.pop
          string_depth -= 1
          raise ArgumentError.new("string frame depth became negative") if string_depth < 0
          if string_depth == 0
            start = string_opening || raise ArgumentError.new("closed string has no public opening span")
            finish = candidate.finish_byte
            if diagnostic = string_error
              append_error_item(revision, arena, items, ledger, diagnostic, start, finish)
            else
              value = String.new(revision.bytes[(start + 1)...(finish - 1)])
              append_token_item(revision, arena, items, ledger, LexTokenKind::StringLiteral, value, start, finish)
            end
            string_opening = nil
            string_error = nil
          end
        when .token?
          if frame = string_frames.top?
            unless frame.mode.interpolation_code?
              raise ArgumentError.new("normal token event overlaps a maximal string text run")
            end
            if frame.mode.interpolation_code?
              item_kind = case candidate.token_kind.not_nil!
                          when .left_brace?  then LexStringFrameItemKind::OpenBrace
                          when .right_brace? then LexStringFrameItemKind::CloseBrace
                          else                    LexStringFrameItemKind::OtherCode
                          end
              string_frames = LexStringInterpolationKernel.observe_code_item(
                string_frames,
                LexStringFrameItem.new(item_kind, candidate.start_byte)
              ).stack
            end
          elsif string_depth > 0
            raise ArgumentError.new("string-owned code token escaped its interpolation frame")
          else
            append_token_item(revision, arena, items, ledger, candidate.token_kind.not_nil!, candidate.token_value.not_nil!, candidate.start_byte, candidate.finish_byte)
          end
        when .trivia?
          if frame = string_frames.top?
            raise ArgumentError.new("trivia event overlaps string text mode") unless frame.mode.interpolation_code?
          elsif string_depth != 0
            raise ArgumentError.new("string trivia event has no interpolation frame")
          else
            append_trivia_item(revision, arena, items, ledger, candidate.trivia_kind.not_nil!, candidate.start_byte, candidate.finish_byte)
          end
        when .unsupported?
          if start = string_opening
            if diagnostic = string_error
              append_error_item(revision, arena, items, ledger, diagnostic, start, revision.byte_size.to_i32)
            else
              append_unsupported_item(revision, arena, items, ledger, candidate.unsupported_kind.not_nil!, start, candidate.finish_byte)
            end
            string_opening = nil
            string_depth = 0
            string_error = nil
            string_frames = LexStringFrameStack.new
          else
            append_unsupported_item(revision, arena, items, ledger, candidate.unsupported_kind.not_nil!, candidate.start_byte, candidate.finish_byte)
            string_frames = LexStringFrameStack.new
          end
        when .error?
          diagnostic = candidate.diagnostic.not_nil!
          if string_opening
            string_error ||= diagnostic
          else
            append_error_item(revision, arena, items, ledger, diagnostic, candidate.start_byte, candidate.finish_byte)
          end
        else
          raise ArgumentError.new("unknown private scan candidate kind")
        end
      end

      if start = string_opening
        diagnostic = string_error || raise ArgumentError.new("open string frames have no terminal diagnostic")
        unless checkpoint.terminal_string_error? && checkpoint.position == revision.byte_size &&
               !checkpoint.string_frames.empty? && diagnostic.code.unterminated_string?
          raise ArgumentError.new("open string projection lacks an authenticated terminal string error")
        end
        append_error_item(revision, arena, items, ledger, diagnostic, start, revision.byte_size.to_i32)
      elsif checkpoint.terminal_string_error?
        raise ArgumentError.new("terminal string error checkpoint has no open string projection")
      end

      unless string_frames.same?(checkpoint.string_frames)
        raise ArgumentError.new("private string event history disagrees with checkpoint frames")
      end

      eof = SourceSpan.new(revision, revision.byte_size, revision.byte_size)
      new(revision, checkpoint.status, arena, items, ledger, eof)
    end

    private def self.append_token_item(revision : SourceRevision, arena : ArenaId, items : Array(LexItem), ledger : Array(RawByteRange), kind : LexTokenKind, value : String, start : Int32, finish : Int32) : Nil
      span = SourceSpan.new(revision, start.to_i64, finish.to_i64)
      id = LexItemId.new(NodeRef.new(arena, items.size.to_i64))
      items << LexToken.new(id, span, kind, value)
      ledger << RawByteRange.new(revision, start.to_i64, finish.to_i64)
    end

    private def self.append_trivia_item(revision : SourceRevision, arena : ArenaId, items : Array(LexItem), ledger : Array(RawByteRange), kind : TriviaKind, start : Int32, finish : Int32) : Nil
      span = SourceSpan.new(revision, start.to_i64, finish.to_i64)
      id = LexItemId.new(NodeRef.new(arena, items.size.to_i64))
      items << LexTrivia.new(id, span, kind)
      ledger << RawByteRange.new(revision, start.to_i64, finish.to_i64)
    end

    private def self.append_unsupported_item(revision : SourceRevision, arena : ArenaId, items : Array(LexItem), ledger : Array(RawByteRange), kind : LexUnsupportedKind, start : Int32, finish : Int32) : Nil
      span = SourceSpan.new(revision, start.to_i64, finish.to_i64)
      id = LexItemId.new(NodeRef.new(arena, items.size.to_i64))
      items << LexUnsupported.new(id, span, kind)
      ledger << RawByteRange.new(revision, start.to_i64, finish.to_i64)
    end

    private def self.append_error_item(revision : SourceRevision, arena : ArenaId, items : Array(LexItem), ledger : Array(RawByteRange), diagnostic : LexDiagnostic, start : Int32, finish : Int32) : Nil
      span = SourceSpan.new(revision, start.to_i64, finish.to_i64)
      id = LexItemId.new(NodeRef.new(arena, items.size.to_i64))
      items << LexError.new(id, span, diagnostic)
      ledger << RawByteRange.new(revision, start.to_i64, finish.to_i64)
    end

    def items : Array(LexItem)
      @items.dup
    end

    def raw_ledger : Array(RawByteRange)
      @raw_ledger.dup
    end

    def eof : SourceSpan | RawByteRange
      @eof
    end

    def resolve(id : LexItemId) : LexItem
      owner = @arena_id || raise ArgumentError.new("invalid encoding result has no token arena")
      id.node_ref.validate_for!(owner, @items.size.to_i64)
      @items[id.node_ref.index.to_i32]
    end

    def reconstruct(revision : SourceRevision) : Bytes
      unless @revision_id == revision.id
        raise ArgumentError.new("lexed revision belongs to a different source revision")
      end
      memory = IO::Memory.new
      @raw_ledger.each { |range| memory.write(range.raw_bytes(revision)) }
      memory.to_slice.dup
    end

    private def validate_result!(revision : SourceRevision) : Nil
      if invalid = @invalid_encoding
        unless @status.invalid_encoding? && @arena_id.nil? && @items.empty?
          raise ArgumentError.new("invalid encoding result cannot contain trusted items or arena")
        end
        raise ArgumentError.new("invalid encoding result requires invalid UTF-8 input") if revision.valid_utf8?
        unless invalid.diagnostic.code.invalid_encoding?
          raise ArgumentError.new("invalid encoding result requires an invalid-encoding diagnostic")
        end
        unless eof.is_a?(RawByteRange)
          raise ArgumentError.new("invalid encoding result requires raw-byte EOF")
        end
        invalid.covered_raw_range.validate_for!(revision)
        invalid.diagnostic.offending_range.validate_for!(revision)
        eof.as(RawByteRange).validate_for!(revision)
        unless invalid.covered_raw_range.start_byte == 0 &&
               invalid.covered_raw_range.end_byte == revision.byte_size &&
               invalid.diagnostic.offending_range.start_byte < invalid.diagnostic.offending_range.end_byte &&
               invalid.diagnostic.offending_range.end_byte <= revision.byte_size &&
               eof.start_byte == revision.byte_size && eof.end_byte == revision.byte_size
          raise ArgumentError.new("invalid encoding result ranges are inconsistent")
        end
        validate_ledger!(revision)
        unless @raw_ledger.size == 1 && @raw_ledger.first == invalid.covered_raw_range
          raise ArgumentError.new("invalid encoding ledger must cover the full revision once")
        end
        return
      end

      raise ArgumentError.new("valid lexed result requires valid UTF-8 input") unless revision.valid_utf8?
      owner = @arena_id || raise ArgumentError.new("valid lexed result requires a token arena")
      owner.validate_for!(revision)
      unless eof.is_a?(SourceSpan)
        raise ArgumentError.new("valid lexed result requires SourceSpan EOF")
      end
      eof.as(SourceSpan).validate_for!(revision)
      unless eof.start_byte == revision.byte_size && eof.end_byte == revision.byte_size
        raise ArgumentError.new("EOF must be zero-width at the end of the revision")
      end
      validate_ledger!(revision)
      unless @raw_ledger.size == @items.size
        raise ArgumentError.new("valid lexed items and raw ledger entries must correspond")
      end
      @items.each_with_index do |item, index|
        item.span.validate_for!(revision)
        item.id.node_ref.validate_for!(owner, @items.size.to_i64)
        unless item.id.node_ref.index == index.to_i64
          raise ArgumentError.new("lex item handle index must match its immutable slot")
        end
        range = @raw_ledger[index]
        unless range.start_byte == item.span.start_byte && range.end_byte == item.span.end_byte
          raise ArgumentError.new("lexed item span disagrees with raw ledger")
        end
        if error = item.as?(LexError)
          error.diagnostic.offending_range.validate_for!(revision)
          bytes = error.raw_bytes(revision)
          unless authentic_string_projection_error?(revision, error)
            case error.diagnostic.code
            when .bare_carriage_return?
              unless error.diagnostic.offending_range.start_byte == item.span.start_byte &&
                     error.diagnostic.offending_range.end_byte == item.span.end_byte
                raise ArgumentError.new("bare-carriage-return diagnostic must match its error item")
              end
              unless bytes == Bytes[0x0d_u8]
                raise ArgumentError.new("bare-carriage-return diagnostic must cover one carriage return")
              end
            when .leading_zero_integer?
              first_digit = item.span.start_byte
              first = revision.byte_at(first_digit)
              if first.in?(0x2b_u8, 0x2d_u8)
                first_digit += 1
              end
              digit_offset = (first_digit - item.span.start_byte).to_i32
              spelling = String.new(bytes)
              uint8_result = DecimalUInt8Literal.inspect(spelling)
              uint8_leading_zero = uint8_result.status.leading_zero?
              expected_offending_size = if uint8_leading_zero && spelling.byte_slice(0, spelling.bytesize - DecimalUInt8Literal::SUFFIX.bytesize).starts_with?("0_")
                                          2_i64
                                        else
                                          1_i64
                                        end
              unless error.diagnostic.offending_range.start_byte == first_digit &&
                     error.diagnostic.offending_range.end_byte == first_digit + expected_offending_size
                raise ArgumentError.new("leading-zero diagnostic must point at the leading zero spelling")
              end
              valid_spelling = if uint8_leading_zero
                                 spelling.ends_with?(DecimalUInt8Literal::SUFFIX)
                               elsif spelling.ends_with?(DecimalInt64Literal::SUFFIX)
                                 DecimalInt64Literal.inspect(spelling).status.leading_zero?
                               else
                                 DecimalBareInt64Literal.inspect(spelling).status.leading_zero? ||
                                   (digit_offset < bytes.size && bytes[digit_offset] == 0x30_u8 &&
                                     bytes.size - digit_offset > 1 &&
                                     bytes[digit_offset..].all? { |byte| byte >= 0x30_u8 && byte <= 0x39_u8 })
                               end
              unless valid_spelling
                raise ArgumentError.new("leading-zero error item must cover a multi-digit decimal spelling")
              end
            when .invalid_integer_suffix?
              unless valid_invalid_hex_suffix_error?(error, revision)
                raise ArgumentError.new("invalid-integer-suffix diagnostic must identify a malformed hexadecimal unsigned suffix")
              end
            when .malformed_decimal_u_int64?
              unless valid_decimal_uint64_diagnostic?(error, revision, DecimalUInt64LiteralStatus::Malformed)
                raise ArgumentError.new("malformed-decimal-UInt64 diagnostic must cover a malformed unsigned decimal _u64 spelling")
              end
            when .decimal_u_int64_out_of_range?
              unless valid_decimal_uint64_diagnostic?(error, revision, DecimalUInt64LiteralStatus::OutOfRange)
                raise ArgumentError.new("decimal-UInt64 range diagnostic must cover an out-of-range unsigned decimal _u64 spelling")
              end
            when .malformed_decimal_u_int8?
              unless valid_decimal_uint8_diagnostic?(error, revision, DecimalUInt8LiteralStatus::Malformed)
                raise ArgumentError.new("malformed-decimal-UInt8 diagnostic must cover a malformed unsigned decimal _u8 spelling")
              end
            when .decimal_u_int8_out_of_range?
              unless valid_decimal_uint8_diagnostic?(error, revision, DecimalUInt8LiteralStatus::OutOfRange)
                raise ArgumentError.new("decimal-UInt8 range diagnostic must cover an out-of-range unsigned decimal _u8 spelling")
              end
            when .decimal_int64_out_of_range?
              unless valid_decimal_int64_out_of_range_diagnostic?(error, revision)
                raise ArgumentError.new("decimal-Int64 range diagnostic must cover an out-of-range decimal _i64 spelling")
              end
            when .malformed_integer?
              unless valid_missing_hex_digits_error?(error, revision)
                raise ArgumentError.new("malformed-integer diagnostic must identify a hexadecimal prefix without digits")
              end
            when .integer_out_of_range?
              unless valid_hex_uint8_range_error?(error, revision)
                raise ArgumentError.new("integer-out-of-range diagnostic must cover an out-of-range hexadecimal UInt8 literal")
              end
            when .malformed_class_variable?
              unless valid_malformed_class_variable_error?(error, revision)
                raise ArgumentError.new("malformed-class-variable diagnostic must cover bare @@ or a digit-start @@ identifier")
              end
            when .malformed_character_literal?
              unless valid_malformed_character_literal_error?(error, revision)
                raise ArgumentError.new("malformed-character-literal diagnostic must cover one source-authentic malformed character construct")
              end
            when .unterminated_string?
              diagnostic_range = error.diagnostic.offending_range
              at_opening_quote = diagnostic_range.start_byte == error.span.start_byte &&
                                 diagnostic_range.end_byte == error.span.start_byte + 1 &&
                                 revision.byte_at(error.span.start_byte) == 0x22_u8
              unclosed_plain_quote = if at_opening_quote
                                       run = LexStringInterpolationKernel.scan_text_run(revision, error.span.start_byte.to_i32 + 1)
                                       run.boundary.end_of_input? &&
                                         (run.finish_byte.to_i64 == revision.byte_size ||
                                           (run.finish_byte.to_i64 + 1 == revision.byte_size &&
                                             revision.byte_at(run.finish_byte.to_i64) == 0x5c_u8))
                                     else
                                       false
                                     end
              nul_offset = (diagnostic_range.start_byte - error.span.start_byte).to_i32
              at_embedded_nul = nul_offset > 0 && nul_offset < bytes.size &&
                                diagnostic_range.end_byte == diagnostic_range.start_byte + 1 &&
                                bytes[nul_offset] == 0x00_u8 &&
                                bytes[0] == 0x22_u8 &&
                                bytes[1...nul_offset].all? { |byte| !byte.in?(0x00_u8, 0x0a_u8, 0x0d_u8, 0x22_u8, 0x5c_u8) }
              unless error.span.start_byte < revision.byte_size && error.span.end_byte == revision.byte_size &&
                     (unclosed_plain_quote || at_embedded_nul)
                raise ArgumentError.new("unterminated-string error must cover an unclosed single-line quote suffix")
              end
            else
              raise ArgumentError.new("lexical error item has an invalid diagnostic code")
            end
          end
        end
      end
      unsupported = @items.select(LexUnsupported)
      if unsupported.size > 0
        unless unsupported.size == 1 && @items.last.same?(unsupported.first) &&
               unsupported.first.span.end_byte == revision.byte_size
          raise ArgumentError.new("unsupported item must be one final opaque source suffix")
        end
      end
      case @status
      when .complete?
        if @items.any? { |item| item.is_a?(LexUnsupported) || item.is_a?(LexError) }
          raise ArgumentError.new("complete lexed result cannot contain errors or unsupported syntax")
        end
      when .lexical_error?
        unless @items.any?(&.is_a?(LexError))
          raise ArgumentError.new("lexical error status requires a diagnostic item")
        end
      when .unsupported_context?
        unless unsupported.size == 1 && unsupported.first.kind.context? &&
               !@items.any?(&.is_a?(LexError))
          raise ArgumentError.new("unsupported context status requires an unsupported-context item")
        end
      when .unsupported_syntax?
        unless unsupported.size == 1 && unsupported.first.kind.syntax? &&
               !@items.any?(&.is_a?(LexError))
          raise ArgumentError.new("unsupported syntax status requires an unsupported-syntax item")
        end
      else
        raise ArgumentError.new("invalid status for valid UTF-8 input")
      end
    end

    private def authentic_string_projection_error?(revision : SourceRevision, error : LexError) : Bool
      span = error.span
      return false unless span.start_byte < span.end_byte && span.start_byte < revision.byte_size
      return false unless revision.byte_at(span.start_byte) == 0x22_u8

      root_opening = span.start_byte.to_i32
      cursor = LexScanCursor.new(revision, LexScanUse::LegacyProjection)
      open_strings = [] of Int32
      matching_diagnostic_seen = false

      legacy_context = LexScanContext.new(LexScanDecision::Legacy)
      while candidate = cursor.consume(legacy_context)
        case candidate.event_kind
        when .string_open?
          open_strings << candidate.start_byte
        when .string_close?
          return false if open_strings.empty?
          if open_strings.first? == root_opening
            return matching_diagnostic_seen && candidate.finish_byte.to_i64 == span.end_byte
          end
          open_strings.pop
        when .error?
          next unless open_strings.first? == root_opening
          next unless candidate.start_byte >= root_opening && candidate.finish_byte.to_i64 <= span.end_byte
          actual = candidate.diagnostic.not_nil!
          matching_diagnostic_seen ||= same_diagnostic?(actual, error.diagnostic)
        else
        end
      end

      matching_diagnostic_seen && cursor.checkpoint.terminal_string_error? &&
        cursor.checkpoint.position == revision.byte_size &&
        open_strings.first? == root_opening && span.end_byte == revision.byte_size
    end

    private def same_diagnostic?(left : LexDiagnostic, right : LexDiagnostic) : Bool
      left.code == right.code && left.message == right.message &&
        left.offending_range.start_byte == right.offending_range.start_byte &&
        left.offending_range.end_byte == right.offending_range.end_byte
    end

    private def validate_ledger!(revision : SourceRevision) : Nil
      expected_start = 0_i64
      @raw_ledger.each do |range|
        range.validate_for!(revision)
        unless range.start_byte == expected_start && range.end_byte > range.start_byte
          raise ArgumentError.new("raw ledger must be an ordered nonempty partition")
        end
        expected_start = range.end_byte
      end
      unless expected_start == revision.byte_size
        raise ArgumentError.new("raw ledger must cover the entire source revision")
      end
    end

    private def valid_invalid_hex_suffix_error?(error : LexError, revision : SourceRevision) : Bool
      bytes = error.raw_bytes(revision)
      range = error.diagnostic.offending_range
      suffix_start = (range.start_byte - error.span.start_byte).to_i32
      return false unless bytes.size >= 6 && bytes[0] == 0x30_u8 && bytes[1].in?(0x78_u8, 0x58_u8)
      return false unless suffix_start >= 3 && suffix_start < bytes.size && bytes[suffix_start] == 0x5f_u8
      return false unless range.end_byte == error.span.end_byte

      has_digit = false
      index = 2
      while index < suffix_start
        byte = bytes[index]
        if hexadecimal_digit?(byte.to_i32)
          has_digit = true
        elsif byte == 0x5f_u8 && index + 1 < suffix_start && hexadecimal_digit?(bytes[index + 1].to_i32)
          # The pin permits underscore-separated hex digits; validate their
          # placement without widening which suffixes this lexer diagnoses.
        else
          return false
        end
        index += 1
      end
      return false unless has_digit

      suffix = String.new(bytes[suffix_start...bytes.size])
      return false unless suffix.starts_with?("_u") && suffix.size > 2
      return false if suffix.in?("_u8", "_u16", "_u32", "_u64", "_u128")

      suffix.byte_slice(2, suffix.bytesize - 2).to_slice.all? { |byte| byte >= 0x30_u8 && byte <= 0x39_u8 }
    end

    private def valid_missing_hex_digits_error?(error : LexError, revision : SourceRevision) : Bool
      bytes = error.raw_bytes(revision)
      range = error.diagnostic.offending_range
      (bytes == Bytes[0x30_u8, 0x78_u8] || bytes == Bytes[0x30_u8, 0x58_u8]) &&
        range.start_byte == error.span.start_byte && range.end_byte == error.span.end_byte
    end

    private def valid_decimal_uint64_diagnostic?(error : LexError, revision : SourceRevision, expected : DecimalUInt64LiteralStatus) : Bool
      range = error.diagnostic.offending_range
      return false unless range.start_byte == error.span.start_byte && range.end_byte == error.span.end_byte

      spelling = String.new(error.raw_bytes(revision))
      DecimalUInt64Literal.inspect(spelling).status == expected
    end

    private def valid_decimal_uint8_diagnostic?(error : LexError, revision : SourceRevision, expected : DecimalUInt8LiteralStatus) : Bool
      range = error.diagnostic.offending_range
      return false unless range.start_byte == error.span.start_byte && range.end_byte == error.span.end_byte

      spelling = String.new(error.raw_bytes(revision))
      DecimalUInt8Literal.inspect(spelling).status == expected
    end

    private def valid_decimal_int64_out_of_range_diagnostic?(error : LexError, revision : SourceRevision) : Bool
      range = error.diagnostic.offending_range
      return false unless range.start_byte == error.span.start_byte && range.end_byte == error.span.end_byte

      spelling = String.new(error.raw_bytes(revision))
      DecimalInt64Literal.inspect(spelling).status.out_of_range?
    end

    private def valid_hex_uint8_range_error?(error : LexError, revision : SourceRevision) : Bool
      bytes = error.raw_bytes(revision)
      range = error.diagnostic.offending_range
      return false unless range.start_byte == error.span.start_byte && range.end_byte == error.span.end_byte
      return false unless bytes.size >= 7 && bytes[0] == 0x30_u8 && bytes[1].in?(0x78_u8, 0x58_u8)
      return false unless String.new(bytes[bytes.size - 3...bytes.size]) == "_u8"

      digits = String.new(bytes[2...bytes.size - 3])
      return false if digits.empty? || digits.bytes.any? { |byte| !hexadecimal_digit?(byte.to_i32) }

      first_significant = 0
      while first_significant < digits.bytesize && digits.byte_at(first_significant) == 0x30_u8
        first_significant += 1
      end
      return false if first_significant == digits.bytesize

      significant = digits.byte_slice(first_significant, digits.bytesize - first_significant)
      return true if significant.bytesize > 2

      value = significant.to_i32?(16)
      if value
        value > 255
      else
        false
      end
    end

    private def valid_malformed_class_variable_error?(error : LexError, revision : SourceRevision) : Bool
      bytes = error.raw_bytes(revision)
      range = error.diagnostic.offending_range
      return false unless bytes.size >= 2 && bytes[0] == 0x40_u8 && bytes[1] == 0x40_u8

      if bytes.size == 2
        return range.start_byte == error.span.start_byte && range.end_byte == error.span.end_byte
      end

      return false if bytes.size < 3
      return false unless decimal_digit?(bytes[2].to_i32)
      return false unless range.start_byte == error.span.start_byte + 2 && range.end_byte == range.start_byte + 1

      String.new(bytes[3..]).each_char.all? { |character| class_variable_identifier_part?(character.ord) }
    end

    private def valid_malformed_character_literal_error?(error : LexError, revision : SourceRevision) : Bool
      range = error.diagnostic.offending_range
      start = error.span.start_byte.to_i32
      range.start_byte == error.span.start_byte && range.end_byte == error.span.start_byte + 1 &&
        error.span.start_byte < revision.byte_size && error.diagnostic.message == "Malformed character literal" &&
        start >= 0 && start < revision.bytes.size && revision.bytes[start] == 0x27_u8 &&
        !CharacterLiteralSourceShape.deferred_escape?(revision.bytes, start) &&
        CharacterLiteralSourceShape.read(revision.bytes, start).nil? &&
        CharacterLiteralSourceShape.malformed_finish_byte(revision.bytes, start).to_i64 == error.span.end_byte
    end

    private def class_variable_identifier_part?(codepoint : Int32) : Bool
      (codepoint >= 0x41 && codepoint <= 0x5a) || (codepoint >= 0x61 && codepoint <= 0x7a) ||
        codepoint == 0x5f || codepoint > 0x9f || (codepoint >= 0x30 && codepoint <= 0x39)
    end

    private def decimal_digit?(codepoint : Int32) : Bool
      codepoint >= 0x30 && codepoint <= 0x39
    end

    private def hexadecimal_digit?(byte : Int32) : Bool
      (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x46) || (byte >= 0x61 && byte <= 0x66)
    end
  end
end
