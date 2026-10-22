require "set"

module AdamasV2
  # Rechecks the exact source-backed ArrayLiteral shape at publication. This
  # remains independent of HashLiteral shape validation.
  private class EmptyTypedArrayValidator
    def initialize(
      @revision : SourceRevision,
      @layout : SyntaxSourceLayout,
      @source_index : TypedLiteralSourceIndex,
    )
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      refs = node.children
      node.span.validate_for!(@revision)

      unless input.revision.id == @revision.id && node.kind.array_literal? &&
             valid_metadata_absence?(node) && children.size == 1 && refs.size == 1 &&
             children.first.ref == refs.first && valid_type_child?(children.first)
        raise ArgumentError.new("ArrayLiteral requires exactly one ordered recursive type child and no metadata")
      end

      type_node = children.first
      type_node.span.validate_for!(@revision)
      unless type_node.span.start_byte >= node.span.start_byte &&
             type_node.span.end_byte == node.span.end_byte && valid_type_source_span?(type_node) &&
             valid_array_source_layout?(node, type_node)
        raise ArgumentError.new("ArrayLiteral requires source-owned adjacent brackets, of, and one recursive type")
      end
    end

    private def valid_type_child?(node : SyntaxNode) : Bool
      case node.kind.to_s
      when "Path", "GenericType", "NilableType", "GroupedType", "UnionType"
        true
      else
        false
      end
    end

    private def valid_metadata_absence?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty?
    end

    private def valid_type_source_span?(type_node : SyntaxNode) : Bool
      spelling = String.new(@revision.bytes[type_node.span.start_byte.to_i...type_node.span.end_byte.to_i])
      @layout.keyword_span_matches?(type_node.span, spelling)
    end

    private def valid_array_source_layout?(node : SyntaxNode, type_node : SyntaxNode) : Bool
      start_byte = node.span.start_byte
      finish_byte = node.span.end_byte
      return false unless start_byte < finish_byte && @layout.span_matches_at?(start_byte, "[]") &&
                          type_node.span.end_byte == finish_byte && @source_index.authored_open_bracket?(start_byte)

      close = start_byte + 1
      of_start = next_horizontal_marker(close + 1, type_node.span.start_byte, "of")
      return false unless of_start
      after_of = of_start + 2

      horizontal_only?(close + 1, of_start) && after_of < type_node.span.start_byte &&
        horizontal_only?(after_of, type_node.span.start_byte)
    end

    private def next_horizontal_marker(start_byte : Int64, finish_byte : Int64, marker : String) : Int64?
      return nil if start_byte > finish_byte
      marker_start = @layout.skip_horizontal_only(start_byte, finish_byte)
      return nil unless marker_start && marker_start + marker.bytesize.to_i64 <= finish_byte &&
                        @layout.span_matches_at?(marker_start, marker)
      marker_start
    end

    private def horizontal_only?(start_byte : Int64, finish_byte : Int64) : Bool
      @layout.skip_horizontal_only(start_byte, finish_byte) == finish_byte
    end
  end

  private class EmptyTypedArrayLexicalFrame
    property closer : LexTokenKind?, call_arguments : Bool, argument_slot : Bool
    property named_key_pending : Bool

    def initialize(@closer : LexTokenKind? = nil, @call_arguments : Bool = false)
      @argument_slot = @call_arguments
      @named_key_pending = false
    end
  end

  private class EmptyTypedArrayLexicalRoles
    @frames = [EmptyTypedArrayLexicalFrame.new]
    @last_kind : LexTokenKind?
    @last_value : String?
    @gap_horizontal = false
    @method_paren_pending = false
    @trusted = true

    def source_colon_allowed? : Bool
      return false unless @trusted
      frame = @frames.last
      frame.call_arguments && frame.named_key_pending && !@gap_horizontal &&
        @last_kind.try(&.identifier?) == true
    end

    def consume(candidate : LexScanCandidate) : Nil
      if candidate.event_kind.trivia?
        if candidate.trivia_kind.try(&.newline?)
          @frames.last.named_key_pending = false
          @last_kind = @last_value = nil
          @gap_horizontal = @method_paren_pending = false
        elsif candidate.trivia_kind.try(&.horizontal_space?)
          @gap_horizontal = true
        end
        return
      end
      return unless candidate.event_kind.token?
      kind = candidate.token_kind
      return unless kind
      value = candidate.token_value || ""
      frame = @frames.last
      label_colon = kind.colon? && frame.call_arguments && frame.named_key_pending &&
                    !@gap_horizontal && @last_kind.try(&.identifier?) == true

      if kind.keyword? && value == "def"
        frame.named_key_pending = false
        @method_paren_pending = true
      elsif (kind.keyword? && value == "end") || kind.semicolon?
        frame.named_key_pending = false
        @method_paren_pending = false
      end

      if frame.call_arguments
        if kind.comma?
          frame.named_key_pending = false
          frame.argument_slot = true
        elsif !label_colon
          frame.named_key_pending = false if frame.named_key_pending
          if frame.argument_slot
            frame.argument_slot = false
            frame.named_key_pending = kind.identifier?
          end
        end
      end

      if label_colon
        frame.named_key_pending = false
      elsif kind.left_paren? || kind.left_bracket? || kind.left_brace?
        call_arguments = kind.left_paren? && !@method_paren_pending &&
                         call_parenthesis_target?(@last_kind, @last_value)
        closer = kind.left_paren? ? LexTokenKind::RightParen : kind.left_bracket? ? LexTokenKind::RightBracket : LexTokenKind::RightBrace
        @frames << EmptyTypedArrayLexicalFrame.new(closer, call_arguments)
        @method_paren_pending = false if kind.left_paren?
      elsif kind.right_paren? || kind.right_bracket? || kind.right_brace?
        if @frames.size <= 1 || @frames.last.closer != kind
          @trusted = false
        else
          @frames.pop
        end
      end

      @last_kind = kind
      @last_value = value
      @gap_horizontal = false
    end

    def balanced_scope? : Bool
      @trusted && @frames.size == 1
    end

    private def call_parenthesis_target?(kind : LexTokenKind?, value : String?) : Bool
      return false unless kind
      return true if kind.identifier? || kind.constant? || kind.integer_literal? || kind.instance_variable? || kind.class_variable? ||
                     kind.string_literal? || kind.char_literal? || kind.right_paren? || kind.right_bracket? || kind.right_brace?
      kind.keyword? && value.try(&.in?("false", "nil", "self", "super", "true")) == true
    end
  end

  # Delimiters found inside an interpolated string remain provisional until
  # every enclosing interpolation and string frame has closed. A nested
  # string contributes to its parent scope, never directly to the root index.
  private class TypedLiteralStringScope
    getter parent_roles : EmptyTypedArrayLexicalRoles
    getter open_brackets : Set(Int64)
    getter open_braces : Set(Int64)
    property interpolation_active : Bool

    def initialize(@parent_roles : EmptyTypedArrayLexicalRoles)
      @open_brackets = Set(Int64).new
      @open_braces = Set(Int64).new
      @interpolation_active = false
    end

    def add_open_bracket(offset : Int64) : Nil
      @open_brackets << offset
    end

    def add_open_brace(offset : Int64) : Nil
      @open_braces << offset
    end

    def merge_into(target : TypedLiteralStringScope) : Nil
      @open_brackets.each { |offset| target.add_open_bracket(offset) }
      @open_braces.each { |offset| target.add_open_brace(offset) }
    end
  end

  # This index uses the shared scanner to authenticate opening brackets in
  # already admitted source. Opaque constructs and scanner events outside
  # this lexical slice stop the walk instead of exposing their contents.
  private class TypedLiteralSourceIndex
    @bytes : Bytes
    @open_brackets : Set(Int64)
    @open_braces : Set(Int64)
    @cursor : LexScanCursor?
    @ordinary_context : LexScanContext
    @type_syntax_context : LexScanContext
    @lexical_roles : EmptyTypedArrayLexicalRoles
    @string_scopes : Array(TypedLiteralStringScope)
    @stopped : Bool

    def initialize(@revision : SourceRevision)
      @bytes = @revision.bytes
      @open_brackets = Set(Int64).new
      @open_braces = Set(Int64).new
      @lexical_roles = EmptyTypedArrayLexicalRoles.new
      @string_scopes = [] of TypedLiteralStringScope
      @stopped = !@revision.valid_utf8?
      @cursor = LexScanCursor.new(@revision) unless @stopped

      # These contexts recognize lexical provenance only; parser grammar and
      # the array shape/owner checks still control admission.
      ordinary_context = LexScanContext.new(LexScanDecision::EmptyTypedHash)
      ordinary_context = ordinary_context.with_ternary_delimiters
      ordinary_context = ordinary_context.with_brace_call_block_tokens
      ordinary_context = ordinary_context.with_floor_division_tokens
      ordinary_context = ordinary_context.with_exclusive_index_range_delimiter_tokens
      ordinary_context = ordinary_context.with_symbol_literals
      @ordinary_context = ordinary_context
      @type_syntax_context = ordinary_context.with_base_decision(LexScanDecision::TypeSyntax)
    end

    def authored_open_bracket?(offset : Int64) : Bool
      return false if offset < 0 || offset >= @revision.byte_size
      index_through(offset) unless @stopped
      @open_brackets.includes?(offset)
    end

    def authored_open_brace?(offset : Int64) : Bool
      return false if offset < 0 || offset >= @revision.byte_size
      index_through(offset) unless @stopped
      @open_braces.includes?(offset)
    end

    private def index_through(offset : Int64) : Nil
      return if @stopped

      cursor = @cursor
      return unless cursor

      loop do
        checkpoint = cursor.checkpoint
        position = checkpoint.position
        return if @string_scopes.empty? && position.to_i64 > offset
        if position.to_i64 >= @revision.byte_size
          stop_and_discard_provisional
          return
        end

        if code_scope?(checkpoint.string_frames) && opaque_prefix_boundary_at?(position)
          stop_and_discard_provisional
          return
        end

        context = scan_context_at(position)
        candidate = cursor.peek(context)
        unless candidate
          stop_and_discard_provisional
          return
        end

        unless candidate.event_kind.in?(LexScanCandidateKind::Token, LexScanCandidateKind::Trivia,
                 LexScanCandidateKind::StringOpen, LexScanCandidateKind::StringText,
                 LexScanCandidateKind::InterpolationOpen, LexScanCandidateKind::InterpolationClose,
                 LexScanCandidateKind::StringClose)
          stop_and_discard_provisional
          return
        end

        committed = cursor.consume(context)
        unless committed && committed.start_byte == position && committed.finish_byte > position
          stop_and_discard_provisional
          return
        end
        unless observe_committed_candidate(committed, checkpoint.string_frames)
          stop_and_discard_provisional
          return
        end

        return if @string_scopes.empty? && committed.finish_byte.to_i64 > offset
      end
    end

    private def observe_committed_candidate(candidate : LexScanCandidate, frames : LexStringFrameStack) : Bool
      case candidate.event_kind
      when .token?
        kind = candidate.token_kind
        return false unless kind
        if kind.left_bracket?
          record_open_bracket(candidate.start_byte.to_i64)
        elsif kind.left_brace?
          record_open_brace(candidate.start_byte.to_i64)
        end
        @lexical_roles.consume(candidate)
      when .trivia?
        @lexical_roles.consume(candidate)
      when .string_open?
        return false unless code_scope?(frames)
        if parent = @string_scopes.last?
          return false unless parent.interpolation_active
        end
        @string_scopes << TypedLiteralStringScope.new(@lexical_roles)
      when .string_text?
        return false unless string_text_scope?(frames)
      when .interpolation_open?
        return false unless string_text_scope?(frames)
        scope = @string_scopes.last?
        return false unless scope && !scope.interpolation_active
        scope.interpolation_active = true
        @lexical_roles = EmptyTypedArrayLexicalRoles.new
      when .interpolation_close?
        return false unless interpolation_code_scope?(frames)
        scope = @string_scopes.last?
        return false unless scope && scope.interpolation_active && @lexical_roles.balanced_scope?
        scope.interpolation_active = false
        @lexical_roles = scope.parent_roles
      when .string_close?
        return false unless string_text_scope?(frames)
        scope = @string_scopes.last?
        return false unless scope && !scope.interpolation_active
        @string_scopes.pop
        if parent = @string_scopes.last?
          return false unless parent.interpolation_active
          scope.merge_into(parent)
        else
          scope.open_brackets.each { |offset| @open_brackets << offset }
          scope.open_braces.each { |offset| @open_braces << offset }
        end
        @lexical_roles = scope.parent_roles
        @lexical_roles.consume(LexScanCandidate.token(LexTokenKind::StringLiteral, "", candidate.start_byte, candidate.finish_byte))
      else
        return false
      end
      true
    end

    private def record_open_bracket(offset : Int64) : Nil
      if scope = @string_scopes.last?
        scope.add_open_bracket(offset)
      else
        @open_brackets << offset
      end
    end

    private def record_open_brace(offset : Int64) : Nil
      if scope = @string_scopes.last?
        scope.add_open_brace(offset)
      else
        @open_braces << offset
      end
    end

    private def stop_and_discard_provisional : Nil
      @string_scopes.clear
      @stopped = true
    end

    private def code_scope?(frames : LexStringFrameStack) : Bool
      frame = frames.top?
      frame.nil? || frame.not_nil!.mode.interpolation_code?
    end

    private def string_text_scope?(frames : LexStringFrameStack) : Bool
      frame = frames.top?
      !frame.nil? && frame.not_nil!.mode.string_text?
    end

    private def interpolation_code_scope?(frames : LexStringFrameStack) : Bool
      frame = frames.top?
      !frame.nil? && frame.not_nil!.mode.interpolation_code?
    end

    private def scan_context_at(position : Int32) : LexScanContext
      byte = @bytes[position]
      if byte == 0x7c_u8 && !pipe_is_compound_at?(position)
        @type_syntax_context
      else
        @ordinary_context
      end
    end

    private def pipe_is_compound_at?(position : Int32) : Bool
      next_position = position + 1
      next_position < @bytes.size && @bytes[next_position].in?(0x7c_u8, 0x3d_u8)
    end

    private def opaque_prefix_boundary_at?(position : Int32) : Bool
      return false if position < 0 || position >= @bytes.size

      byte = @bytes[position]
      return true if byte == 0x00_u8
      return true if location_directive_at?(position)

      if byte == 0x7b_u8 && position + 1 < @bytes.size && @bytes[position + 1].in?(0x7b_u8, 0x25_u8)
        return true
      end

      # The scanner's bounded symbol alphabet does not include :[] or :{};
      # admit their delimiters only when the preceding colon is a named key.
      if byte == 0x3a_u8 && position + 1 < @bytes.size && @bytes[position + 1].in?(0x5b_u8, 0x7b_u8)
        return !@lexical_roles.source_colon_allowed?
      end

      return true if byte.in?(0x25_u8, 0x5c_u8, 0x60_u8)
      return false unless byte == 0x3c_u8 && position + 1 < @bytes.size && @bytes[position + 1] == 0x3c_u8
      shift_operand = position + 2
      shift_operand >= @bytes.size || !@bytes[shift_operand].in?(0x20_u8, 0x09_u8)
    end

    private def location_directive_at?(position : Int32) : Bool
      return false unless @bytes[position] == 0x23_u8 && position + 5 < @bytes.size
      @bytes[position + 1] == 0x3c_u8 && @bytes[position + 2] == 0x6c_u8 &&
        @bytes[position + 3] == 0x6f_u8 && @bytes[position + 4] == 0x63_u8 &&
        @bytes[position + 5] == 0x3a_u8
    end
  end
end
