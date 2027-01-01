module AdamasV2
  # One source-owned authority for CallWithBlock and Block spans. It shares a
  # single complete lexical inventory across expression and owner validation;
  # literal/comment text cannot authenticate block delimiters or parameters.
  private class CallBlockSourceShapeValidator
    @revision : SourceRevision
    @layout : SyntaxSourceLayout
    @nodes : Array(SyntaxNode)
    @lexical_facts : RevisionLexicalFacts?
    @block_parameter_validator : BlockParameterMetadataValidator?
    @block_validity_cache : Array(UInt8)

    def initialize(@revision : SourceRevision, @layout : SyntaxSourceLayout, @nodes : Array(SyntaxNode))
      @lexical_facts = nil
      @block_parameter_validator = nil
      @block_validity_cache = Array(UInt8).new(@nodes.size, 0_u8)
    end

    def valid_wrapper?(wrapper : SyntaxNode, call : SyntaxNode, block : SyntaxNode) : Bool
      call_consumed_end = expression_consumed_end(call)
      return false unless call_consumed_end && call.span.end_byte <= call_consumed_end &&
                          call_consumed_end <= block.span.start_byte

      return false unless wrapper.kind.call_with_block? && wrapper.children.size == 2 &&
                          wrapper.children[0] == call.ref && wrapper.children[1] == block.ref &&
                          wrapper.name.nil? && wrapper.value.nil? && wrapper.integer_literal.nil? &&
                          wrapper.call_form.nil? && wrapper.name_span.nil? && !wrapper.path_is_absolute &&
                          !wrapper.is_struct && !wrapper.is_abstract && wrapper.visibility.nil? &&
                          wrapper.end_span.nil? && wrapper.header_span.nil? &&
                          call.kind.call? && valid_call_form_for_block?(call, block) && valid_block?(block) &&
                          wrapper.span.start_byte == call.span.start_byte && wrapper.span.end_byte == block.span.end_byte &&
                          call_consumed_end <= block.span.start_byte

      # Both block openers attach on the call's line in the admitted grammar.
      # Transfer expressions can consume a closer omitted from their raw node span;
      # only horizontal trivia after that authenticated cursor can attach the block.
      @layout.skip_horizontal_only(call_consumed_end, block.span.start_byte) == block.span.start_byte
    end

    def valid_block?(block : SyntaxNode) : Bool
      index = block.ref.index.to_i32
      return false unless index >= 0 && index < @nodes.size && @nodes[index].ref == block.ref

      cached = @block_validity_cache[index]
      return cached == 1_u8 unless cached == 0_u8

      valid = valid_block_uncached?(block)
      @block_validity_cache[index] = valid ? 1_u8 : 2_u8
      valid
    end

    private def valid_block_uncached?(block : SyntaxNode) : Bool
      return false unless block.kind.block? && block.name.nil? && block.value.nil? && block.integer_literal.nil? &&
                          block.call_form.nil? && block.name_span.nil? && !block.path_is_absolute &&
                          !block.is_struct && !block.is_abstract && block.visibility.nil?

      brace = brace_block?(block)
      ending = block.end_span
      return false unless ending && (brace ? code_token_matches?(ending, "}") : code_token_matches?(ending, "end"))
      opening_end = block.span.start_byte + (brace ? 1 : 2)
      children_fit = block.children.all? do |ref|
        child = node_for(ref)
        consumed_end = expression_consumed_end(child)
        consumed_end && child.span.end_byte <= consumed_end && consumed_end <= ending.start_byte
      end
      return false unless code_token_matches?(block.span.start_byte, opening_end, brace ? "{" : "do") &&
                          block.span.end_byte == ending.end_byte && ending.start_byte >= opening_end &&
                          children_fit &&
                          block_parameter_validator.valid_for?(block.span, block.block_parameters, block.header_span)

      body_start = block.header_span.try(&.end_byte) || opening_end
      valid_body_sequence?(block.children.map { |ref| node_for(ref) }, body_start, ending.start_byte)
    end

    def valid_block_parameters?(
      block_span : SourceSpan,
      parameters : Array(BlockParameterMetadata),
      header : SourceSpan?,
    ) : Bool
      block_parameter_validator.valid_for?(block_span, parameters, header)
    end

    # Shared source geometry for comma-separated command arguments, including
    # the admitted named-argument suffix and an optional final block marker.
    def valid_implicit_arguments_layout?(
      span : SourceSpan,
      name_span : SourceSpan?,
      arguments : Array(SyntaxNode),
    ) : Bool
      name = name_span
      !!(name && span.start_byte == name.start_byte &&
        valid_command_argument_tail?(span.end_byte, name.end_byte, arguments))
    end

    def valid_receiver_command_arguments_layout?(
      span : SourceSpan,
      receiver_span : SourceSpan,
      name_span : SourceSpan?,
      arguments : Array(SyntaxNode),
    ) : Bool
      name = name_span
      !!(name && span.start_byte == receiver_span.start_byte &&
        receiver_span.end_byte <= name.start_byte && name.start_byte < name.end_byte &&
        valid_command_argument_tail?(span.end_byte, name.end_byte, arguments))
    end

    private def valid_command_argument_tail?(
      span_end_byte : Int64,
      head_end_byte : Int64,
      arguments : Array(SyntaxNode),
    ) : Bool
      return false if arguments.empty? || span_end_byte != arguments.last.span.end_byte

      shorthand = arguments.last.kind.shorthand_block?
      explicit_block_argument = arguments.last.kind.block_argument?
      return false if shorthand && explicit_block_argument
      prefix_count = shorthand || explicit_block_argument ? arguments.size - 1 : arguments.size
      prefix = arguments[0, prefix_count]
      return false unless prefix.all? do |argument|
                            argument.span.start_byte < argument.span.end_byte &&
                            !argument.kind.in?(SyntaxNodeKind::ShorthandBlock, SyntaxNodeKind::Block) &&
                            valid_deferred_do_boundary?(argument, true)
                          end
      if first_argument = prefix.first?
        return false unless valid_command_regex_argument_prefix?(first_argument)
      end

      named_suffix = false
      prefix.each do |argument|
        if argument.kind.named_argument?
          named_suffix = true
        elsif named_suffix
          return false
        end
      end

      if shorthand
        block = arguments.last
        return false unless block.span.start_byte < block.span.end_byte && valid_deferred_do_boundary?(block, false)
      elsif explicit_block_argument
        block_argument = arguments.last
        return false unless block_argument.span.start_byte < block_argument.span.end_byte &&
                            valid_deferred_do_boundary?(block_argument, false)
      end

      first = (prefix.first? || arguments.last).span
      return false unless first.start_byte > head_end_byte &&
                          @layout.skip_horizontal_only(head_end_byte, first.start_byte) == first.start_byte

      return true if prefix.empty?

      prefix.each_with_index do |argument, index|
        consumed_end = expression_consumed_end(argument)
        return false unless consumed_end && consumed_end >= argument.span.end_byte
        next_node = index + 1 < prefix.size ? prefix[index + 1] : (shorthand || explicit_block_argument ? arguments.last : nil)
        next unless next_node

        next_start = next_node.span.start_byte
        comma = @layout.skip_horizontal_only(consumed_end, next_start)
        return false unless comma && comma < next_start && source_code_token_matches?(comma, comma + 1, ",") &&
                            @layout.skip_complete_syntax_trivia(comma + 1, next_start) == next_start
      end
      true
    end

    private def valid_command_regex_argument_prefix?(argument : SyntaxNode) : Bool
      return true unless argument.kind.regex_literal?

      start_byte = argument.span.start_byte
      return false if start_byte < 0 || start_byte + 1 >= @revision.byte_size
      return true unless @revision.byte_at(start_byte) == 0x2f_u8

      byte = @revision.byte_at(start_byte + 1)
      !byte.in?(0x2f_u8, 0x3d_u8, 0x09_u8, 0x0a_u8, 0x0b_u8, 0x0c_u8, 0x0d_u8, 0x20_u8)
    end

    # Inside the arguments of a command call a `do` block belongs to the
    # innermost command call without a receiver: `f g 1 do … end` gives it to
    # `g`. Calls with a receiver, with parentheses or without arguments leave
    # the block to the call around them. In `f &.y do … end` it belongs to `.y`.
    private def valid_deferred_do_boundary?(node : SyntaxNode, deferred : Bool) : Bool
      if node.kind.call_with_block?
        return false unless node.children.size == 2
        call = node_for(node.children[0])
        block = node_for(node.children[1])
        return false if deferred && do_end_block?(block) && !call.call_form.try(&.implicit_arguments?)
        return valid_deferred_do_boundary?(call, deferred) && valid_deferred_do_boundary?(block, false)
      end

      if node.kind.in?(SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::InterpolatedString,
           SyntaxNodeKind::StringInterpolationExpression, SyntaxNodeKind::ShorthandBlock, SyntaxNodeKind::Block,
           SyntaxNodeKind::Yield)
        return node.children.all? { |ref| valid_deferred_do_boundary?(node_for(ref), false) }
      end

      if node.kind.call?
        return valid_call_do_boundary?(node, deferred)
      end

      node.children.all? { |ref| valid_deferred_do_boundary?(node_for(ref), deferred) }
    end

    private def valid_call_do_boundary?(call : SyntaxNode, deferred : Bool) : Bool
      form = call.call_form
      return false unless form

      case form
      when CallForm::ParenthesizedDirect, CallForm::ParenthesizedDirectShorthand
        call.children.all? { |ref| valid_deferred_do_boundary?(node_for(ref), false) }
      when CallForm::ReceiverParenthesized, CallForm::ReceiverParenthesizedShorthand,
           CallForm::ReceiverParenthesizedShorthandWithArguments
        call.children.each_with_index.all? do |ref, index|
          valid_deferred_do_boundary?(node_for(ref), index == 0 ? deferred : false)
        end
      when CallForm::ReceiverCommandArguments
        call.children.all? { |ref| valid_deferred_do_boundary?(node_for(ref), deferred) }
      when CallForm::IndexRead, CallForm::IndexReadSafe
        call.children.each_with_index.all? do |ref, index|
          valid_deferred_do_boundary?(node_for(ref), index == 0 ? deferred : false)
        end
      when CallForm::IndexWrite
        call.children.each_with_index.all? do |ref, index|
          boundary = index == 1 ? false : deferred
          valid_deferred_do_boundary?(node_for(ref), boundary)
        end
      else
        call.children.all? { |ref| valid_deferred_do_boundary?(node_for(ref), deferred) }
      end
    end

    def source_code_token_matches?(start_byte : Int64, end_byte : Int64, expected : String) : Bool
      return false unless end_byte - start_byte == expected.bytesize.to_i64
      lexical_facts.code_token_at(start_byte, end_byte).try(&.text) == expected
    end

    def brace_block?(block : SyntaxNode) : Bool
      block.kind.block? && code_token_at(block.span.start_byte, block.span.start_byte + 1, "{")
    end

    def do_end_block?(block : SyntaxNode) : Bool
      block.kind.block? && code_token_at(block.span.start_byte, block.span.start_byte + 2, "do") &&
        block.end_span.try { |ending| code_token_matches?(ending, "end") } == true
    end

    def valid_call_form_for_block?(call : SyntaxNode, block : SyntaxNode) : Bool
      form = call.call_form
      return false unless form
      return false if call.children.any? { |ref| node_for(ref).kind.block_argument? }
      return false if call.children.any? { |ref| node_for(ref).kind.shorthand_block? }

      if brace_block?(block)
        case form
        when CallForm::Receiver
          call.children.size == 1 && no_named_arguments?(call)
        when CallForm::ReceiverParenthesized
          !call.children.empty?
        when CallForm::ReceiverCommandArguments
          command_call_has_named_arguments?(call) && valid_receiver_command_call_layout?(call)
        when CallForm::Implicit
          call.children.empty?
        when CallForm::ImplicitArguments
          command_call_has_named_arguments?(call) &&
            valid_implicit_arguments_layout?(call.span, call.name_span, call.children.map { |ref| node_for(ref) })
        when CallForm::ParenthesizedDirect
          call.children.none? { |ref| node_for(ref).kind.in?(SyntaxNodeKind::ShorthandBlock, SyntaxNodeKind::Block) }
        else
          false
        end
      else
        case form
        when CallForm::Receiver
          call.children.size == 1
        when CallForm::ReceiverParenthesized
          !call.children.empty?
        when CallForm::Implicit
          call.children.empty?
        when CallForm::ImplicitArguments
          valid_implicit_arguments_layout?(call.span, call.name_span, call.children.map { |ref| node_for(ref) })
        when CallForm::ReceiverCommandArguments
          valid_receiver_command_call_layout?(call)
        when CallForm::ParenthesizedDirect
          valid_parenthesized_direct_layout?(call)
        else
          false
        end
      end
    end

    private def valid_receiver_command_call_layout?(call : SyntaxNode) : Bool
      roles = call.receiver_argument_children
      return false unless roles
      receiver_ref, argument_refs = roles
      receiver = receiver_ref.try { |ref| node_for(ref) }
      !!(receiver && !argument_refs.empty? &&
        valid_receiver_command_arguments_layout?(
          call.span,
          receiver.span,
          call.name_span,
          argument_refs.map { |ref| node_for(ref) }
        ))
    end

    private def command_call_has_named_arguments?(call : SyntaxNode) : Bool
      case call.call_form
      when CallForm::ImplicitArguments
        call.children.any? { |ref| node_for(ref).kind.named_argument? }
      when CallForm::ReceiverCommandArguments
        roles = call.receiver_argument_children
        !!(roles && roles[1].any? { |ref| node_for(ref).kind.named_argument? })
      else
        false
      end
    end

    private def valid_parenthesized_direct_layout?(call : SyntaxNode) : Bool
      name_span = call.name_span
      return false unless name_span &&
                          call.span.start_byte == name_span.start_byte &&
                          name_span.end_byte <= call.span.end_byte - 2

      arguments = call.children.map { |ref| node_for(ref) }
      return false unless arguments.none? { |argument| argument.kind.in?(SyntaxNodeKind::ShorthandBlock, SyntaxNodeKind::Block) }

      close_byte = call.span.end_byte - 1
      return false unless source_code_token_matches?(close_byte, call.span.end_byte, ")")

      opening = name_span.end_byte
      return false unless source_code_token_matches?(opening, opening + 1, "(")

      cursor = opening + 1
      if arguments.empty?
        return @layout.skip_complete_syntax_trivia(cursor, close_byte) == close_byte
      end

      arguments.each_with_index do |argument, index|
        next_cursor = @layout.skip_complete_syntax_trivia(cursor, argument.span.start_byte)
        return false unless next_cursor == argument.span.start_byte &&
                            argument.span.start_byte < argument.span.end_byte && argument.span.end_byte <= close_byte
        consumed_end = expression_consumed_end(argument)
        return false unless consumed_end && consumed_end >= argument.span.end_byte && consumed_end <= close_byte
        cursor = consumed_end
        next if index == arguments.size - 1

        comma = @layout.skip_horizontal_only(cursor, close_byte)
        return false unless comma && comma < close_byte && source_code_token_matches?(comma, comma + 1, ",")
        cursor = comma + 1
      end

      tail = @layout.skip_complete_syntax_trivia(cursor, close_byte)
      return true if tail == close_byte

      trailing_comma = @layout.skip_horizontal_only(cursor, close_byte)
      return false unless trailing_comma && trailing_comma < close_byte &&
                          source_code_token_matches?(trailing_comma, trailing_comma + 1, ",")

      @layout.skip_complete_syntax_trivia(trailing_comma + 1, close_byte) == close_byte
    end

    def valid_body_sequence?(children : Array(SyntaxNode), body_start : Int64, body_end : Int64) : Bool
      return false if body_start > body_end
      cursor = body_start
      children.each_with_index do |child, index|
        consumed_end = expression_consumed_end(child)
        return false unless consumed_end && child.span.start_byte >= cursor && child.span.start_byte < child.span.end_byte &&
                            child.span.end_byte <= consumed_end && consumed_end <= body_end
        gap_matches = if index == 0
                        @layout.skip_complete_control_separators(cursor, child.span.start_byte) == child.span.start_byte
                      else
                        @layout.complete_statement_separator_gap?(cursor, child.span.start_byte)
                      end
        return false unless gap_matches
        cursor = consumed_end
      end
      @layout.skip_complete_control_separators(cursor, body_end) == body_end
    end

    private def expression_consumed_end(node : SyntaxNode) : Int64?
      consumed_end = @layout.expression_consumed_end(node, @nodes)
      return nil unless consumed_end && node.span.end_byte <= consumed_end && consumed_end <= @revision.byte_size
      consumed_end
    end

    private def no_named_arguments?(call : SyntaxNode) : Bool
      call.children.none? { |ref| node_for(ref).kind.named_argument? }
    end

    private def code_token_matches?(span : SourceSpan, expected : String) : Bool
      code_token_at(span.start_byte, span.end_byte, expected)
    end

    private def code_token_matches?(start_byte : Int64, end_byte : Int64, expected : String) : Bool
      code_token_at(start_byte, end_byte, expected)
    end

    private def code_token_at(start_byte : Int64, end_byte : Int64, expected : String) : Bool
      return false unless end_byte - start_byte == expected.bytesize.to_i64
      lexical_facts.code_token_at(start_byte, end_byte).try(&.text) == expected
    end

    private def lexical_facts : RevisionLexicalFacts
      @lexical_facts ||= RevisionLexicalFacts.new(@revision, include_code_tokens: true, macro_nodes: @nodes)
    end

    private def block_parameter_validator : BlockParameterMetadataValidator
      @block_parameter_validator ||= BlockParameterMetadataValidator.new(@revision, @layout, lexical_facts)
    end

    private def node_for(ref : NodeRef) : SyntaxNode
      @nodes[ref.index.to_i32]
    end
  end
end
