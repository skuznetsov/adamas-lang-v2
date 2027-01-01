require "set"

module AdamasV2
  private struct NamedCallArgumentsLiteralScanFact
    getter finish_byte : Int64
    getter complete : Bool

    @interpolation_ranges : Array(Tuple(Int64, Int64))

    def initialize(@finish_byte : Int64, interpolation_ranges : Array(Tuple(Int64, Int64)), @complete : Bool)
      @interpolation_ranges = interpolation_ranges.dup
    end

    def interpolation_ranges : Array(Tuple(Int64, Int64))
      @interpolation_ranges.dup
    end
  end

  # A candidate span only tells the inventory where a RegexLiteral node asks
  # for framing. The scanner still has to derive the opener, closer, options,
  # and interpolation ranges from source before publishing a lexical atom.
  private struct NamedCallArgumentsRegexCandidate
    getter start_byte : Int64
    getter finish_byte : Int64
    getter options : String

    def initialize(@start_byte : Int64, @finish_byte : Int64, @options : String)
    end
  end

  # One literal token encountered at the current interpolation-code depth.
  # Child interpolation ranges belong to this opaque source atom and are
  # scanned as independent expression scopes by RevisionLexicalFacts.
  private struct NamedCallArgumentsLexicalAtomFact
    getter start_byte : Int64
    getter finish_byte : Int64
    getter kind : String

    @interpolation_ranges : Array(Tuple(Int64, Int64))

    def initialize(@start_byte : Int64, @finish_byte : Int64, @kind : String, interpolation_ranges : Array(Tuple(Int64, Int64)))
      @interpolation_ranges = interpolation_ranges.dup
    end

    def interpolation_ranges : Array(Tuple(Int64, Int64))
      @interpolation_ranges.dup
    end
  end

  private struct NamedCallArgumentsLexicalAtomScanFact
    getter complete : Bool

    @atoms : Array(NamedCallArgumentsLexicalAtomFact)
    @tokens : Array(NamedCallArgumentsInterpolationToken)

    def initialize(tokens : Array(NamedCallArgumentsInterpolationToken), atoms : Array(NamedCallArgumentsLexicalAtomFact), @complete : Bool)
      @tokens = tokens.dup
      @atoms = atoms.dup
    end

    def tokens : Array(NamedCallArgumentsInterpolationToken)
      @tokens.dup
    end

    def atoms : Array(NamedCallArgumentsLexicalAtomFact)
      @atoms.dup
    end
  end

  private struct NamedCallArgumentsInterpolationKeywordFact
    getter complete : Bool

    @spans_by_keyword : Hash(String, Array(SourceSpan))

    def initialize(spans_by_keyword : Hash(String, Array(SourceSpan)), @complete : Bool)
      @spans_by_keyword = {} of String => Array(SourceSpan)
      spans_by_keyword.each do |keyword, spans|
        @spans_by_keyword[keyword] = spans.dup
      end
    end

    def spans_for(keyword : String) : Array(SourceSpan)
      (@spans_by_keyword[keyword]? || [] of SourceSpan).dup
    end
  end

  private struct NamedCallArgumentsInterpolationToken
    getter text : String
    getter start_byte : Int64
    getter end_byte : Int64
    getter identifier : Bool
    getter line_before : Bool

    def initialize(@text : String, @start_byte : Int64, @end_byte : Int64, @identifier : Bool, @line_before : Bool)
    end
  end

  private class NamedCallArgumentsInterpolationFrame
    property kind : Int32
    property opener : UInt8
    property closer : UInt8
    property paired : Bool
    property triple : Bool
    property depth : Int32
    property interpolation_start : Int64
    property last_can_end : Bool
    property interpolates : Bool
    property regex_candidate : NamedCallArgumentsRegexCandidate?

    def initialize(
      @kind : Int32,
      @opener : UInt8,
      @closer : UInt8,
      @paired : Bool,
      @triple : Bool,
      @depth : Int32,
      @interpolation_start : Int64,
      @last_can_end : Bool,
      @interpolates : Bool,
      @regex_candidate : NamedCallArgumentsRegexCandidate? = nil,
    )
    end
  end

  # Handles only interpolation metadata reached from literal tokens or already
  # bounded interpolation bodies. It does not discover ordinary calls or alter
  # the source index's primary token stream.
  private class NamedCallArgumentsInterpolationInventory
    QUOTED_FRAME  = 0
    CODE_FRAME    = 1
    PERCENT_FRAME = 2
    REGEX_FRAME   = 3

    KEYWORDS = {
      "abstract", "alias", "as", "asm", "begin", "break", "case", "class",
      "annotation", "def", "do", "else", "elsif", "end", "ensure", "enum", "extend",
      "false", "for", "fun", "if", "in", "include", "lib", "macro", "module",
      "next", "nil", "of", "out", "pointerof", "private", "protected", "public",
      "rescue", "return", "select", "self", "struct", "then", "true", "type",
      "typeof", "unless", "until", "when", "while", "with", "yield",
    }
    EXPRESSION_VALUE_KEYWORDS = {"end", "false", "nil", "self", "true", "yield"}
    PAIRS                     = {"&&=", "||=", "//=", "<<=", ">>=", "...", "::", "&.", "&-=", "&*=", "&-", "&+", "&*", "=>", "->", "===", "==", "!=", ">=", "<=", "&&", "||", "//", "<<", ">>", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", ".."}

    @revision : SourceRevision
    @macro_nodes : Array(SyntaxNode)
    @macro_marker_source_index : MacroMarkerSourceIndex?
    @regex_candidates_by_start : Hash(Int64, NamedCallArgumentsRegexCandidate)
    @invalid_regex_candidates : Bool
    @aggregate_field_keyword_rhs_starts : Hash(Tuple(Int64, Int64, String), Array(Int64))
    @ffi_parameter_keyword_colons : Set(Tuple(Int64, Int64, Int64, String))
    @ffi_candidate_parents : Hash(NodeRef, Array(SyntaxNode))
    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision, macro_nodes : Array(SyntaxNode) = [] of SyntaxNode)
      @macro_nodes = macro_nodes.dup
      @macro_marker_source_index = nil
      @regex_candidates_by_start = {} of Int64 => NamedCallArgumentsRegexCandidate
      @invalid_regex_candidates = false
      @aggregate_field_keyword_rhs_starts = {} of Tuple(Int64, Int64, String) => Array(Int64)
      @ffi_parameter_keyword_colons = Set(Tuple(Int64, Int64, Int64, String)).new
      @ffi_candidate_parents = {} of NodeRef => Array(SyntaxNode)
      @layout = SyntaxSourceLayout.new(@revision, @macro_nodes)
      macro_nodes.each do |candidate|
        next unless candidate.kind.in?(SyntaxNodeKind::LibFunctionParameters, SyntaxNodeKind::LibFunctionDecl,
                      SyntaxNodeKind::LibBody, SyntaxNodeKind::LibDef)

        candidate.children.each do |child_ref|
          (@ffi_candidate_parents[child_ref] ||= [] of SyntaxNode) << candidate
        end
      end
      macro_nodes.each do |node|
        remember_aggregate_field_keyword_hint(node)
        remember_ffi_parameter_keyword_hint(node)
        next unless node.kind.regex_literal?
        options = node.regex_options
        unless options
          @invalid_regex_candidates = true
          next
        end
        begin
          node.span.validate_for!(@revision)
        rescue ArgumentError
          @invalid_regex_candidates = true
          next
        end
        candidate = NamedCallArgumentsRegexCandidate.new(node.span.start_byte, node.span.end_byte, options)
        if @regex_candidates_by_start.has_key?(candidate.start_byte)
          @invalid_regex_candidates = true
        else
          @regex_candidates_by_start[candidate.start_byte] = candidate
        end
      end
    end

    def scan_quoted(start : Int64, quote : UInt8, end_byte : Int64) : NamedCallArgumentsLiteralScanFact
      bytes = @revision.bytes
      triple = quote == 0x22_u8 && triple_quote_at?(bytes, start, quote, end_byte)
      frames = [] of NamedCallArgumentsInterpolationFrame
      frames << NamedCallArgumentsInterpolationFrame.new(
        QUOTED_FRAME, quote, quote, false, triple, 0, -1_i64, false, quote.in?(0x22_u8, 0x60_u8)
      )
      finish, ranges, complete = scan_frames(
        frames,
        start + (triple ? 3 : 1),
        LexStringFrameStack.new.push_string(start.to_i32, quote),
        end_byte,
      )
      NamedCallArgumentsLiteralScanFact.new(finish, ranges, complete)
    end

    def scan_percent(start : Int64, end_byte : Int64) : NamedCallArgumentsLiteralScanFact
      bytes = @revision.bytes
      opening = percent_literal_opening(bytes, start, end_byte)
      unless opening
        return NamedCallArgumentsLiteralScanFact.new(start + 1, [] of Tuple(Int64, Int64), false)
      end
      content_start, opener, closer, paired, interpolates = opening
      frames = [] of NamedCallArgumentsInterpolationFrame
      frames << NamedCallArgumentsInterpolationFrame.new(
        PERCENT_FRAME, opener, closer, paired, false, 1, -1_i64, false, interpolates
      )
      finish, ranges, complete = scan_frames(
        frames,
        content_start,
        LexStringFrameStack.new.push_string(start.to_i32),
        end_byte,
      )
      NamedCallArgumentsLiteralScanFact.new(finish, ranges, complete)
    end

    def scan_regex(start : Int64, end_byte : Int64) : NamedCallArgumentsLiteralScanFact
      candidate = @regex_candidates_by_start[start]?
      return NamedCallArgumentsLiteralScanFact.new(start, [] of Tuple(Int64, Int64), false) if candidate && @invalid_regex_candidates
      return NamedCallArgumentsLiteralScanFact.new(start, [] of Tuple(Int64, Int64), false) unless opening = regex_opening_at(start, end_byte)
      opening_end, opener, delimiter, paired, nesting_depth = opening
      return NamedCallArgumentsLiteralScanFact.new(start, [] of Tuple(Int64, Int64), false) if start > Int32::MAX.to_i64

      frames = [] of NamedCallArgumentsInterpolationFrame
      frames << NamedCallArgumentsInterpolationFrame.new(
        REGEX_FRAME, opener, delimiter, paired, false, nesting_depth, -1_i64, false, true, candidate
      )
      lexical_stack = LexStringFrameStack.new.push_regex(
        start.to_i32, delimiter, paired ? opener : nil, nesting_depth
      )
      finish, ranges, complete = scan_frames(frames, opening_end, lexical_stack, end_byte)
      candidate_matches = !candidate || finish == candidate.finish_byte
      NamedCallArgumentsLiteralScanFact.new(finish, ranges, complete && candidate_matches)
    end

    private def regex_opening_at(start_byte : Int64, end_byte : Int64) : Tuple(Int64, UInt8, UInt8, Bool, Int32)?
      return nil unless start_byte >= 0 && start_byte < end_byte && end_byte <= @revision.byte_size &&
                        start_byte <= Int32::MAX.to_i64
      bytes = @revision.bytes
      if bytes[start_byte.to_i32] == 0x2f_u8
        return {start_byte + 1, 0x2f_u8, 0x2f_u8, false, 0}
      end
      return nil unless bytes[start_byte.to_i32] == 0x25_u8 && start_byte + 2 < end_byte &&
                        bytes[(start_byte + 1).to_i32] == 0x72_u8

      opener = bytes[(start_byte + 2).to_i32]
      return nil unless LexStringInterpolationKernel.regex_opening_delimiter?(opener)
      delimiter = LexStringInterpolationKernel.regex_closing_delimiter(opener)
      paired = delimiter != opener
      {start_byte + 3, opener, delimiter, paired, paired ? 1 : 0}
    end

    # Returns code tokens and opaque literal atoms from the same requested
    # scope. Nested literal contents are represented by interpolation ranges
    # on their owning atom, so consumers can start a fresh lexical/control
    # stack for each child without treating literal text as code.
    def lexical_atoms(
      start_byte : Int64,
      end_byte : Int64,
      include_code_tokens : Bool = false,
    ) : NamedCallArgumentsLexicalAtomScanFact
      unless start_byte >= 0 && start_byte <= end_byte && end_byte <= @revision.byte_size
        return NamedCallArgumentsLexicalAtomScanFact.new(
          [] of NamedCallArgumentsInterpolationToken,
          [] of NamedCallArgumentsLexicalAtomFact,
          false,
        )
      end
      tokens, atoms, _nested_ranges, complete = interpolation_tokens(start_byte, end_byte, include_code_tokens)
      NamedCallArgumentsLexicalAtomScanFact.new(tokens, atoms, complete)
    end

    # Consumes only source ranges authenticated by the literal frame scanner.
    # Nested interpolation literals extend the worklist iteratively.
    def keyword_spans(
      initial_ranges : Array(Tuple(Int64, Int64)),
      spellings : Array(String),
    ) : NamedCallArgumentsInterpolationKeywordFact
      pending = initial_ranges.dup
      seen = Set(Tuple(Int64, Int64)).new
      spans_by_keyword = {} of String => Array(SourceSpan)
      spellings.each { |spelling| spans_by_keyword[spelling] = [] of SourceSpan }
      cursor = 0
      while cursor < pending.size
        range = pending[cursor]
        return NamedCallArgumentsInterpolationKeywordFact.new(spans_by_keyword, false) unless seen.add?(range)
        start_byte, end_byte = range
        unless start_byte >= 0 && start_byte <= end_byte && end_byte <= @revision.byte_size
          return NamedCallArgumentsInterpolationKeywordFact.new(spans_by_keyword, false)
        end
        tokens, _atoms, nested_ranges, complete = interpolation_tokens(start_byte, end_byte)
        return NamedCallArgumentsInterpolationKeywordFact.new(spans_by_keyword, false) unless complete
        tokens.each_with_index do |token, index|
          spellings.each do |spelling|
            next unless token.text == spelling && keyword_token?(tokens, index.to_i32, spelling)
            spans_by_keyword[spelling] << SourceSpan.new(@revision, token.start_byte, token.end_byte)
          end
        end
        nested_ranges.each do |nested|
          pending << nested unless seen.includes?(nested) || pending.includes?(nested)
        end
        cursor += 1
      end
      spans_by_keyword.each_value { |spans| spans.sort_by!(&.start_byte) }
      NamedCallArgumentsInterpolationKeywordFact.new(spans_by_keyword, true)
    end

    private def scan_frames(
      frames : Array(NamedCallArgumentsInterpolationFrame),
      start_cursor : Int64,
      initial_stack : LexStringFrameStack,
      scope_end : Int64,
    ) : Tuple(Int64, Array(Tuple(Int64, Int64)), Bool)
      bytes = @revision.bytes
      ranges = [] of Tuple(Int64, Int64)
      cursor = start_cursor
      lexical_stack = initial_stack
      while cursor < scope_end && !frames.empty?
        frame = frames.last
        byte = bytes[cursor.to_i32]
        if frame.kind == QUOTED_FRAME
          if !frame.triple
            if cursor > Int32::MAX.to_i64
              return {cursor, ranges, false}
            end
            run = LexStringInterpolationKernel.scan_text_run(@revision, cursor.to_i32, frame.opener)
            return {run.finish_byte.to_i64, ranges, false} if run.finish_byte.to_i64 > scope_end
            case run.boundary
            when LexStringTextBoundaryKind::InterpolationOpen
              interpolation_start = run.finish_byte.to_i64
              lexical_stack = lexical_stack.push_interpolation(interpolation_start.to_i32)
              frames << code_frame(interpolation_start + 2)
              cursor = interpolation_start + 2
            when LexStringTextBoundaryKind::StringClose
              lexical_stack = LexStringInterpolationKernel.observe_code_item(
                lexical_stack,
                LexStringFrameItem.new(LexStringFrameItemKind::NestedStringClose, cursor.to_i32),
              ).stack
              frames.pop
              cursor = run.finish_byte.to_i64 + 1
              mark_literal_closed(frames)
            else
              # Do not certify a bounded scan as a complete literal when the
              # canonical text scanner reaches a guard or the end of source.
              return {run.finish_byte.to_i64, ranges, false}
            end
          elsif byte == 0x5c_u8
            cursor += 1
            if cursor < scope_end
              cursor += codepoint_width(bytes, cursor.to_i32)
            else
              return {cursor, ranges, false}
            end
          elsif frame.triple && triple_quote_at?(bytes, cursor, frame.closer)
            lexical_stack = LexStringInterpolationKernel.observe_code_item(
              lexical_stack,
              LexStringFrameItem.new(LexStringFrameItemKind::NestedStringClose, cursor.to_i32),
            ).stack
            frames.pop
            cursor += 3
            mark_literal_closed(frames)
          elsif !frame.triple && byte == frame.closer
            lexical_stack = LexStringInterpolationKernel.observe_code_item(
              lexical_stack,
              LexStringFrameItem.new(LexStringFrameItemKind::NestedStringClose, cursor.to_i32),
            ).stack
            frames.pop
            cursor += 1
            mark_literal_closed(frames)
          elsif frame.interpolates && byte == 0x23_u8 && interpolation_opener_at?(bytes, cursor, scope_end)
            lexical_stack = lexical_stack.push_interpolation(cursor.to_i32)
            frames << code_frame(cursor + 2)
            cursor += 2
          else
            width = codepoint_width(bytes, cursor.to_i32)
            return {cursor, ranges, false} if cursor + width > scope_end
            cursor += width
          end
        elsif frame.kind == PERCENT_FRAME
          if byte == 0x5c_u8
            cursor += 1
            if cursor < scope_end
              cursor += codepoint_width(bytes, cursor.to_i32)
            else
              return {cursor, ranges, false}
            end
          elsif frame.interpolates && byte == 0x23_u8 && interpolation_opener_at?(bytes, cursor, scope_end)
            lexical_stack = lexical_stack.push_interpolation(cursor.to_i32)
            frames << code_frame(cursor + 2)
            cursor += 2
          elsif frame.paired && byte == frame.opener
            frame.depth += 1
            cursor += 1
          elsif byte == frame.closer
            frame.depth -= 1
            cursor += 1
            if frame.depth <= 0
              lexical_stack = LexStringInterpolationKernel.observe_code_item(
                lexical_stack,
                LexStringFrameItem.new(LexStringFrameItemKind::NestedStringClose, (cursor - 1).to_i32),
              ).stack
              frames.pop
              mark_literal_closed(frames)
            end
          else
            width = codepoint_width(bytes, cursor.to_i32)
            return {cursor, ranges, false} if cursor + width > scope_end
            cursor += width
          end
        elsif frame.kind == REGEX_FRAME
          return {cursor, ranges, false} if cursor > Int32::MAX.to_i64
          opening_delimiter : UInt8? = frame.paired ? frame.opener : nil
          run = LexStringInterpolationKernel.scan_regex_text_run(
            @revision, cursor.to_i32, frame.closer, opening_delimiter, frame.depth
          )
          return {run.finish_byte.to_i64, ranges, false} if run.finish_byte.to_i64 > scope_end || run.guard
          frame.depth = run.nesting_depth
          case run.boundary
          when LexStringTextBoundaryKind::InterpolationOpen
            interpolation_start = run.finish_byte.to_i64
            lexical_stack = lexical_stack.push_interpolation(interpolation_start.to_i32)
            frames << code_frame(interpolation_start + 2)
            cursor = interpolation_start + 2
          when LexStringTextBoundaryKind::StringClose
            close_start = run.finish_byte.to_i64
            close_after_delimiter = close_start + 1
            return {close_start, ranges, false} if close_after_delimiter > scope_end || close_after_delimiter > Int32::MAX.to_i64
            options = LexStringInterpolationKernel.scan_regex_options(@revision, close_after_delimiter.to_i32)
            candidate = frame.regex_candidate
            finish = options.finish_byte.to_i64
            candidate_matches = !candidate ||
                                (candidate.finish_byte == finish && candidate.options == options.options)
            unless options.valid? && finish <= scope_end && candidate_matches
              return {finish, ranges, false}
            end
            lexical_stack = LexStringInterpolationKernel.observe_code_item(
              lexical_stack,
              LexStringFrameItem.new(LexStringFrameItemKind::NestedStringClose, close_start.to_i32),
            ).stack
            frames.pop
            cursor = finish
            mark_literal_closed(frames)
          else
            return {run.finish_byte.to_i64, ranges, false}
          end
        else
          marker_kind = if byte.in?(0x7b_u8, 0x25_u8)
                          macro_marker_kind_at(cursor, cursor + 2)
                        else
                          nil
                        end
          if marker_kind && marker_kind.in?(LexTokenKind::MacroControlOpen, LexTokenKind::MacroControlClose)
            return {cursor, ranges, false} if cursor + 2 > scope_end
            cursor += 2
            frame.last_can_end = !marker_kind.macro_control_open?
          elsif @regex_candidates_by_start.has_key?(cursor) ||
                (opening = regex_opening_at(cursor, scope_end)) &&
                (opening[1] != 0x2f_u8 || !frame.last_can_end)
            candidate = @regex_candidates_by_start[cursor]?
            return {cursor, ranges, false} if candidate && @invalid_regex_candidates
            opening = regex_opening_at(cursor, scope_end)
            return {cursor, ranges, false} unless opening
            opening_end, opener, delimiter, paired, depth = opening
            return {cursor, ranges, false} if opening_end > scope_end || cursor > Int32::MAX.to_i64
            frames << NamedCallArgumentsInterpolationFrame.new(
              REGEX_FRAME, opener, delimiter, paired, false, depth, -1_i64, false, true, candidate
            )
            nested_regex_opener : UInt8? = paired ? opener : nil
            lexical_stack = lexical_stack.push_regex(cursor.to_i32, delimiter, nested_regex_opener, depth)
            cursor = opening_end
          elsif byte.in?(0x20_u8, 0x09_u8, 0x0c_u8, 0x0a_u8, 0x0d_u8)
            if byte.in?(0x0a_u8, 0x0d_u8)
              if byte == 0x0d_u8 && cursor + 1 < bytes.size && bytes[(cursor + 1).to_i32] == 0x0a_u8
                return {cursor, ranges, false} if cursor + 2 > scope_end
                cursor += 2
              else
                cursor += 1
              end
              frame.last_can_end = false
            else
              cursor += 1
            end
          elsif byte == 0x23_u8
            cursor = skip_comment(bytes, cursor, scope_end)
          elsif byte == 0x3c_u8 && cursor + 1 < scope_end && bytes[(cursor + 1).to_i32] == 0x3c_u8 &&
                heredoc_introducer_at?(bytes, cursor, scope_end)
            # Heredoc bodies are not framed by this bounded inventory. Do not
            # let their contents contribute source-owner facts.
            return {cursor, ranges, false}
          elsif byte.in?(0x22_u8, 0x60_u8)
            nested_triple = byte == 0x22_u8 && triple_quote_at?(bytes, cursor, byte, scope_end)
            lexical_stack = lexical_stack.push_string(cursor.to_i32, byte)
            frames << NamedCallArgumentsInterpolationFrame.new(
              QUOTED_FRAME, byte, byte, false, nested_triple, 0, -1_i64, false, true
            )
            cursor += nested_triple ? 3 : 1
          elsif byte == 0x27_u8
            next_cursor = skip_character(bytes, cursor, scope_end)
            return {cursor, ranges, false} unless next_cursor && next_cursor > cursor && next_cursor <= scope_end
            cursor = next_cursor
            frame.last_can_end = true
          elsif byte == 0x25_u8 && !frame.last_can_end
            if opening = percent_literal_opening(bytes, cursor, scope_end)
              content_start, opener, closer, paired, interpolates = opening
              lexical_stack = lexical_stack.push_string(cursor.to_i32)
              frames << NamedCallArgumentsInterpolationFrame.new(
                PERCENT_FRAME, opener, closer, paired, false, 1, -1_i64, false, interpolates
              )
              cursor = content_start
            else
              cursor += 1
              frame.last_can_end = false
            end
          elsif byte == 0x40_u8 && cursor + 1 < scope_end && bytes[(cursor + 1).to_i32] == 0x5b_u8
            cursor += 2
            frame.last_can_end = false
          elsif byte == 0x40_u8 || byte == 0x24_u8
            cursor = skip_variable(bytes, cursor, scope_end)
            frame.last_can_end = true
          elsif identifier_start_byte?(byte)
            token_start = cursor
            cursor = skip_identifier(bytes, cursor, scope_end)
            token = NamedCallArgumentsInterpolationToken.new(
              String.new(bytes[token_start.to_i32...cursor.to_i32]), token_start, cursor, true, false
            )
            frame.last_can_end = can_end_expression?(token)
          elsif byte.in?(0x30_u8..0x39_u8)
            cursor = skip_number(bytes, cursor, scope_end)
            frame.last_can_end = true
          elsif byte == 0x7b_u8
            lexical_stack = LexStringInterpolationKernel.observe_code_item(
              lexical_stack,
              LexStringFrameItem.new(LexStringFrameItemKind::OpenBrace, cursor.to_i32),
            ).stack
            frame.last_can_end = false
            cursor += 1
          elsif byte == 0x7d_u8
            transition = LexStringInterpolationKernel.observe_code_item(
              lexical_stack,
              LexStringFrameItem.new(LexStringFrameItemKind::CloseBrace, cursor.to_i32),
            )
            lexical_stack = transition.stack
            cursor += 1
            if transition.interpolation_close?
              # Export only direct children of the literal passed to this scan.
              # Nested string interpolations are discovered when their owning
              # string atom is scanned independently by RevisionLexicalFacts.
              ranges << {frame.interpolation_start, cursor - 1} if frame.interpolation_start >= 0 && frames.size == 2
              frames.pop
              lexical_stack = lexical_stack.pop
              mark_literal_closed(frames)
            else
              frame.last_can_end = true
            end
          else
            if pair = pair_token(bytes, cursor, scope_end)
              return {cursor, ranges, false} if cursor + pair.bytesize > scope_end
              cursor += pair.bytesize
              frame.last_can_end = pair.in?(")", "]", "}")
            else
              frame.last_can_end = byte.in?(0x29_u8, 0x5d_u8)
              width = codepoint_width(bytes, cursor.to_i32)
              return {cursor, ranges, false} if cursor + width > scope_end
              cursor += width
            end
          end
        end
        return {cursor, ranges, false} if cursor > scope_end
      end
      {cursor, ranges, frames.empty? && lexical_stack.empty?}
    end

    private def interpolation_tokens(
      start_byte : Int64,
      end_byte : Int64,
      strict_code_tokens : Bool = false,
    ) : Tuple(Array(NamedCallArgumentsInterpolationToken), Array(NamedCallArgumentsLexicalAtomFact), Array(Tuple(Int64, Int64)), Bool)
      bytes = @revision.bytes
      tokens = [] of NamedCallArgumentsInterpolationToken
      atoms = [] of NamedCallArgumentsLexicalAtomFact
      nested_ranges = [] of Tuple(Int64, Int64)
      cursor = start_byte
      line_before = false
      while cursor < end_byte
        byte = bytes[cursor.to_i32]
        if byte.in?(0x20_u8, 0x09_u8, 0x0c_u8)
          cursor += 1
          next
        elsif byte.in?(0x0a_u8, 0x0d_u8)
          cursor = consume_newline(bytes, cursor, end_byte)
          return {tokens, atoms, nested_ranges, false} if cursor > end_byte
          line_before = true
          next
        elsif byte == 0x23_u8
          cursor = skip_comment(bytes, cursor, end_byte)
          return {tokens, atoms, nested_ranges, false} if cursor > end_byte
          next
        end

        if byte == 0x3c_u8 && cursor + 1 < end_byte && bytes[(cursor + 1).to_i32] == 0x3c_u8 &&
           heredoc_introducer_at?(bytes, cursor, end_byte)
          return {tokens, atoms, nested_ranges, false}
        end

        token_start = cursor
        text = ""
        identifier = false
        marker_kind = if byte.in?(0x7b_u8, 0x25_u8)
                        macro_marker_kind_at(cursor, cursor + 2)
                      else
                        nil
                      end
        if marker_kind && marker_kind.in?(LexTokenKind::MacroControlOpen, LexTokenKind::MacroControlClose)
          return {tokens, atoms, nested_ranges, false} if cursor + 2 > end_byte
          text = String.new(bytes[cursor.to_i32...(cursor + 2).to_i32])
          cursor += 2
        elsif byte == 0x22_u8
          fact = scan_quoted(cursor, byte, end_byte)
          return {tokens, atoms, nested_ranges, false} unless fact.complete && fact.finish_byte <= end_byte
          nested_ranges.concat(fact.interpolation_ranges)
          atoms << NamedCallArgumentsLexicalAtomFact.new(token_start, fact.finish_byte, "string", fact.interpolation_ranges)
          cursor = fact.finish_byte
          text = "<literal>"
        elsif byte == 0x60_u8
          fact = scan_quoted(cursor, byte, end_byte)
          return {tokens, atoms, nested_ranges, false} unless fact.complete && fact.finish_byte <= end_byte
          nested_ranges.concat(fact.interpolation_ranges)
          atoms << NamedCallArgumentsLexicalAtomFact.new(token_start, fact.finish_byte, "command", fact.interpolation_ranges)
          cursor = fact.finish_byte
          text = "<literal>"
        elsif byte == 0x27_u8
          next_cursor = skip_character(bytes, cursor, end_byte)
          return {tokens, atoms, nested_ranges, false} unless next_cursor && next_cursor > token_start && next_cursor <= end_byte
          cursor = next_cursor
          atoms << NamedCallArgumentsLexicalAtomFact.new(token_start, cursor, "character", [] of Tuple(Int64, Int64))
          text = "<literal>"
        elsif @regex_candidates_by_start.has_key?(cursor) ||
              (opening = regex_opening_at(cursor, end_byte)) &&
              (opening[1] != 0x2f_u8 || !can_end_expression?(tokens.last?) || line_before) &&
              !dot_adjacent_floor_division_selector?(bytes, cursor, end_byte, tokens.last?)
          fact = scan_regex(cursor, end_byte)
          return {tokens, atoms, nested_ranges, false} unless fact.complete && fact.finish_byte <= end_byte
          nested_ranges.concat(fact.interpolation_ranges)
          atoms << NamedCallArgumentsLexicalAtomFact.new(token_start, fact.finish_byte, "regex", fact.interpolation_ranges)
          cursor = fact.finish_byte
          text = "<literal>"
        elsif byte == 0x25_u8 && (!can_end_expression?(tokens.last?) || line_before)
          fact = scan_percent(cursor, end_byte)
          return {tokens, atoms, nested_ranges, false} unless fact.complete && fact.finish_byte <= end_byte
          nested_ranges.concat(fact.interpolation_ranges)
          atoms << NamedCallArgumentsLexicalAtomFact.new(token_start, fact.finish_byte, "percent", fact.interpolation_ranges)
          cursor = fact.finish_byte
          text = "<literal>"
        elsif byte == 0x40_u8 && cursor + 1 < end_byte && bytes[(cursor + 1).to_i32] == 0x5b_u8
          cursor += 2
          text = "@["
        elsif byte == 0x24_u8 && cursor + 1 < end_byte && bytes[(cursor + 1).to_i32].in?(0x7e_u8, 0x3f_u8)
          cursor += 2
          text = String.new(bytes[token_start.to_i32...cursor.to_i32])
        elsif byte == 0x40_u8 || byte == 0x24_u8
          cursor = skip_variable(bytes, cursor, end_byte)
          return {tokens, atoms, nested_ranges, false} if cursor > end_byte
          text = "<literal>"
        elsif identifier_start_byte?(byte)
          cursor = skip_identifier(bytes, cursor, end_byte)
          return {tokens, atoms, nested_ranges, false} if cursor > end_byte
          text = String.new(bytes[token_start.to_i32...cursor.to_i32])
          identifier = true
        elsif byte.in?(0x30_u8..0x39_u8)
          cursor = skip_number(bytes, cursor, end_byte)
          return {tokens, atoms, nested_ranges, false} if cursor > end_byte
          text = "<literal>"
        else
          if strict_code_tokens && byte == 0x3a_u8 && !pair_at?(bytes, cursor, "::", end_byte)
            symbol = if cursor <= Int32::MAX.to_i64
                       SymbolLiteralSourceShape.read(bytes, cursor.to_i32)
                     else
                       nil
                     end
            return {tokens, atoms, nested_ranges, false} if symbol && symbol[1].to_i64 > end_byte
            unless symbol || tokens_can_precede_separator_colon?(tokens, cursor)
              return {tokens, atoms, nested_ranges, false}
            end
          end
          if symbol_setter_suffix?(tokens, bytes, cursor)
            text = "="
            cursor += 1
          elsif pair = pair_token(bytes, cursor, end_byte)
            text = pair
            cursor += pair.bytesize
          else
            width = codepoint_width(bytes, cursor.to_i32)
            cursor += width
            text = String.new(bytes[token_start.to_i32...cursor.to_i32])
          end
          return {tokens, atoms, nested_ranges, false} if cursor > end_byte
        end
        tokens << NamedCallArgumentsInterpolationToken.new(text, token_start, cursor, identifier, line_before)
        return {tokens, atoms, nested_ranges, false} if tokens.size.to_i64 > end_byte - start_byte
        line_before = false
      end
      {tokens, atoms, nested_ranges, true}
    end

    private def macro_marker_kind_at(start_byte : Int64, end_byte : Int64) : LexTokenKind?
      return nil unless end_byte == start_byte + 2 && end_byte <= @revision.byte_size
      first = @revision.byte_at(start_byte)
      second = @revision.byte_at(start_byte + 1)
      return nil unless (first == 0x7b_u8 && second == 0x25_u8) ||
                        (first == 0x25_u8 && second == 0x7d_u8)

      # Keep marker replay in the same candidate arena as the literal scan.
      # In particular, a regex expression between `{%` and `%}` needs its
      # authored RegexLiteral span to make the macro-control source pass
      # complete; dropping candidates here turns those markers back into
      # ordinary `%`/brace bytes and invalidates the whole lexical scope.
      index = @macro_marker_source_index ||= MacroMarkerSourceIndex.new(@revision, @macro_nodes)
      kind = index.token_at(start_byte, end_byte)
      kind if kind.try(&.in?(LexTokenKind::MacroControlOpen, LexTokenKind::MacroControlClose))
    end

    private def keyword_token?(tokens : Array(NamedCallArgumentsInterpolationToken), index : Int32, spelling : String) : Bool
      token = tokens[index]?
      return false unless token && token.identifier && token.text == spelling
      following = tokens[index + 1]?
      return false if following && following.text == ":" && token.end_byte == following.start_byte
      return false if index > 0 && tokens[index - 1].text.in?("def", "fun") && !member_or_symbol_name?(tokens, index - 1)

      !member_or_symbol_name?(tokens, index)
    end

    private def member_or_symbol_name?(tokens : Array(NamedCallArgumentsInterpolationToken), index : Int32) : Bool
      return false if index == 0
      previous = tokens[index - 1]
      previous.text.in?(".", "&.", "::") ||
        (previous.text == ":" && previous.end_byte == tokens[index].start_byte)
    end

    # A slash or a percent sign behind such a token is an operator, not the
    # start of a literal. `self` and `end` are values there, and a name behind
    # a dot is a method even when it is spelled like a keyword.
    private def can_end_expression?(token : NamedCallArgumentsInterpolationToken?) : Bool
      return false unless token
      return true if token_can_end_expression?(token)
      return false unless token.identifier

      token.text.in?("end", "false", "nil", "self", "true") ||
        (token.start_byte > 0 && @revision.byte_at(token.start_byte - 1) == '.'.ord.to_u8)
    end

    private def dot_adjacent_floor_division_selector?(
      bytes : Bytes,
      cursor : Int64,
      end_byte : Int64,
      previous_token : NamedCallArgumentsInterpolationToken?,
    ) : Bool
      return false unless previous_token && previous_token.text == "." && previous_token.end_byte == cursor
      return false unless cursor + 2 <= end_byte &&
                          bytes[cursor.to_i32] == 0x2f_u8 && bytes[(cursor + 1).to_i32] == 0x2f_u8
      return false if cursor + 2 < end_byte && bytes[(cursor + 2).to_i32].in?(0x2f_u8, 0x3d_u8)

      true
    end

    private def token_can_end_expression?(token : NamedCallArgumentsInterpolationToken) : Bool
      return true if token.text == "<literal>" || token.text.in?("$~", "$?", ")", "]", "}")
      token.identifier && !KEYWORDS.includes?(token.text)
    end

    private def token_can_precede_separator_colon?(token : NamedCallArgumentsInterpolationToken?) : Bool
      return false unless token
      token_can_end_expression?(token) || (token.identifier && EXPRESSION_VALUE_KEYWORDS.includes?(token.text))
    end

    private def tokens_can_precede_separator_colon?(
      tokens : Array(NamedCallArgumentsInterpolationToken),
      colon_start_byte : Int64,
    ) : Bool
      token = tokens.last?
      return false unless token
      # An adjacent identifier-colon pair can frame a call/hash label even
      # when the identifier spelling is also a control keyword. This is only
      # lexical completeness; parser and owner validation decide admission.
      return true if token.identifier && token.end_byte == colon_start_byte
      return true if aggregate_field_keyword_can_precede_separator_colon?(token, colon_start_byte)
      return true if ffi_parameter_keyword_can_precede_separator_colon?(token, colon_start_byte)
      return true if setter_definition_name_before_colon?(tokens, colon_start_byte)
      return true if contextual_name_can_precede_separator_colon?(tokens)
      return true if transfer_keyword_can_precede_non_symbol_colon?(tokens, colon_start_byte)
      return true if token_can_precede_separator_colon?(token)
      # A pointer type ends a value: `a ? [] of B* : c`.
      return true if token.text.in?("*", "**")
      return false unless token.text == "?" && token.end_byte == token.start_byte + 1_i64
      return false if tokens.size < 2

      # `a[0]? : b`, and a type behind `of`: `a ? [] of B(C)? : d`.
      previous = tokens[tokens.size - 2]
      previous.text.in?("]", ")", "}", "*", "**") && previous.end_byte == token.start_byte
    end

    # A parameterless setter has no closing parenthesis before its result
    # colon. Its contiguous final "=" belongs to the definition name.
    private def setter_definition_name_before_colon?(
      tokens : Array(NamedCallArgumentsInterpolationToken),
      colon_start_byte : Int64,
    ) : Bool
      return false if tokens.size < 3
      suffix = tokens.last
      return false unless suffix.text == "=" && @layout.line_terminator_free?(suffix.end_byte, colon_start_byte)

      name_index = tokens.size - 2
      name = tokens[name_index]
      return false unless name.end_byte == suffix.start_byte

      if name.text == "]"
        return false if name_index < 2
        name_index -= 1
        opening = tokens[name_index]
        return false unless opening.text == "[" && opening.end_byte == name.start_byte
      else
        return false unless name.identifier
        kind = Lexer::KEYWORDS.includes?(name.text) ? LexTokenKind::Keyword : LexTokenKind::Identifier
        return false unless MethodDefinitionNameGrammar.setter_base_name_token?(kind, name.text)
      end

      prefix = name_index - 1
      if prefix >= 2 && tokens[prefix].text == "." && !tokens[prefix].line_before && tokens[prefix - 1].text == "self"
        prefix -= 2
      end
      keyword_token?(tokens, prefix, "def")
    end

    # A Lib aggregate field may use a keyword as a name before its separator
    # colon. The candidate AST span only frames that colon for lexical scanning;
    # LibAggregateOwnershipValidator still authenticates the final source role.
    private def aggregate_field_keyword_can_precede_separator_colon?(
      token : NamedCallArgumentsInterpolationToken,
      colon_start_byte : Int64,
    ) : Bool
      return false unless token.identifier && KEYWORDS.includes?(token.text) && token.end_byte < colon_start_byte

      rhs_starts = @aggregate_field_keyword_rhs_starts[{token.start_byte, token.end_byte, token.text}]?
      !!(rhs_starts && rhs_starts.any? { |rhs_start| colon_start_byte < rhs_start })
    end

    # Keyword-valued identifiers are valid names in the FFI parameter slot.
    # The parser-owned LibFunctionParameter and its exact colon/type boundary
    # only frame this colon for lexical scanning; LibSourceOwnershipValidator
    # still authenticates the final parameter and owner roles.
    private def ffi_parameter_keyword_can_precede_separator_colon?(
      token : NamedCallArgumentsInterpolationToken,
      colon_start_byte : Int64,
    ) : Bool
      token.identifier && KEYWORDS.includes?(token.text) &&
        @ffi_parameter_keyword_colons.includes?({token.start_byte, token.end_byte, colon_start_byte, token.text})
    end

    private def remember_ffi_parameter_keyword_hint(node : SyntaxNode) : Nil
      return unless node.kind.lib_function_parameter? && node.children.size == 1

      spelling = node.name
      name_span = node.name_span
      type = candidate_node(node.children.first)
      return unless spelling && KEYWORDS.includes?(spelling) && name_span && type &&
                    (type.kind.common_type_root? || type.kind.proc_type?) &&
                    node.span.start_byte == name_span.start_byte && node.span.end_byte == type.span.end_byte &&
                    name_span.end_byte < type.span.start_byte

      # Bind the hint to the complete direct FFI ownership chain. This is a
      # scanner aid only; the full source and parent-edge checks remain with
      # LibSourceOwnershipValidator.
      parameters = unique_ffi_candidate_parent(node, SyntaxNodeKind::LibFunctionParameters) || return
      declaration = unique_ffi_candidate_parent(parameters, SyntaxNodeKind::LibFunctionDecl) || return
      body = unique_ffi_candidate_parent(declaration, SyntaxNodeKind::LibBody) || return
      unique_ffi_candidate_parent(body, SyntaxNodeKind::LibDef) || return

      begin
        node.span.validate_for!(@revision)
        name_span.validate_for!(@revision)
        type.span.validate_for!(@revision)
      rescue ArgumentError
        return
      end
      return unless @layout.span_matches?(name_span, spelling)

      colon = @layout.skip_complete_syntax_trivia(name_span.end_byte, type.span.start_byte)
      return unless colon && colon < type.span.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8 &&
                    @layout.skip_complete_syntax_trivia(colon + 1, type.span.start_byte) == type.span.start_byte

      @ffi_parameter_keyword_colons << {name_span.start_byte, name_span.end_byte, colon, spelling}
    end

    private def unique_ffi_candidate_parent(node : SyntaxNode, expected_kind : SyntaxNodeKind) : SyntaxNode?
      parents = @ffi_candidate_parents[node.ref]?
      return nil unless parents && parents.size == 1

      parent = parents.first
      parent if parent.kind == expected_kind && parent.children.includes?(node.ref)
    end

    private def remember_aggregate_field_keyword_hint(node : SyntaxNode) : Nil
      return unless node.kind.lib_aggregate_field? && node.children.size >= 2

      first_name = candidate_node(node.children.first)
      last_name = candidate_node(node.children[node.children.size - 2])
      type = candidate_node(node.children.last)
      spelling = last_name.try(&.name)
      return unless first_name && last_name && type && spelling && KEYWORDS.includes?(spelling)
      begin
        node.span.validate_for!(@revision)
        first_name.span.validate_for!(@revision)
        last_name.span.validate_for!(@revision)
        type.span.validate_for!(@revision)
      rescue ArgumentError
        return
      end
      return unless node.span.start_byte == first_name.span.start_byte && node.span.end_byte == type.span.end_byte
      return unless last_name.kind.var? && last_name.children.empty? && last_name.span.end_byte < type.span.start_byte
      return unless node.children[0...-1].all? do |reference|
                      name = candidate_node(reference)
                      !!(name && name.kind.var? && name.children.empty? && name.name)
                    end

      key = {last_name.span.start_byte, last_name.span.end_byte, spelling}
      (@aggregate_field_keyword_rhs_starts[key] ||= [] of Int64) << type.span.start_byte
    end

    private def candidate_node(reference : NodeRef) : SyntaxNode?
      return nil if reference.index < 0 || reference.index >= @macro_nodes.size.to_i64

      node = @macro_nodes[reference.index.to_i32]?
      node if node && node.ref == reference
    end

    private def transfer_keyword_can_precede_non_symbol_colon?(
      tokens : Array(NamedCallArgumentsInterpolationToken),
      colon_start_byte : Int64,
    ) : Bool
      transfer = tokens.last?
      return false unless transfer && transfer.identifier && transfer.text.in?("return", "break", "next")
      return false unless transfer.end_byte < colon_start_byte

      # This scan establishes only that the lexical source is bounded. A
      # transfer keyword can precede a separator colon after logical operators
      # or nested ternaries too; ExpressionParser's immutable arm context owns
      # the distinction from a keyword label or type declaration.
      true
    end

    # This is lexical framing only. The parser and its owner validators still
    # decide whether a contextual spelling is legal in the source position.
    # Keep the three admitted colon-bearing roles distinct so a keyword seen
    # elsewhere cannot make an incomplete source index appear complete.
    private def contextual_name_can_precede_separator_colon?(
      tokens : Array(NamedCallArgumentsInterpolationToken),
    ) : Bool
      index = tokens.size - 1
      return false if index < 0
      token = tokens[index]
      # Operator method names are valid declaration names even though their
      # tokens are punctuation rather than identifiers. Keep this exception
      # tied to the same `def name` / `def self.name` prefix as the parser.
      return true if method_operator_definition_name?(tokens, index)
      # An anonymous typed block formal has no identifier before its type
      # restriction. Admit only the ampersand in a declaration parameter slot;
      # ordinary `&` expressions still need their own expression-ending rule.
      return declaration_parameter_slot?(tokens, index) if token.text == "&"

      return false unless token.identifier

      if ContextualNameGrammar.definition_keyword_spelling?(token.text)
        return true if directly_follows_definition_keyword?(tokens, index)
        return true if self_receiver_definition_name?(tokens, index)
      end

      if ContextualNameGrammar.internal_parameter_spelling?(token.text) &&
         declaration_parameter_slot?(tokens, index)
        return true
      end

      # A method name behind a dot and a local such as `type` are values, so
      # the colon behind them may separate two branches: `x ? a.def : 1`.
      return true if index > 0 && tokens[index - 1].text.in?(".", "&.")
      # `getter type : T` declares the name `type` in a command argument.
      return true if index > 0 && !token.line_before && tokens[index - 1].identifier &&
                     ContextualNameGrammar.command_argument_keyword_spelling?(token.text)
      ContextualNameGrammar.ordinary_local_keyword_spelling?(token.text) &&
        (typed_local_target_position?(tokens, index) || !can_end_expression?(tokens[index - 1]))
    end

    private def method_operator_definition_name?(
      tokens : Array(NamedCallArgumentsInterpolationToken),
      index : Int32,
    ) : Bool
      return false unless MethodDefinitionNameGrammar.valid_operator_spelling?(tokens[index].text)
      directly_follows_definition_keyword?(tokens, index) || self_receiver_definition_name?(tokens, index)
    end

    private def directly_follows_definition_keyword?(
      tokens : Array(NamedCallArgumentsInterpolationToken),
      index : Int32,
    ) : Bool
      return false if index == 0 || tokens[index].line_before
      tokens[index - 1].text == "def"
    end

    private def self_receiver_definition_name?(
      tokens : Array(NamedCallArgumentsInterpolationToken),
      index : Int32,
    ) : Bool
      return false if index < 3
      return false if tokens[index].line_before || tokens[index - 1].line_before || tokens[index - 2].line_before
      tokens[index - 1].text == "." && tokens[index - 2].text == "self" && tokens[index - 3].text == "def"
    end

    private def declaration_parameter_slot?(
      tokens : Array(NamedCallArgumentsInterpolationToken),
      index : Int32,
    ) : Bool
      return false if index == 0
      slot_start = index - 1
      # A splat, a block marker or an external name can stand before the
      # internal name in its slot.
      if slot_start > 0 && (tokens[slot_start].text.in?("*", "**", "&") || tokens[slot_start].identifier)
        slot_start -= 1
      end
      return false unless tokens[slot_start].text.in?("(", ",")

      opening = if tokens[slot_start].text == "("
                  slot_start
                else
                  enclosing_open_parenthesis(tokens, slot_start)
                end
      if opening
        declaration_parameter_list_opening?(tokens, opening)
      else
        false
      end
    end

    private def enclosing_open_parenthesis(
      tokens : Array(NamedCallArgumentsInterpolationToken),
      before_index : Int32,
    ) : Int32?
      expected_openers = [] of String
      cursor = before_index - 1
      while cursor >= 0
        case tokens[cursor].text
        when ")"
          expected_openers << "("
        when "]"
          expected_openers << "["
        when "}"
          expected_openers << "{"
        when "(", "[", "{"
          if expected = expected_openers.pop?
            return nil unless tokens[cursor].text == expected
          elsif tokens[cursor].text == "("
            return cursor
          else
            return nil
          end
        end
        cursor -= 1
      end
      nil
    end

    private def declaration_parameter_list_opening?(
      tokens : Array(NamedCallArgumentsInterpolationToken),
      opening : Int32,
    ) : Bool
      name_index = opening - 1
      # A setter name ends in `=`, as in `def size=(` and `def []=(`.
      if name_index > 1 && tokens[name_index].text == "=" &&
         tokens[name_index - 1].end_byte == tokens[name_index].start_byte
        name_index -= 1
      end
      name_index -= 1 if name_index > 1 && tokens[name_index].text == "?" && tokens[name_index - 1].text == "]"
      index_name = name_index > 1 && tokens[name_index].text == "]" && tokens[name_index - 1].text == "["
      name_index -= 1 if index_name
      return false if name_index < 1
      method_name = tokens[name_index]
      if method_name.identifier || index_name
        return true if tokens[name_index - 1].text.in?("def", "fun", "macro")

        return name_index >= 3 && tokens[name_index - 1].text == "." &&
          tokens[name_index - 2].text == "self" && tokens[name_index - 3].text == "def"
      end
      return false unless MethodDefinitionNameGrammar.valid_operator_spelling?(method_name.text)

      tokens[name_index - 1].text == "def" ||
        name_index >= 3 && tokens[name_index - 1].text == "." &&
          tokens[name_index - 2].text == "self" && tokens[name_index - 3].text == "def"
    end

    private def typed_local_target_position?(
      tokens : Array(NamedCallArgumentsInterpolationToken),
      index : Int32,
    ) : Bool
      token = tokens[index]
      # A lexical scope start is a valid typed-local statement position too.
      # This only lets the source inventory frame a non-symbol separator
      # colon; parser and ownership validation remain responsible for syntax.
      return true if index == 0 || token.line_before
      previous = tokens[index - 1].text
      previous.in?("(", "[", "{", ",", ";", "then", "do", "else", "rescue", "ensure")
    end

    private def code_frame(start : Int64) : NamedCallArgumentsInterpolationFrame
      NamedCallArgumentsInterpolationFrame.new(CODE_FRAME, 0_u8, 0_u8, false, false, 1, start, false, false)
    end

    private def mark_literal_closed(frames : Array(NamedCallArgumentsInterpolationFrame)) : Nil
      if parent = frames.last?
        parent.last_can_end = true if parent.kind == CODE_FRAME
      end
    end

    private def percent_literal_opening(bytes : Bytes, start : Int64, limit : Int64) : Tuple(Int64, UInt8, UInt8, Bool, Bool)?
      cursor = start + 1
      kind = 0_u8
      if cursor < limit && bytes[cursor.to_i32].in?(0x71_u8, 0x51_u8, 0x77_u8, 0x57_u8, 0x69_u8, 0x49_u8, 0x78_u8, 0x72_u8)
        kind = bytes[cursor.to_i32]
        cursor += 1
      end
      return nil if cursor >= limit
      opener = bytes[cursor.to_i32]
      return nil if opener.in?(0x20_u8, 0x09_u8, 0x0a_u8, 0x0d_u8) || identifier_part_byte?(opener)
      closer = case opener
               when 0x28_u8 then 0x29_u8
               when 0x5b_u8 then 0x5d_u8
               when 0x7b_u8 then 0x7d_u8
               when 0x3c_u8 then 0x3e_u8
               else              opener
               end
      interpolates = kind == 0_u8 || kind.in?(0x51_u8, 0x57_u8, 0x49_u8, 0x78_u8, 0x72_u8)
      {cursor + 1, opener, closer, opener != closer, interpolates}
    end

    private def skip_character(bytes : Bytes, start : Int64, limit : Int64) : Int64?
      return nil if start > Int32::MAX.to_i64 || start >= limit
      return nil if CharacterLiteralSourceShape.deferred_escape?(bytes, start.to_i32)
      literal = CharacterLiteralSourceShape.read(bytes, start.to_i32) || return nil
      finish = literal.finish_byte.to_i64
      finish <= limit ? finish : nil
    end

    private def skip_comment(bytes : Bytes, start : Int64, limit : Int64) : Int64
      cursor = start
      while cursor < limit && !bytes[cursor.to_i32].in?(0x0a_u8, 0x0d_u8)
        cursor += codepoint_width(bytes, cursor.to_i32)
      end
      cursor
    end

    private def skip_variable(bytes : Bytes, start : Int64, limit : Int64) : Int64
      cursor = start + 1
      cursor += 1 if bytes[start.to_i32] == 0x40_u8 && cursor < limit && bytes[cursor.to_i32] == 0x40_u8
      return cursor + 1 if bytes[start.to_i32] == 0x24_u8 && cursor < limit && bytes[cursor.to_i32].in?(0x7e_u8, 0x3f_u8)
      return cursor unless cursor < limit && identifier_start_byte?(bytes[cursor.to_i32])
      skip_identifier(bytes, cursor, limit)
    end

    private def skip_identifier(bytes : Bytes, start : Int64, limit : Int64) : Int64
      cursor = start + codepoint_width(bytes, start.to_i32)
      while cursor < limit && identifier_part_byte?(bytes[cursor.to_i32])
        cursor += codepoint_width(bytes, cursor.to_i32)
      end
      if cursor < limit && bytes[cursor.to_i32].in?(0x3f_u8, 0x21_u8) &&
         !(cursor + 1 < limit && bytes[(cursor + 1).to_i32] == 0x3d_u8)
        cursor += 1
      end
      cursor
    end

    private def skip_number(bytes : Bytes, start : Int64, limit : Int64) : Int64
      cursor = start
      while cursor < limit && identifier_part_byte?(bytes[cursor.to_i32])
        byte = bytes[cursor.to_i32]
        cursor += byte >= 0x80_u8 ? codepoint_width(bytes, cursor.to_i32) : 1_i64
      end
      cursor
    end

    private def consume_newline(bytes : Bytes, start : Int64, limit : Int64) : Int64
      bytes[start.to_i32] == 0x0d_u8 && start + 1 < limit && bytes[(start + 1).to_i32] == 0x0a_u8 ? start + 2 : start + 1
    end

    # Crystal reads `:b=>1` as the symbol `:b=` and a comparison.
    private def symbol_setter_suffix?(
      tokens : Array(NamedCallArgumentsInterpolationToken),
      bytes : Bytes,
      start : Int64,
    ) : Bool
      return false unless bytes[start.to_i32] == 0x3d_u8 && bytes[(start + 1).to_i32]? != 0x3d_u8 && tokens.size > 1
      colon, name = tokens[-2], tokens[-1]
      colon.text == ":" && colon.end_byte == name.start_byte && name.identifier && name.end_byte == start
    end

    private def pair_token(bytes : Bytes, start : Int64, limit : Int64 = bytes.size.to_i64) : String?
      # Crystal tokenizes `&->` as the bitwise-and token followed by `->`;
      # do not let the wrapping-minus prefix steal the start of the arrow.
      return "&" if pair_at?(bytes, start, "&->", limit)

      PAIRS.each do |candidate|
        return candidate if pair_at?(bytes, start, candidate, limit)
      end
      nil
    end

    private def pair_at?(bytes : Bytes, start : Int64, value : String, limit : Int64 = bytes.size.to_i64) : Bool
      return false if start + value.bytesize > limit
      value.bytes.each_with_index.all? { |byte, offset| bytes[(start + offset).to_i32] == byte }
    end

    private def triple_quote_at?(bytes : Bytes, start : Int64, quote : UInt8, limit : Int64 = bytes.size.to_i64) : Bool
      start + 2 < limit && bytes[start.to_i32] == quote && bytes[(start + 1).to_i32] == quote && bytes[(start + 2).to_i32] == quote
    end

    private def interpolation_opener_at?(bytes : Bytes, start : Int64, limit : Int64 = bytes.size.to_i64) : Bool
      start + 1 < limit && bytes[start.to_i32] == 0x23_u8 && bytes[(start + 1).to_i32] == 0x7b_u8
    end

    private def heredoc_introducer_at?(bytes : Bytes, start : Int64, limit : Int64) : Bool
      return false if start + 2 >= limit
      bytes[(start + 2).to_i32].in?(0x2d_u8, 0x7e_u8, 0x22_u8, 0x27_u8)
    end

    private def identifier_start_byte?(byte : UInt8) : Bool
      byte == 0x5f_u8 || byte.in?(0x41_u8..0x5a_u8) || byte.in?(0x61_u8..0x7a_u8) || byte >= 0x80_u8
    end

    private def identifier_part_byte?(byte : UInt8) : Bool
      identifier_start_byte?(byte) || byte.in?(0x30_u8..0x39_u8)
    end

    private def codepoint_width(bytes : Bytes, offset : Int32) : Int64
      first = bytes[offset]
      first < 0x80_u8 ? 1_i64 : first < 0xe0_u8 ? 2_i64 : first < 0xf0_u8 ? 3_i64 : 4_i64
    end
  end
end
