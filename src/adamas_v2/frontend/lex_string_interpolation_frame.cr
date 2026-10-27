module AdamasV2
  private enum LexStringFrameMode
    StringText
    InterpolationCode
  end

  # Parent-linked immutable frames keep nested string/interpolation state in
  # checkpoints without sharing a mutable array between speculative scans.
  private class LexStringFrame
    getter mode : LexStringFrameMode
    getter opening_byte : Int32
    getter delimiter_byte : UInt8
    getter brace_depth : Int32
    getter parent : LexStringFrame?

    def initialize(
      @mode : LexStringFrameMode,
      @opening_byte : Int32,
      @delimiter_byte : UInt8,
      @brace_depth : Int32,
      @parent : LexStringFrame?,
    )
    end
  end

  private struct LexStringFrameStack
    @top : LexStringFrame?

    def initialize(@top : LexStringFrame? = nil)
    end

    def empty? : Bool
      @top.nil?
    end

    def top? : LexStringFrame?
      @top
    end

    def root_string_opening_byte? : Int32?
      frame = @top
      opening_byte = nil
      while current = frame
        opening_byte = current.opening_byte if current.mode.string_text?
        frame = current.parent
      end
      opening_byte
    end

    def same?(other : self) : Bool
      left = @top
      right = other.top?
      while left && right
        return false unless left.mode == right.mode && left.opening_byte == right.opening_byte &&
                            left.delimiter_byte == right.delimiter_byte && left.brace_depth == right.brace_depth
        left = left.parent
        right = right.parent
      end
      left.nil? && right.nil?
    end

    def push_string(opening_byte : Int32, delimiter_byte : UInt8 = 0x22_u8) : self
      LexStringFrameStack.new(LexStringFrame.new(LexStringFrameMode::StringText, opening_byte, delimiter_byte, 0, @top))
    end

    def push_interpolation(opening_byte : Int32) : self
      LexStringFrameStack.new(LexStringFrame.new(LexStringFrameMode::InterpolationCode, opening_byte, 0x22_u8, 0, @top))
    end

    def pop : self
      frame = @top || raise ArgumentError.new("cannot pop an empty string frame stack")
      LexStringFrameStack.new(frame.parent)
    end

    def with_top_brace_depth(depth : Int32) : self
      raise ArgumentError.new("string interpolation brace depth cannot be negative") if depth < 0
      frame = @top || raise ArgumentError.new("cannot update an empty string frame stack")
      raise ArgumentError.new("brace depth belongs only to interpolation code") unless frame.mode.interpolation_code?
      LexStringFrameStack.new(LexStringFrame.new(frame.mode, frame.opening_byte, frame.delimiter_byte, depth, frame.parent))
    end
  end

  private enum LexStringTextBoundaryKind
    InterpolationOpen
    StringClose
    Guarded
    EndOfInput
  end

  private enum LexStringGuardKind
    UnsupportedEscape
    UnicodeEscape
    RawNewline
    RawCarriageReturn
    NulByte
    StringDelimiter
    InterpolationMarker
  end

  # One maximal raw text run. finish_byte is the boundary offset; an empty
  # run is valid for describing a boundary but must not become a candidate.
  private struct LexStringTextRun
    getter start_byte : Int32
    getter finish_byte : Int32
    getter boundary : LexStringTextBoundaryKind
    getter guard : LexStringGuardKind?

    def initialize(@start_byte : Int32, @finish_byte : Int32, @boundary : LexStringTextBoundaryKind, @guard : LexStringGuardKind? = nil)
    end

    def empty? : Bool
      @start_byte == @finish_byte
    end
  end

  private struct LexStringDecodeResult
    getter value : String?
    getter guard : LexStringGuardKind?

    def initialize(@value : String?, @guard : LexStringGuardKind? = nil)
    end

    def complete? : Bool
      !@value.nil?
    end
  end

  private enum LexStringFrameItemKind
    OtherCode
    OpenBrace
    CloseBrace
    Trivia
    OpaqueAtom
    NestedStringOpen
    NestedStringClose
  end

  private struct LexStringFrameItem
    getter kind : LexStringFrameItemKind
    getter start_byte : Int32
    getter delimiter_byte : UInt8

    def initialize(@kind : LexStringFrameItemKind, @start_byte : Int32 = 0, @delimiter_byte : UInt8 = 0x22_u8)
    end
  end

  private struct LexStringFrameTransition
    getter stack : LexStringFrameStack
    @interpolation_close : Bool

    def initialize(@stack : LexStringFrameStack, @interpolation_close : Bool = false)
    end

    def interpolation_close? : Bool
      @interpolation_close
    end
  end

  # Shared lexical framing and text decoding. It deliberately does not parse
  # embedded code, so eager Legacy lexing and demand parsing can apply their
  # own admission policies while sharing string boundaries.
  private module LexStringInterpolationKernel
    def self.scan_text_run(
      revision : SourceRevision,
      start_byte : Int32,
      delimiter_byte : UInt8 = 0x22_u8,
    ) : LexStringTextRun
      bytes = revision.bytes
      raise ArgumentError.new("string text scan starts outside the revision") if start_byte < 0 || start_byte > bytes.size
      cursor = start_byte

      while cursor < bytes.size
        byte = bytes[cursor]
        if byte == delimiter_byte
          return LexStringTextRun.new(start_byte, cursor, LexStringTextBoundaryKind::StringClose)
        end
        case byte
        when 0x23_u8
          if cursor + 1 < bytes.size && bytes[cursor + 1] == 0x7b_u8
            return LexStringTextRun.new(start_byte, cursor, LexStringTextBoundaryKind::InterpolationOpen)
          end
          cursor += 1
        when 0x0a_u8
          return LexStringTextRun.new(start_byte, cursor, LexStringTextBoundaryKind::Guarded, LexStringGuardKind::RawNewline) unless delimiter_byte == 0x60_u8
          cursor += 1
        when 0x0d_u8
          return LexStringTextRun.new(start_byte, cursor, LexStringTextBoundaryKind::Guarded, LexStringGuardKind::RawCarriageReturn) unless delimiter_byte == 0x60_u8
          cursor += 1
        when 0x00_u8
          return LexStringTextRun.new(start_byte, cursor, LexStringTextBoundaryKind::Guarded, LexStringGuardKind::NulByte)
        when 0x5c_u8
          # A final backslash cannot escape a byte that does not exist. Keep
          # the string's EOF classification authoritative instead of
          # reporting an unsupported escape before the unterminated quote.
          if cursor + 1 >= bytes.size
            return LexStringTextRun.new(start_byte, cursor, LexStringTextBoundaryKind::EndOfInput)
          end
          guard = escape_guard(bytes, cursor, delimiter_byte)
          return LexStringTextRun.new(start_byte, cursor, LexStringTextBoundaryKind::Guarded, guard) if guard
          cursor += bytes[cursor + 1] == 0x23_u8 ? 3 : 2
        else
          cursor += scalar_width(byte)
        end
      end

      LexStringTextRun.new(start_byte, cursor, LexStringTextBoundaryKind::EndOfInput)
    end

    def self.observe_code_item(stack : LexStringFrameStack, item : LexStringFrameItem) : LexStringFrameTransition
      case item.kind
      when .nested_string_open?
        LexStringFrameTransition.new(stack.push_string(item.start_byte, item.delimiter_byte))
      when .nested_string_close?
        top = stack.top? || raise ArgumentError.new("nested string close has no active frame")
        raise ArgumentError.new("nested string close does not match a string frame") unless top.mode.string_text?
        LexStringFrameTransition.new(stack.pop)
      when .open_brace?
        top = stack.top?
        if top && top.mode.interpolation_code?
          LexStringFrameTransition.new(stack.with_top_brace_depth(top.brace_depth + 1))
        else
          LexStringFrameTransition.new(stack)
        end
      when .close_brace?
        top = stack.top?
        if top && top.mode.interpolation_code?
          if top.brace_depth == 0
            LexStringFrameTransition.new(stack, interpolation_close: true)
          else
            LexStringFrameTransition.new(stack.with_top_brace_depth(top.brace_depth - 1))
          end
        else
          LexStringFrameTransition.new(stack)
        end
      else
        LexStringFrameTransition.new(stack)
      end
    end

    def self.decode_string_text(
      revision : SourceRevision,
      raw_span : SourceSpan,
      delimiter_byte : UInt8 = 0x22_u8,
    ) : LexStringDecodeResult
      raw_span.validate_for!(revision)
      bytes = revision.bytes
      start_byte = raw_span.start_byte.to_i32
      finish_byte = raw_span.end_byte.to_i32
      memory = IO::Memory.new
      cursor = start_byte

      while cursor < finish_byte
        byte = bytes[cursor]
        if byte == delimiter_byte
          return LexStringDecodeResult.new(nil, LexStringGuardKind::StringDelimiter)
        end
        case byte
        when 0x0a_u8
          return LexStringDecodeResult.new(nil, LexStringGuardKind::RawNewline) unless delimiter_byte == 0x60_u8
        when 0x0d_u8
          return LexStringDecodeResult.new(nil, LexStringGuardKind::RawCarriageReturn) unless delimiter_byte == 0x60_u8
        when 0x00_u8
          return LexStringDecodeResult.new(nil, LexStringGuardKind::NulByte)
        when 0x23_u8
          if cursor + 1 < finish_byte && bytes[cursor + 1] == 0x7b_u8
            return LexStringDecodeResult.new(nil, LexStringGuardKind::InterpolationMarker)
          end
        end
        if byte == 0x5c_u8
          return LexStringDecodeResult.new(nil, LexStringGuardKind::UnsupportedEscape) if cursor + 1 >= finish_byte
          escaped = bytes[cursor + 1]
          decoded = case escaped
                    when 0x22_u8 then 0x22_u8
                    when 0x60_u8
                      return LexStringDecodeResult.new(nil, LexStringGuardKind::UnsupportedEscape) unless delimiter_byte == 0x60_u8
                      0x60_u8
                    when 0x5c_u8 then 0x5c_u8
                    when 0x6e_u8 then 0x0a_u8
                    when 0x72_u8 then 0x0d_u8
                    when 0x74_u8 then 0x09_u8
                    when 0x23_u8
                      if cursor + 2 < finish_byte && bytes[cursor + 2] == 0x7b_u8
                        memory.write_byte(0x23_u8)
                        memory.write_byte(0x7b_u8)
                        cursor += 3
                        next
                      else
                        return LexStringDecodeResult.new(nil, LexStringGuardKind::UnsupportedEscape)
                      end
                    when 0x75_u8 then return LexStringDecodeResult.new(nil, LexStringGuardKind::UnicodeEscape)
                    else              return LexStringDecodeResult.new(nil, LexStringGuardKind::UnsupportedEscape)
                    end
          memory.write_byte(decoded)
          cursor += 2
        else
          width = scalar_width(byte)
          memory.write(bytes[cursor, width])
          cursor += width
        end
      end

      LexStringDecodeResult.new(String.new(memory.to_slice))
    end

    private def self.escape_guard(bytes : Bytes, cursor : Int32, delimiter_byte : UInt8) : LexStringGuardKind?
      return LexStringGuardKind::UnsupportedEscape if cursor + 1 >= bytes.size
      escaped = bytes[cursor + 1]
      case escaped
      when 0x22_u8, 0x5c_u8, 0x6e_u8, 0x72_u8, 0x74_u8
        nil
      when 0x60_u8
        delimiter_byte == 0x60_u8 ? nil : LexStringGuardKind::UnsupportedEscape
      when 0x23_u8
        cursor + 2 < bytes.size && bytes[cursor + 2] == 0x7b_u8 ? nil : LexStringGuardKind::UnsupportedEscape
      when 0x75_u8
        LexStringGuardKind::UnicodeEscape
      else
        LexStringGuardKind::UnsupportedEscape
      end
    end

    private def self.scalar_width(first : UInt8) : Int32
      if first < 0x80_u8
        1
      elsif first < 0xe0_u8
        2
      elsif first < 0xf0_u8
        3
      else
        4
      end
    end
  end
end
