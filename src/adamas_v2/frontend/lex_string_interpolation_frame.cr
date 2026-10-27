module AdamasV2
  private enum LexStringFrameMode
    StringText
    RegexText
    InterpolationCode
  end

  # Parent-linked immutable frames keep nested string/interpolation state in
  # checkpoints without sharing a mutable array between speculative scans.
  private class LexStringFrame
    getter mode : LexStringFrameMode
    getter opening_byte : Int32
    getter delimiter_byte : UInt8
    getter brace_depth : Int32
    getter regex_opening_delimiter_byte : UInt8?
    getter regex_depth : Int32
    getter parent : LexStringFrame?

    def initialize(
      @mode : LexStringFrameMode,
      @opening_byte : Int32,
      @delimiter_byte : UInt8,
      @brace_depth : Int32,
      @regex_opening_delimiter_byte : UInt8?,
      @regex_depth : Int32,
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
        opening_byte = current.opening_byte if current.mode.in?(LexStringFrameMode::StringText, LexStringFrameMode::RegexText)
        frame = current.parent
      end
      opening_byte
    end

    def same?(other : self) : Bool
      left = @top
      right = other.top?
      while left && right
        return false unless left.mode == right.mode && left.opening_byte == right.opening_byte &&
                            left.delimiter_byte == right.delimiter_byte && left.brace_depth == right.brace_depth &&
                            left.regex_opening_delimiter_byte == right.regex_opening_delimiter_byte &&
                            left.regex_depth == right.regex_depth
        left = left.parent
        right = right.parent
      end
      left.nil? && right.nil?
    end

    def push_string(opening_byte : Int32, delimiter_byte : UInt8 = 0x22_u8) : self
      LexStringFrameStack.new(LexStringFrame.new(LexStringFrameMode::StringText, opening_byte, delimiter_byte, 0, nil, 0, @top))
    end

    def push_regex(
      opening_byte : Int32,
      delimiter_byte : UInt8,
      opening_delimiter_byte : UInt8? = nil,
      nesting_depth : Int32 = 0,
    ) : self
      raise ArgumentError.new("regex nesting depth cannot be negative") if nesting_depth < 0
      LexStringFrameStack.new(LexStringFrame.new(
        LexStringFrameMode::RegexText, opening_byte, delimiter_byte, 0,
        opening_delimiter_byte, nesting_depth, @top,
      ))
    end

    def push_interpolation(opening_byte : Int32) : self
      LexStringFrameStack.new(LexStringFrame.new(LexStringFrameMode::InterpolationCode, opening_byte, 0x22_u8, 0, nil, 0, @top))
    end

    def pop : self
      frame = @top || raise ArgumentError.new("cannot pop an empty string frame stack")
      LexStringFrameStack.new(frame.parent)
    end

    def with_top_brace_depth(depth : Int32) : self
      raise ArgumentError.new("string interpolation brace depth cannot be negative") if depth < 0
      frame = @top || raise ArgumentError.new("cannot update an empty string frame stack")
      raise ArgumentError.new("brace depth belongs only to interpolation code") unless frame.mode.interpolation_code?
      LexStringFrameStack.new(LexStringFrame.new(frame.mode, frame.opening_byte, frame.delimiter_byte, depth,
        frame.regex_opening_delimiter_byte, frame.regex_depth, frame.parent))
    end

    def with_top_regex_depth(depth : Int32) : self
      raise ArgumentError.new("regex nesting depth cannot be negative") if depth < 0
      frame = @top || raise ArgumentError.new("cannot update an empty string frame stack")
      raise ArgumentError.new("regex depth belongs only to regex text") unless frame.mode.regex_text?
      LexStringFrameStack.new(LexStringFrame.new(frame.mode, frame.opening_byte, frame.delimiter_byte,
        frame.brace_depth, frame.regex_opening_delimiter_byte, depth, frame.parent))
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

  # Regex framing is independent from ordinary string decoding. The run
  # carries paired-delimiter depth so parser checkpoints and source-owned
  # literal indexing use the same boundary rule.
  private struct LexRegexTextRun
    getter start_byte : Int32
    getter finish_byte : Int32
    getter boundary : LexStringTextBoundaryKind
    getter guard : LexStringGuardKind?
    getter nesting_depth : Int32

    def initialize(
      @start_byte : Int32,
      @finish_byte : Int32,
      @boundary : LexStringTextBoundaryKind,
      @nesting_depth : Int32,
      @guard : LexStringGuardKind? = nil,
    )
    end

    def empty? : Bool
      @start_byte == @finish_byte
    end
  end

  private struct LexRegexOptions
    getter options : String
    getter finish_byte : Int32
    getter valid : Bool

    def initialize(@options : String, @finish_byte : Int32, @valid : Bool)
    end

    def valid? : Bool
      @valid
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
    def self.regex_opening_delimiter?(byte : UInt8) : Bool
      byte.in?(0x28_u8, 0x5b_u8, 0x7b_u8, 0x3c_u8, 0x7c_u8)
    end

    def self.regex_closing_delimiter(opening : UInt8) : UInt8
      case opening
      when 0x28_u8 then 0x29_u8
      when 0x5b_u8 then 0x5d_u8
      when 0x7b_u8 then 0x7d_u8
      when 0x3c_u8 then 0x3e_u8
      else              opening
      end
    end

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

    # Scans raw regex pattern text. For an unpaired delimiter the first
    # unescaped closing byte terminates the pattern even inside `[...]`.
    # Paired %r delimiters track only same-pair nesting.
    def self.scan_regex_text_run(
      revision : SourceRevision,
      start_byte : Int32,
      delimiter_byte : UInt8,
      opening_delimiter_byte : UInt8? = nil,
      nesting_depth : Int32 = 0,
    ) : LexRegexTextRun
      bytes = revision.bytes
      raise ArgumentError.new("regex text scan starts outside the revision") if start_byte < 0 || start_byte > bytes.size
      paired = opening_delimiter_byte && opening_delimiter_byte != delimiter_byte
      if paired && nesting_depth < 1
        raise ArgumentError.new("paired regex delimiter needs an active outer level")
      end
      cursor = start_byte
      depth = nesting_depth

      while cursor < bytes.size
        byte = bytes[cursor]
        if byte == 0x00_u8
          return LexRegexTextRun.new(start_byte, cursor, LexStringTextBoundaryKind::Guarded, depth, LexStringGuardKind::NulByte)
        elsif byte == 0x5c_u8
          return LexRegexTextRun.new(start_byte, cursor, LexStringTextBoundaryKind::EndOfInput, depth) if cursor + 1 >= bytes.size
          return LexRegexTextRun.new(start_byte, cursor, LexStringTextBoundaryKind::Guarded, depth, LexStringGuardKind::NulByte) if bytes[cursor + 1] == 0x00_u8
          cursor += 1 + scalar_width(bytes[cursor + 1])
        elsif byte == 0x23_u8 && cursor + 1 < bytes.size && bytes[cursor + 1] == 0x7b_u8
          return LexRegexTextRun.new(start_byte, cursor, LexStringTextBoundaryKind::InterpolationOpen, depth)
        elsif paired && byte == opening_delimiter_byte
          depth += 1
          cursor += 1
        elsif byte == delimiter_byte
          if paired && depth > 1
            depth -= 1
            cursor += 1
          else
            return LexRegexTextRun.new(start_byte, cursor, LexStringTextBoundaryKind::StringClose, depth)
          end
        else
          cursor += scalar_width(byte)
        end
      end

      LexRegexTextRun.new(start_byte, cursor, LexStringTextBoundaryKind::EndOfInput, depth)
    end

    # Pin removes a backslash only when it escapes slash or ASCII whitespace.
    # For paired %r delimiters, escaping the closer does not remove the slash.
    def self.decode_regex_text(revision : SourceRevision, raw_span : SourceSpan) : LexStringDecodeResult
      raw_span.validate_for!(revision)
      bytes = revision.bytes
      start_byte = raw_span.start_byte.to_i32
      finish_byte = raw_span.end_byte.to_i32
      memory = IO::Memory.new
      cursor = start_byte

      while cursor < finish_byte
        byte = bytes[cursor]
        return LexStringDecodeResult.new(nil, LexStringGuardKind::NulByte) if byte == 0x00_u8
        if byte == 0x23_u8 && cursor + 1 < finish_byte && bytes[cursor + 1] == 0x7b_u8
          return LexStringDecodeResult.new(nil, LexStringGuardKind::InterpolationMarker)
        end
        if byte == 0x5c_u8
          return LexStringDecodeResult.new(nil, LexStringGuardKind::UnsupportedEscape) if cursor + 1 >= finish_byte
          escaped = bytes[cursor + 1]
          return LexStringDecodeResult.new(nil, LexStringGuardKind::NulByte) if escaped == 0x00_u8
          if escaped == 0x2f_u8 || ascii_whitespace?(escaped)
            memory.write_byte(escaped)
            cursor += 2
          else
            width = scalar_width(escaped)
            return LexStringDecodeResult.new(nil, LexStringGuardKind::UnsupportedEscape) if cursor + 1 + width > finish_byte
            memory.write(bytes[cursor...(cursor + 1 + width)])
            cursor += 1 + width
          end
        else
          width = scalar_width(byte)
          return LexStringDecodeResult.new(nil, LexStringGuardKind::UnsupportedEscape) if cursor + width > finish_byte
          memory.write(bytes[cursor...(cursor + width)])
          cursor += width
        end
      end

      LexStringDecodeResult.new(String.new(memory.to_slice))
    end

    # Returns the authored option sequence and byte after the suffix. Unknown
    # ASCII letters are consumed but mark the suffix invalid for the parser.
    def self.scan_regex_options(revision : SourceRevision, start_byte : Int32) : LexRegexOptions
      bytes = revision.bytes
      raise ArgumentError.new("regex options start outside the revision") if start_byte < 0 || start_byte > bytes.size
      cursor = start_byte
      valid = true
      while cursor < bytes.size && ascii_letter?(bytes[cursor])
        valid = false unless bytes[cursor].in?(0x69_u8, 0x6d_u8, 0x78_u8)
        cursor += 1
      end
      LexRegexOptions.new(String.new(bytes[start_byte...cursor]), cursor, valid)
    end

    def self.observe_code_item(stack : LexStringFrameStack, item : LexStringFrameItem) : LexStringFrameTransition
      case item.kind
      when .nested_string_open?
        LexStringFrameTransition.new(stack.push_string(item.start_byte, item.delimiter_byte))
      when .nested_string_close?
        top = stack.top? || raise ArgumentError.new("nested string close has no active frame")
        unless top.mode.in?(LexStringFrameMode::StringText, LexStringFrameMode::RegexText)
          raise ArgumentError.new("nested literal close does not match a text frame")
        end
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

    private def self.ascii_whitespace?(byte : UInt8) : Bool
      byte.in?(0x09_u8, 0x0a_u8, 0x0b_u8, 0x0c_u8, 0x0d_u8, 0x20_u8)
    end

    private def self.ascii_letter?(byte : UInt8) : Bool
      (byte >= 0x41_u8 && byte <= 0x5a_u8) ||
        (byte >= 0x61_u8 && byte <= 0x7a_u8)
    end
  end
end
