require "set"

module AdamasV2
  # Reconciles byte-only call facts with the immutable arena. NamedArgument
  # membership is granted only after both source-to-tree and tree-to-source
  # coverage, parent slots, ordering, and exact spans agree.
  private class NamedCallArgumentsOwnerValidator
    ERROR = "NamedArgument must match one source-authenticated parenthesized method-call argument"

    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @source_index : NamedCallArgumentsSourceIndex
    @layout : SyntaxSourceLayout
    @call_block_owner_validator : NamedCallArgumentsCallBlockOwnerValidator
    @calls_by_span : Hash(Tuple(Int64, Int64), Array(SyntaxNode))
    @arguments_by_key : Hash(Int64, Array(SyntaxNode))

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @source_index : NamedCallArgumentsSourceIndex,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @call_block_owner_validator = NamedCallArgumentsCallBlockOwnerValidator.new(@nodes, @source_index, @layout, @revision)
      @calls_by_span = Hash(Tuple(Int64, Int64), Array(SyntaxNode)).new do |nodes, span|
        nodes[span] = [] of SyntaxNode
      end
      @arguments_by_key = Hash(Int64, Array(SyntaxNode)).new do |nodes, start_byte|
        nodes[start_byte] = [] of SyntaxNode
      end
      @nodes.each do |node|
        if node.kind.call?
          @calls_by_span[{node.span.start_byte, node.span.end_byte}] << node
        elsif node.kind.named_argument?
          key = node.name_span || raise ArgumentError.new(ERROR)
          @arguments_by_key[key.start_byte] << node
        end
      end
    end

    def validate_ownership!(parent_index : Array(Int32)) : Set(NodeRef)
      raise ArgumentError.new("NamedArgument parent map must match the syntax arena") unless parent_index.size == @nodes.size
      raise ArgumentError.new("named-call source index is incomplete") unless @source_index.complete?
      @root.validate_for!(@root.owner, @nodes.size.to_i64)

      occurrences_by_call = Hash(Tuple(Int64, Int64), Array(NamedCallArgumentsOccurrenceFact)).new do |facts, span|
        facts[span] = [] of NamedCallArgumentsOccurrenceFact
      end
      @source_index.occurrences.each do |occurrence|
        key = {occurrence.call_span.start_byte, occurrence.call_span.end_byte}
        occurrences_by_call[key] << occurrence
      end

      @source_index.calls.each do |call_fact|
        occurrences = occurrences_by_call[{call_fact.call_span.start_byte, call_fact.call_span.end_byte}]?
        next unless occurrences && !occurrences.empty?

        validate_source_argument_order!(call_fact, occurrences)
      end

      sealed = Set(NodeRef).new
      covered_keys = Set(Int64).new
      @source_index.occurrences.each do |occurrence|
        key_start = occurrence.name_span.start_byte
        candidates = @arguments_by_key[key_start]?
        unless candidates && candidates.size == 1 && !covered_keys.includes?(key_start)
          raise ArgumentError.new(ERROR)
        end
        argument = candidates.first
        validate_occurrence!(occurrence, argument, parent_index)
        covered_keys << key_start
        sealed << argument.ref
      end

      # Reverse coverage prevents a forged, moved, retagged, or nested-key
      # wrapper from acquiring membership merely because its local shape fits.
      @nodes.each do |node|
        next unless node.kind.named_argument?
        key = node.name_span || raise ArgumentError.new(ERROR)
        candidates = @source_index.occurrence_at(key.start_byte)
        unless candidates && covered_keys.includes?(key.start_byte) && sealed.includes?(node.ref)
          raise ArgumentError.new(ERROR)
        end
      end

      sealed
    end

    private def validate_source_argument_order!(
      call_fact : NamedCallArgumentsCallFact,
      occurrences : Array(NamedCallArgumentsOccurrenceFact),
    ) : Nil
      unless call_fact.call_form.in?(CallForm::ParenthesizedDirect, CallForm::ReceiverParenthesized) &&
             occurrences.size <= call_fact.argument_count && call_fact.argument_count > 0
        raise ArgumentError.new(ERROR)
      end

      names = Set(String).new
      order = occurrences.sort_by(&.argument_index)
      first_named = order.first? || raise ArgumentError.new(ERROR)
      order.each_with_index do |occurrence, index|
        if names.includes?(occurrence.name) || occurrence.order_index != index ||
           occurrence.argument_index != first_named.argument_index + index
          raise ArgumentError.new(ERROR)
        end
        names << occurrence.name
        unless occurrence.call_form == call_fact.call_form &&
               occurrence.argument_index >= 0 && occurrence.argument_index < call_fact.argument_count &&
               occurrence.call_child_index == occurrence.argument_index + (call_fact.receiver_span.nil? ? 0 : 1)
          raise ArgumentError.new(ERROR)
        end
      end

      # This parser slice admits only a contiguous named suffix. If source
      # resumes with a positional argument after a key, the tree must not be
      # able to manufacture ownership by omitting that unsupported source fact.
      last_named = order.last
      unless last_named && last_named.argument_index == call_fact.argument_count - 1
        raise ArgumentError.new(ERROR)
      end
    end

    private def validate_occurrence!(
      occurrence : NamedCallArgumentsOccurrenceFact,
      argument : SyntaxNode,
      parent_index : Array(Int32),
    ) : Nil
      call_span = occurrence.call_span
      call_fact = @source_index.call_at(call_span.start_byte, call_span.end_byte)
      unless call_fact && call_fact.call_form == occurrence.call_form &&
             call_fact.call_form.in?(CallForm::ParenthesizedDirect, CallForm::ReceiverParenthesized)
        raise ArgumentError.new(ERROR)
      end

      key_span = occurrence.name_span
      colon_span = occurrence.colon_span
      value_span = occurrence.value_span
      argument_span = occurrence.argument_span
      key_span.validate_for!(@revision)
      colon_span.validate_for!(@revision)
      value_span.validate_for!(@revision)
      argument_span.validate_for!(@revision)
      call_span.validate_for!(@revision)
      unless key_span.start_byte == argument_span.start_byte &&
             key_span.end_byte <= colon_span.start_byte && colon_span.end_byte == colon_span.start_byte + 1 &&
             @revision.byte_at(colon_span.start_byte) == ':'.ord.to_u8 &&
             colon_span.end_byte <= value_span.start_byte &&
             argument_span.end_byte == value_span.end_byte &&
             argument.name == occurrence.name && argument.name_span.try(&.start_byte) == key_span.start_byte &&
             argument.name_span.try(&.end_byte) == key_span.end_byte &&
             same_span?(argument.span, argument_span) && argument.children.size == 1
        raise ArgumentError.new(ERROR)
      end

      value = resolve(argument.children.first)
      unless same_span?(value.span, value_span)
        raise ArgumentError.new(ERROR)
      end
      validate_named_value_variables!(value)

      argument_index = argument.ref.index.to_i32
      parent = parent_index[argument_index]?
      unless parent && parent >= 0
        raise ArgumentError.new(ERROR)
      end
      call = @nodes[parent]?
      call_candidates = @calls_by_span[{call_span.start_byte, call_span.end_byte}]?
      unless call && call.kind.call? && call.span.start_byte == call_span.start_byte &&
             call.span.end_byte == call_span.end_byte && call.call_form == call_fact.call_form &&
             call.name_span && same_span?(call.name_span.not_nil!, call_fact.name_span) &&
             call.name == source_text(call_fact.name_span) && call_candidates &&
             call_candidates.size == 1 && call_candidates.first.ref == call.ref
        raise ArgumentError.new(ERROR)
      end

      receiver_offset = if call_fact.call_form.receiver_parenthesized?
                          receiver_span = call_fact.receiver_span || raise ArgumentError.new(ERROR)
                          receiver = call.children.first?.try { |ref| resolve(ref) }
                          unless receiver && same_span?(receiver.span, receiver_span)
                            raise ArgumentError.new(ERROR)
                          end
                          1
                        else
                          raise ArgumentError.new(ERROR) unless call_fact.receiver_span.nil?
                          0
                        end
      expected_children = call_fact.argument_count + receiver_offset
      unless call.children.size == expected_children &&
             occurrence.call_child_index == occurrence.argument_index + receiver_offset &&
             call.children[occurrence.call_child_index]? == argument.ref &&
             parent_index[argument_index] == call.ref.index.to_i32
        raise ArgumentError.new(ERROR)
      end

      if @call_block_owner_validator.requires_attached_route?(call, occurrence, parent_index)
        @call_block_owner_validator.validate_attached_occurrence!(call, occurrence, parent_index)
      else
        validate_method_body_ancestry!(call, parent_index)
      end

      unless call_fact.opening_paren_span.start_byte < call_fact.closing_paren_span.start_byte &&
             @revision.byte_at(call_fact.opening_paren_span.start_byte) == '('.ord.to_u8 &&
             @revision.byte_at(call_fact.closing_paren_span.start_byte) == ')'.ord.to_u8 &&
             call_fact.parentheses_span.start_byte == call_fact.opening_paren_span.start_byte &&
             call_fact.parentheses_span.end_byte == call_fact.closing_paren_span.end_byte &&
             call_fact.call_span.end_byte == call_fact.closing_paren_span.end_byte
        raise ArgumentError.new(ERROR)
      end
      trailing_after = occurrence.argument_index == call_fact.argument_count - 1 && call_fact.trailing_comma
      raise ArgumentError.new(ERROR) unless occurrence.trailing_comma_after == trailing_after
    end

    # Source discovery alone does not grant ownership. The actual parent map
    # must carry this call through expression-only wrappers to a receiver-free
    # nominal method body. This rejects detached/rooted subtrees, block-owned
    # calls, and the separate top-level path-receiver parser corridor.
    private def validate_method_body_ancestry!(call : SyntaxNode, parent_index : Array(Int32)) : Nil
      if call.call_form.try(&.receiver_parenthesized?) == true
        receiver = call.children.first?.try { |ref| resolve(ref) }
        raise ArgumentError.new(ERROR) if receiver && receiver.kind.path?
      end

      owner_validator = ReceiverFreeNominalMethodOwnerValidator.new(
        @nodes,
        @layout
      )
      current_index = call.ref.index.to_i32

      loop do
        parent_index_value = parent_index[current_index]?
        raise ArgumentError.new(ERROR) unless parent_index_value && parent_index_value >= 0

        parent = @nodes[parent_index_value]? || raise ArgumentError.new(ERROR)
        child = @nodes[current_index]? || raise ArgumentError.new(ERROR)
        if parent.kind.method_body?
          method_index = parent_index[parent_index_value]?
          unless method_index && owner_validator.valid?(method_index, parent_index, allow_visibility_wrapper: true)
            raise ArgumentError.new(ERROR)
          end
          return
        end

        unless admitted_expression_ancestor?(parent, child)
          raise ArgumentError.new(ERROR)
        end
        current_index = parent_index_value
      end
    end

    private def admitted_expression_ancestor?(parent : SyntaxNode, child : SyntaxNode) : Bool
      return false if parent.kind.in?(SyntaxNodeKind::Block, SyntaxNodeKind::CallWithBlock, SyntaxNodeKind::Path,
                        SyntaxNodeKind::MethodDef, SyntaxNodeKind::MethodBody, SyntaxNodeKind::NominalBody,
                        SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef, SyntaxNodeKind::ProcLiteralBody)

      if parent.kind.call? && parent.call_form.try(&.receiver_parenthesized?) == true
        # TopLevelPathReceiverCallParser has a distinct admission boundary;
        # named ownership does not flow through that call shape.
        first_child = parent.children.first?.try { |ref| resolve(ref) }
        return false if first_child && first_child.kind.path?
      end

      return false unless parent.children.includes?(child.ref)
      parent.kind.in?(
        SyntaxNodeKind::Expressions,
        SyntaxNodeKind::ExpressionsParen,
        SyntaxNodeKind::NumberLiteral,
        SyntaxNodeKind::Var,
        SyntaxNodeKind::Call,
        SyntaxNodeKind::Assign,
        SyntaxNodeKind::OpAssign,
        SyntaxNodeKind::ClassVariable,
        SyntaxNodeKind::BoolLiteral,
        SyntaxNodeKind::If,
        SyntaxNodeKind::While,
        SyntaxNodeKind::StringLiteral,
        SyntaxNodeKind::Require,
        SyntaxNodeKind::InstanceVariable,
        SyntaxNodeKind::ReadInstanceVar,
        SyntaxNodeKind::Unless,
        SyntaxNodeKind::Or,
        SyntaxNodeKind::Return,
        SyntaxNodeKind::And,
        SyntaxNodeKind::Ternary,
        SyntaxNodeKind::NilLiteral,
        SyntaxNodeKind::NilPredicate,
        SyntaxNodeKind::NilableCast,
        SyntaxNodeKind::Not,
        SyntaxNodeKind::HashLiteral,
        SyntaxNodeKind::ArrayLiteral,
        SyntaxNodeKind::TupleLiteral,
        SyntaxNodeKind::IsAPredicate,
        SyntaxNodeKind::CharLiteral,
        SyntaxNodeKind::Break,
        SyntaxNodeKind::Next,
        SyntaxNodeKind::Case,
        SyntaxNodeKind::WhenArm,
        SyntaxNodeKind::WhenHeader,
        SyntaxNodeKind::WhenBody,
        SyntaxNodeKind::ElseArm,
        SyntaxNodeKind::NamedArgument,
      )
    end

    private def source_text(span : SourceSpan) : String
      String.new(@revision.bytes[span.start_byte.to_i32...span.end_byte.to_i32])
    end

    # A named value's tree may contain Vars below calls, operators, or other
    # expression wrappers. Authenticate each such spelling against its own
    # source span so a forged descendant cannot ride on the value root's span.
    private def validate_named_value_variables!(value : SyntaxNode) : Nil
      pending = [] of NodeRef
      pending << value.ref
      until pending.empty?
        node = resolve(pending.pop)
        if node.kind.var?
          name = node.name || raise ArgumentError.new(ERROR)
          unless @layout.valid_identifier_spelling?(name) && @layout.span_matches?(node.span, name)
            raise ArgumentError.new(ERROR)
          end
        end
        node.children.each { |child| pending << child }
      end
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end

    private def resolve(ref : NodeRef) : SyntaxNode
      ref.validate_for!(@root.owner, @nodes.size.to_i64)
      @nodes[ref.index.to_i32]
    end
  end
end
