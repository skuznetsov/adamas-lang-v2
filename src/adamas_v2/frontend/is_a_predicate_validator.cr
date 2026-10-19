require "set"

module AdamasV2
  # Authenticates the source corridor and payload-free receiver/type shape for
  # the measured `receiver.is_a?(Type)` syntax. Parser ownership remains the
  # authority for deciding which expression and type slots may create it.
  private class IsAPredicateShapeValidator
    def initialize(@revision : SourceRevision, @layout : SyntaxSourceLayout)
      @source_index = IsAPredicateSourceIndex.new(@revision)
    end

    def valid_source_layout?(receiver_span : SourceSpan, type_span : SourceSpan, predicate_span : SourceSpan) : Bool
      receiver_span.validate_for!(@revision)
      type_span.validate_for!(@revision)
      predicate_span.validate_for!(@revision)
      return false unless predicate_span.start_byte == receiver_span.start_byte &&
                          receiver_span.end_byte < type_span.start_byte &&
                          type_span.end_byte <= predicate_span.end_byte &&
                          @source_index.authored_receiver_start?(receiver_span.start_byte)

      dot = @layout.skip_complete_syntax_trivia(receiver_span.end_byte, predicate_span.end_byte)
      return false unless dot && dot < type_span.start_byte && @revision.byte_at(dot) == '.'.ord.to_u8

      keyword = @layout.skip_complete_syntax_trivia(dot + 1, type_span.start_byte)
      return false unless keyword && @source_index.authored_is_a_token?(keyword)

      keyword_end = keyword + "is_a?".bytesize.to_i64
      return false unless keyword_end <= type_span.start_byte && @layout.keyword_matches_at?(keyword, "is_a?")

      opener = @layout.skip_complete_syntax_trivia(keyword_end, predicate_span.end_byte)
      return false unless opener

      if opener < predicate_span.end_byte && @revision.byte_at(opener) == '('.ord.to_u8
        closing = predicate_span.end_byte - 1
        return false unless closing > opener && @revision.byte_at(closing) == ')'.ord.to_u8 &&
                            @layout.skip_complete_syntax_trivia(opener + 1, type_span.start_byte) == type_span.start_byte &&
                            @layout.skip_complete_syntax_trivia(type_span.end_byte, closing) == closing

        true
      else
        # The measured unparenthesized route requires a same-line separator;
        # multiline type formatting is admitted only inside the call form.
        opener == type_span.start_byte && keyword_end < type_span.start_byte &&
          @layout.skip_horizontal_only(keyword_end, type_span.start_byte) == type_span.start_byte &&
          type_span.end_byte == predicate_span.end_byte
      end
    rescue ArgumentError
      false
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      refs = node.children
      node.span.validate_for!(@revision)

      unless input.revision.id == @revision.id && node.kind.is_a_predicate? &&
             valid_metadata_absence?(node) && children.size == 2 && refs.size == 2 &&
             children.each_with_index.all? { |child, index| child.ref == refs[index] }
        raise ArgumentError.new("IsAPredicate requires an ordered receiver and type with no payload or metadata")
      end

      receiver = children[0]
      type = children[1]
      unless receiver_kind?(receiver) && valid_type_shape?(type) &&
             receiver.span.start_byte < receiver.span.end_byte &&
             type.span.start_byte < type.span.end_byte &&
             valid_source_layout?(receiver.span, type.span, node.span)
        raise ArgumentError.new("IsAPredicate source layout must authenticate its receiver, type, and authored is_a? token")
      end
    end

    private def valid_metadata_absence?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty?
    end

    private def receiver_kind?(node : SyntaxNode) : Bool
      node.kind.in?(SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::Var,
        SyntaxNodeKind::Call, SyntaxNodeKind::InstanceVariable)
    end

    private def type_kind?(node : SyntaxNode) : Bool
      node.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType,
        SyntaxNodeKind::UnionType, SyntaxNodeKind::NilableType)
    end

    private def valid_type_shape?(node : SyntaxNode) : Bool
      return false unless type_kind?(node)

      children = node.children
      case node.kind
      when .path?
        children.size >= 1 && complete_path_token_end?(node.span.end_byte)
      when .generic_type?
        children.size >= 2
      when .union_type?
        children.size >= 2
      when .nilable_type?
        children.size == 1
      else
        false
      end
    end

    # A Path span may be a valid prefix of a longer identifier. This local
    # IsA check closes that borrowing route without changing shared Path
    # validation for other syntax positions.
    private def complete_path_token_end?(offset : Int64) : Bool
      return true if offset >= @revision.byte_size

      byte = @revision.byte_at(offset)
      !(identifier_part?(byte) || byte.in?(0x3f_u8, 0x21_u8))
    end

    private def identifier_part?(byte : UInt8) : Bool
      byte >= 0x80_u8 || byte == 0x5f_u8 ||
        (byte >= 0x41_u8 && byte <= 0x5a_u8) ||
        (byte >= 0x61_u8 && byte <= 0x7a_u8) ||
        (byte >= 0x30_u8 && byte <= 0x39_u8)
    end
  end

  # Demand-driven source-origin index. It records only authored `is_a?` token
  # starts outside comments and the scanner's plain one-line string form;
  # unsupported literal/macro regions stop later lookups from borrowing bytes.
  private class IsAPredicateSourceIndex
    @tokens : Set(Int64)
    @receiver_starts : Set(Int64)
    @cursor : Int64
    @stopped : Bool

    def initialize(@revision : SourceRevision)
      @tokens = Set(Int64).new
      @receiver_starts = Set(Int64).new
      @cursor = 0_i64
      @stopped = !@revision.valid_utf8?
    end

    def authored_is_a_token?(offset : Int64) : Bool
      return false if offset < 0 || offset >= @revision.byte_size
      index_through(offset) unless @stopped
      @tokens.includes?(offset)
    end

    def authored_receiver_start?(offset : Int64) : Bool
      return false if offset < 0 || offset >= @revision.byte_size
      index_through(offset) unless @stopped
      @receiver_starts.includes?(offset)
    end

    private def index_through(offset : Int64) : Nil
      while !@stopped && @cursor <= offset && @cursor < @revision.byte_size
        byte = @revision.byte_at(@cursor)
        case byte
        when 0x28_u8
          @receiver_starts << @cursor
          @cursor += 1
        when 0x20_u8, 0x09_u8, 0x0a_u8, 0x3b_u8, 0x2e_u8, 0x29_u8,
             0x5b_u8, 0x5d_u8, 0x7d_u8, 0x2c_u8, 0x3a_u8, 0x3d_u8,
             0x26_u8, 0x7c_u8, 0x21_u8, 0x3f_u8, 0x2b_u8, 0x2d_u8, 0x2a_u8,
             0x3e_u8
          @cursor += 1
        when 0x23_u8
          if location_directive_at?(@cursor)
            @stopped = true
          else
            skip_comment
          end
        when 0x22_u8
          skip_plain_string
        when 0x7b_u8
          if @cursor + 1 < @revision.byte_size &&
             @revision.byte_at(@cursor + 1).in?(0x7b_u8, 0x25_u8)
            @stopped = true
          else
            @cursor += 1
          end
        when 0x3c_u8
          if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x3c_u8
            operator_end = @cursor + 2
            if operator_end < @revision.byte_size && @revision.byte_at(operator_end).in?(0x20_u8, 0x09_u8)
              @cursor = operator_end
            else
              @stopped = true
            end
          else
            @cursor += 1
          end
        when 0x25_u8, 0x2f_u8, 0x27_u8, 0x5c_u8, 0x60_u8
          @stopped = true
        when 0x24_u8
          # Global variables and other dollar-prefixed forms are outside the
          # measured receiver grammar. Do not resume inside their identifier.
          @stopped = true
        when 0x0d_u8
          if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x0a_u8
            @cursor += 2
          else
            @stopped = true
          end
        when 0x00_u8
          @stopped = true
        else
          if identifier_start?(byte)
            scan_identifier
          elsif byte == '@'.ord.to_u8
            scan_instance_variable
          else
            @cursor += codepoint_width_at(@cursor)
          end
        end
      end
    end

    private def scan_identifier : Nil
      start = @cursor
      @receiver_starts << start if receiver_origin_start_allowed?(start)
      @cursor += codepoint_width_at(@cursor)
      while @cursor < @revision.byte_size && identifier_part?(@revision.byte_at(@cursor))
        @cursor += codepoint_width_at(@cursor)
      end
      if @cursor < @revision.byte_size && @revision.byte_at(@cursor).in?(0x3f_u8, 0x21_u8)
        @cursor += 1
      end
      finish = @cursor
      if receiver_origin_start_allowed?(start) && finish - start == "is_a?".bytesize && ascii_at?(start, "is_a?") &&
         (finish >= @revision.byte_size || !identifier_part_or_suffix?(@revision.byte_at(finish)))
        @tokens << start
      end
    end

    private def receiver_origin_start_allowed?(start : Int64) : Bool
      return true if start == 0

      previous = @revision.byte_at(start - 1)
      # An identifier adjoining a numeric token is rejected by the scanner's
      # numeric-extension path, and an identifier after ':' may be a symbol or
      # keyword label. Neither proves a receiver token starts at this byte.
      !digit?(previous) && previous != 0x3a_u8
    end

    private def digit?(byte : UInt8) : Bool
      byte >= 0x30_u8 && byte <= 0x39_u8
    end

    private def scan_instance_variable : Nil
      start = @cursor
      following = start + 1
      if following < @revision.byte_size && @revision.byte_at(following) == '@'.ord.to_u8
        # Consume class variables as a whole token, but never expose their
        # second sigil or name as an instance-variable receiver start.
        @cursor = following + 1
        skip_identifier_tail if @cursor < @revision.byte_size && identifier_start?(@revision.byte_at(@cursor))
      elsif following < @revision.byte_size && identifier_start?(@revision.byte_at(following))
        @receiver_starts << start
        @cursor = following
        skip_identifier_tail
      else
        @cursor = following
      end
    end

    private def skip_identifier_tail : Nil
      @cursor += codepoint_width_at(@cursor)
      while @cursor < @revision.byte_size && identifier_part?(@revision.byte_at(@cursor))
        @cursor += codepoint_width_at(@cursor)
      end
    end

    private def skip_comment : Nil
      while @cursor < @revision.byte_size
        byte = @revision.byte_at(@cursor)
        if byte == 0x0a_u8
          @cursor += 1
          return
        elsif byte == 0x0d_u8
          if @cursor + 1 < @revision.byte_size && @revision.byte_at(@cursor + 1) == 0x0a_u8
            @cursor += 2
            return
          end
          @stopped = true
          return
        elsif byte == 0x00_u8
          @stopped = true
          return
        else
          @cursor += codepoint_width_at(@cursor)
        end
      end
    end

    private def skip_plain_string : Nil
      cursor = @cursor + 1
      while cursor < @revision.byte_size
        byte = @revision.byte_at(cursor)
        if byte == 0x22_u8
          @cursor = cursor + 1
          return
        elsif byte.in?(0x00_u8, 0x0a_u8, 0x0d_u8, 0x5c_u8)
          @stopped = true
          return
        elsif byte == 0x23_u8 && cursor + 1 < @revision.byte_size &&
              @revision.byte_at(cursor + 1) == 0x7b_u8
          @stopped = true
          return
        else
          cursor += codepoint_width_at(cursor)
        end
      end
      @stopped = true
    end

    private def location_directive_at?(offset : Int64) : Bool
      ascii_at?(offset, "#<loc:")
    end

    private def ascii_at?(offset : Int64, spelling : String) : Bool
      return false if offset < 0 || offset + spelling.bytesize.to_i64 > @revision.byte_size
      spelling.to_slice.each_with_index.all? do |byte, index|
        @revision.byte_at(offset + index.to_i64) == byte
      end
    end

    private def codepoint_width_at(offset : Int64) : Int64
      first = @revision.byte_at(offset)
      if first < 0x80_u8
        1_i64
      elsif first < 0xe0_u8
        2_i64
      elsif first < 0xf0_u8
        3_i64
      else
        4_i64
      end
    end

    private def identifier_start?(byte : UInt8) : Bool
      byte >= 0x80_u8 || byte == 0x5f_u8 ||
        (byte >= 0x41_u8 && byte <= 0x5a_u8) || (byte >= 0x61_u8 && byte <= 0x7a_u8)
    end

    private def identifier_part?(byte : UInt8) : Bool
      identifier_start?(byte) || (byte >= 0x30_u8 && byte <= 0x39_u8)
    end

    private def identifier_part_or_suffix?(byte : UInt8) : Bool
      identifier_part?(byte) || byte.in?(0x3f_u8, 0x21_u8)
    end
  end
end
