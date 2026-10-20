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
    @begin_rescue_owner : BeginRescueOwnershipValidator?
    @calls_by_span : Hash(Tuple(Int64, Int64), Array(SyntaxNode))
    @arguments_by_key : Hash(Int64, Array(SyntaxNode))
    @type_arguments_by_key : Hash(Int64, Array(SyntaxNode))
    @proc_body_named_call_shape_cache : Hash(Int32, Bool)

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @source_index : NamedCallArgumentsSourceIndex,
      begin_rescue_owner : BeginRescueOwnershipValidator? = nil,
    )
      @begin_rescue_owner = begin_rescue_owner
      @layout = SyntaxSourceLayout.new(@revision)
      @call_block_owner_validator = NamedCallArgumentsCallBlockOwnerValidator.new(
        @nodes,
        @source_index,
        @layout,
        @revision,
        begin_rescue_owner
      )
      @calls_by_span = Hash(Tuple(Int64, Int64), Array(SyntaxNode)).new do |nodes, span|
        nodes[span] = [] of SyntaxNode
      end
      @arguments_by_key = Hash(Int64, Array(SyntaxNode)).new do |nodes, start_byte|
        nodes[start_byte] = [] of SyntaxNode
      end
      @type_arguments_by_key = Hash(Int64, Array(SyntaxNode)).new do |nodes, start_byte|
        nodes[start_byte] = [] of SyntaxNode
      end
      @proc_body_named_call_shape_cache = {} of Int32 => Bool
      @nodes.each do |node|
        if node.kind.call?
          @calls_by_span[{node.span.start_byte, node.span.end_byte}] << node
        elsif node.kind.named_argument?
          key = node.name_span || raise ArgumentError.new(ERROR)
          @arguments_by_key[key.start_byte] << node
        elsif node.kind.named_type_argument?
          key = node.name_span || raise ArgumentError.new(ERROR)
          @type_arguments_by_key[key.start_byte] << node
        end
      end
    end

    def validate_ownership!(parent_index : Array(Int32)) : Set(NodeRef)
      raise ArgumentError.new("NamedArgument parent map must match the syntax arena") unless parent_index.size == @nodes.size
      raise ArgumentError.new("named-call source index is incomplete") unless @source_index.complete?
      @root.validate_for!(@root.owner, @nodes.size.to_i64)
      parent_slot = build_parent_slots(parent_index)
      @proc_body_named_call_shape_cache = {} of Int32 => Bool
      if begin_rescue_owner = @begin_rescue_owner
        raise ArgumentError.new(ERROR) unless begin_rescue_owner.parent_routes_match?(parent_index, parent_slot)
      end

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
      covered_type_keys = Set(Int64).new
      @source_index.occurrences.each do |occurrence|
        key_start = occurrence.name_span.start_byte
        if type_argument_for_occurrence?(occurrence, parent_index)
          unless !covered_keys.includes?(key_start) && !covered_type_keys.includes?(key_start)
            raise ArgumentError.new(ERROR)
          end
          covered_type_keys << key_start
          next
        end

        candidates = @arguments_by_key[key_start]?
        unless candidates && candidates.size == 1 && !covered_keys.includes?(key_start)
          raise ArgumentError.new(ERROR)
        end
        argument = candidates.first
        validate_occurrence!(occurrence, argument, parent_index, parent_slot)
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

    # The byte-only named-call index also sees the `(` in nested named
    # GenericType syntax such as NamedTuple(path: String?). Treat that source
    # occurrence as type syntax only when the complete type wrapper, direct
    # GenericType argument edge, generic base path, and call-like source
    # geometry agree. This leaves real expression NamedArgument coverage and
    # its ordering checks unchanged.
    private def type_argument_for_occurrence?(
      occurrence : NamedCallArgumentsOccurrenceFact,
      parent_index : Array(Int32),
    ) : SyntaxNode?
      candidates = @type_arguments_by_key[occurrence.name_span.start_byte]?
      return nil unless candidates && candidates.size == 1

      wrapper = candidates.first
      wrapper_name_span = wrapper.name_span
      return nil unless wrapper.kind.named_type_argument? && wrapper.name == occurrence.name &&
                        wrapper_name_span && same_span?(wrapper_name_span, occurrence.name_span) &&
                        same_span?(wrapper.span, occurrence.argument_span) && wrapper.children.size == 1

      value = resolve(wrapper.children.first)
      return nil unless same_span?(value.span, occurrence.value_span)

      wrapper_index = wrapper.ref.index.to_i32
      generic_index = parent_index[wrapper_index]?
      return nil unless generic_index && generic_index >= 0
      generic = @nodes[generic_index]?
      return nil unless generic && generic.kind.generic_type? && generic.children.size > 1 &&
                        generic.children.includes?(wrapper.ref)
      slot = generic.children.index(wrapper.ref)
      return nil unless slot && slot > 0

      call_fact = @source_index.call_at(occurrence.call_span.start_byte, occurrence.call_span.end_byte)
      return nil unless call_fact && call_fact.call_form == CallForm::ParenthesizedDirect &&
                        occurrence.call_form == call_fact.call_form && call_fact.receiver_span.nil? &&
                        same_span?(occurrence.call_span, call_fact.call_span) &&
                        call_fact.call_span.end_byte == generic.span.end_byte

      base_ref = generic.children.first?
      return nil unless base_ref
      base = resolve(base_ref)
      return nil unless base.kind.path? && !base.path_is_absolute &&
                        base.span.start_byte == generic.span.start_byte &&
                        base.span.end_byte == call_fact.name_span.end_byte

      final_segment_ref = base.children.last?
      return nil unless final_segment_ref
      final_segment = resolve(final_segment_ref)
      return nil unless final_segment.kind.path_segment? &&
                        same_span?(final_segment.span, call_fact.name_span) &&
                        source_text(final_segment.span) == source_text(call_fact.name_span)

      # Unqualified and relative-qualified bases are authenticated by the
      # enclosing validated Path. The call scanner starts at the final path
      # segment for qualified names, so its span may begin after the Path.
      return nil unless base.span.start_byte <= call_fact.call_span.start_byte &&
                        call_fact.name_span.end_byte == base.span.end_byte

      wrapper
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
      parent_slot : Array(Int32),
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

      if @call_block_owner_validator.requires_attached_route?(call, occurrence, parent_index, parent_slot)
        @call_block_owner_validator.validate_attached_occurrence!(call, occurrence, parent_index, parent_slot)
      else
        validate_method_body_ancestry!(call, parent_index, parent_slot)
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

    private def build_parent_slots(parent_index : Array(Int32)) : Array(Int32)
      slots = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each_with_index do |ref, slot|
          child = ref.index.to_i32
          unless child >= 0 && child < @nodes.size && parent_index[child]? == parent && slots[child] == -1
            raise ArgumentError.new("#{ERROR}: parent slots must match the syntax arena")
          end
          slots[child] = slot.to_i32
        end
      end
      slots
    end

    # Source discovery alone does not grant ownership. The actual parent map
    # must carry this call through expression-only wrappers to an admitted
    # nominal method body, or one of the bounded assignment/Proc routes. This
    # rejects detached/rooted subtrees, block-owned calls, and top-level
    # path-receiver parser corridors.
    private def validate_method_body_ancestry!(
      call : SyntaxNode,
      parent_index : Array(Int32),
      parent_slot : Array(Int32),
    ) : Nil
      call_index = call.ref.index.to_i32
      if NominalAssignmentPathCallOwnerFact.authenticate(@nodes, @layout, call_index, parent_index)
        return
      end
      if ProcBodyNamedCallOwnerFact.authenticate(
           @nodes,
           @layout,
           call_index,
           parent_index,
           parent_slot,
           @proc_body_named_call_shape_cache
         )
        return
      end

      if call.call_form.try(&.receiver_parenthesized?) == true
        receiver = call.children.first?.try { |ref| resolve(ref) }
        raise ArgumentError.new(ERROR) if receiver && receiver.kind.path?
      end

      current_index = call.ref.index.to_i32

      loop do
        parent_index_value = parent_index[current_index]?
        raise ArgumentError.new(ERROR) unless parent_index_value && parent_index_value >= 0

        parent = @nodes[parent_index_value]? || raise ArgumentError.new(ERROR)
        child = @nodes[current_index]? || raise ArgumentError.new(ERROR)
        if parent.kind.method_body?
          method_index = parent_index[parent_index_value]?
          unless method_index && valid_named_call_method_owner?(method_index, parent_index)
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

    private def valid_named_call_method_owner?(method_index : Int32, parent_index : Array(Int32)) : Bool
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def?

      first_child = method.children.first?
      return false unless first_child
      first = @nodes[first_child.index.to_i32]?
      return false unless first

      if first.kind.method_self_receiver?
        method_parent = parent_index[method_index]?
        return false unless method_parent
        if method_parent >= 0 && @nodes[method_parent].kind.visibility_modifier?
          VisibilityReceiverMethodOwnershipValidator.new(@nodes, @layout)
            .validate!(method_index, method_parent, parent_index)
          return true
        end

        return false if authored_visibility_prefix_without_wrapper?(method, parent_index)
        !DirectSelfNominalMethodOwnerFact.authenticate(@nodes, @layout, method_index, parent_index).nil?
      elsif first.kind.method_signature?
        ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
          .valid?(method_index, parent_index, allow_visibility_wrapper: true)
      else
        false
      end
    end

    # A complete candidate may not gain direct-member ownership by dropping
    # a private/protected wrapper that is still authored in the source gap.
    private def authored_visibility_prefix_without_wrapper?(
      method : SyntaxNode,
      parent_index : Array(Int32),
    ) : Bool
      body_index = parent_index[method.ref.index.to_i32]?
      return false unless body_index && body_index >= 0
      body = @nodes[body_index]?
      return false unless body && body.kind.nominal_body?
      position = body.children.index(method.ref)
      return false unless position

      prefix_start = if position > 0
                       previous_ref = body.children[position - 1]
                       @nodes[previous_ref.index.to_i32].span.end_byte
                     else
                       owner_index = parent_index[body_index]?
                       return false unless owner_index && owner_index >= 0
                       owner = @nodes[owner_index]?
                       return false unless owner && owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
                                           owner.children.last? == body.ref
                       header_end = owner.children.size - 1
                       return false if header_end <= 0
                       header_children = owner.children[0...header_end]
                       header_ref = header_children.last?
                       return false unless header_ref
                       @nodes[header_ref.index.to_i32].span.end_byte
                     end

      candidate = @layout.skip_complete_control_separators(prefix_start, method.span.start_byte)
      return false unless candidate && candidate < method.span.start_byte

      {"private", "protected"}.any? do |keyword|
        @layout.keyword_matches_at?(candidate, keyword) &&
          @layout.skip_horizontal_only(candidate + keyword.bytesize, method.span.start_byte) == method.span.start_byte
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
        SyntaxNodeKind::Cast,
        SyntaxNodeKind::Not,
        SyntaxNodeKind::HashLiteral,
        SyntaxNodeKind::NonemptyHashLiteral,
        SyntaxNodeKind::ArrayLiteral,
        SyntaxNodeKind::TupleLiteral,
        SyntaxNodeKind::NonemptyArrayLiteral,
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
