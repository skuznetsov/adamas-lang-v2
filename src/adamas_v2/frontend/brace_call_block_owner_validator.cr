module AdamasV2
  # Authenticates brace CallWithBlock nodes as ordinary expression children
  # that reach an existing method or Proc body. This seals actual parent slots
  # and source geometry without adding a parser-context grant.
  private class BraceCallBlockOwnerValidator
    OWNER_REFUSAL = "brace CallWithBlock is outside an admitted expression body"

    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @layout : SyntaxSourceLayout
    @block_parameter_validator : BlockParameterMetadataValidator
    @visibility_receiver_method_owner_facts : Array(VisibilityReceiverMethodOwnerFact?)
    @validated_route_mask : Array(Bool)?
    @validated_method_route_mask : Array(Bool)?
    @parameter_names_by_method : Hash(Int32, Set(String))?

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @visibility_receiver_method_owner_facts : Array(VisibilityReceiverMethodOwnerFact?) = [] of VisibilityReceiverMethodOwnerFact?,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @block_parameter_validator = BlockParameterMetadataValidator.new(@revision)
      @validated_route_mask = nil.as(Array(Bool)?)
      @validated_method_route_mask = nil.as(Array(Bool)?)
      @parameter_names_by_method = nil.as(Hash(Int32, Set(String))?)
    end

    def first_unadmitted : SyntaxNode?
      parents, slots = build_parent_routes
      validate_routes(parents, slots)
    end

    def admitted_route_mask : Array(Bool)
      @validated_route_mask || Array(Bool).new(@nodes.size, false)
    end

    def method_body_route_mask : Array(Bool)
      @validated_method_route_mask || Array(Bool).new(@nodes.size, false)
    end

    def parameter_names_by_method : Hash(Int32, Set(String))
      result = Hash(Int32, Set(String)).new
      (@parameter_names_by_method || {} of Int32 => Set(String)).each do |method_index, names|
        result[method_index] = names.dup
      end
      result
    end

    def validate_ownership!(parent_index : Array(Int32)) : Array(Bool)
      unless parent_index.size == @nodes.size
        raise ArgumentError.new("#{OWNER_REFUSAL}: incomplete parent routes")
      end
      parents, slots = build_parent_routes
      unless parent_index == parents
        raise ArgumentError.new("#{OWNER_REFUSAL}: parent routes differ from the syntax arena")
      end
      if offender = validate_routes(parents, slots)
        raise ArgumentError.new(OWNER_REFUSAL)
      end
      admitted_route_mask
    end

    private def validate_routes(parents : Array(Int32), slots : Array(Int32)) : SyntaxNode?
      routes = Array(Bool).new(@nodes.size, false)
      method_routes = Array(Bool).new(@nodes.size, false)
      parameter_names = Hash(Int32, Set(String)).new
      route_states = Array(UInt8).new(@nodes.size, 0_u8)
      route_targets = Array(Int32).new(@nodes.size, -1)

      @nodes.each_with_index do |wrapper, index|
        next unless brace_call_block_candidate?(wrapper)
        next if deferred_receiver_control_condition?(index.to_i32, wrapper, parents, slots)
        unless valid_brace_call_block?(wrapper)
          clear_validated_routes
          return wrapper
        end

        call = node_for(wrapper.children.first)
        if call.call_form == CallForm::ParenthesizedDirect
          unless valid_parenthesized_direct_owner?(index.to_i32, wrapper, parents, slots)
            clear_validated_routes
            return wrapper
          end
          # This is the preserved direct callback-assignment lane. It is
          # source-authenticated, but it is not a MethodBody brace-binding
          # projection or a general expression route.
          routes[index] = true
          next
        end

        route = expression_body_owner(index.to_i32, parents, slots, route_states, route_targets)
        unless route
          clear_validated_routes
          return wrapper
        end

        routes[index] = true
        if route[0]
          method_index = route[1]
          method_routes[index] = true
          block = node_for(wrapper.children.last)
          names = parameter_names[method_index]? || Set(String).new
          block.block_parameters.each { |parameter| names << parameter.name }
          parameter_names[method_index] = names
        else
          call = node_for(wrapper.children.first)
          unless call.call_form.try(&.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)) == true
            clear_validated_routes
            return wrapper
          end
        end
      end

      @validated_route_mask = routes
      @validated_method_route_mask = method_routes
      @parameter_names_by_method = parameter_names
      nil
    end

    private def clear_validated_routes : Nil
      @validated_route_mask = nil
      @validated_method_route_mask = nil
      @parameter_names_by_method = nil
    end

    # Resolves an ordinary expression-parent chain to a source-authenticated
    # MethodBody or ProcLiteralBody. The per-node result cache keeps nested
    # postfix chains linear across all brace wrappers in this tree.
    private def expression_body_owner(
      index : Int32,
      parents : Array(Int32),
      slots : Array(Int32),
      route_states : Array(UInt8),
      route_targets : Array(Int32),
    ) : Tuple(Bool, Int32)?
      cursor = index
      trail = [] of Int32
      remaining = @nodes.size
      route_state = 1_u8
      route_target = -1

      while remaining > 0
        remaining -= 1
        cached_state = route_states[cursor]?
        if cached_state && cached_state != 0_u8
          route_state = cached_state
          route_target = route_targets[cursor]
          break
        end
        trail << cursor

        parent_index = parents[cursor]?
        slot = slots[cursor]?
        unless parent_index && parent_index >= 0 && slot && slot >= 0
          break
        end
        parent = @nodes[parent_index]?
        child = @nodes[cursor]?
        unless parent && child && parent.children[slot]? == child.ref
          break
        end

        if parent.kind.method_body?
          if parent.children.size == 1 && parent.children[slot]? == child.ref
            if method_index = valid_method_body_owner(parent_index, parents)
              route_state = 2_u8
              route_target = method_index
            end
          end
          break
        elsif parent.kind.proc_literal_body?
          if valid_proc_body_owner(parent_index, parents)
            route_state = 3_u8
            route_target = parent_index
          end
          break
        end

        break unless valid_expression_edge?(parent_index, slot, parents, slots)
        cursor = parent_index
      end

      trail.each do |trail_index|
        route_states[trail_index] = route_state
        route_targets[trail_index] = route_target
      end
      case route_state
      when 2_u8
        {true, route_target}
      when 3_u8
        {false, route_target}
      else
        nil
      end
    end

    private def valid_expression_edge?(parent_index : Int32, slot : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      parent = @nodes[parent_index]?
      return false unless parent && slot >= 0 && slot < parent.children.size

      case parent.kind
      when .expressions?
        parent.children.size >= 2
      when .expressions_paren?
        parent.children.size == 1 && slot == 0
      when .assign?
        slot == 1 && parent.children.size == 2 && valid_local_assignment_target?(node_for(parent.children[0]))
      when .call?
        !node_for(parent.children[slot]).kind.named_argument?
      when .call_with_block?
        valid_call_with_block_shell?(parent) &&
          (slot == 0 || (slot == 1 && valid_call_with_block_body_edge?(parent)))
      when .block?
        if brace_block?(parent)
          parent.children.size == 1 && slot == 0 && valid_brace_block_body_edge?(parent_index, parents, slots)
        else
          valid_do_block_body_edge?(parent_index, slot, parents, slots)
        end
      when .and?, .or?
        parent.children.size == 2
      when .not?
        parent.children.size == 1 && slot == 0
      when .if?, .unless?
        parent.children.size == 3 && slot > 0
      when .while?
        parent.children.size == 2 && slot == 1
      when .ternary?
        parent.children.size == 3 && slot > 0
      when .return?
        parent.children.size == 1 && slot == 0
      when .cast?, .nilable_cast?, .is_a_predicate?
        parent.children.size == 2 && slot == 0
      when .nil_predicate?
        parent.children.size == 1 && slot == 0
      else
        false
      end
    end

    private def valid_call_with_block_body_edge?(wrapper : SyntaxNode) : Bool
      block = node_for(wrapper.children.last)
      return false unless block.kind.block? && !block.children.empty?
      brace_block?(block) || do_end_block?(block)
    end

    private def valid_brace_block_body_edge?(block_index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      wrapper_index = parents[block_index]?
      wrapper_slot = slots[block_index]?
      return false unless wrapper_index && wrapper_index >= 0 && wrapper_slot == 1
      wrapper = @nodes[wrapper_index]?
      return false unless wrapper
      wrapper.kind.call_with_block? && valid_call_with_block_shell?(wrapper)
    end

    private def valid_do_block_body_edge?(block_index : Int32, slot : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      block = @nodes[block_index]?
      return false unless block && slot >= 0 && slot < block.children.size && do_end_block?(block)
      wrapper_index = parents[block_index]?
      wrapper_slot = slots[block_index]?
      return false unless wrapper_index && wrapper_index >= 0 && wrapper_slot == 1
      wrapper = @nodes[wrapper_index]?
      return false unless wrapper
      wrapper.kind.call_with_block? && valid_call_with_block_shell?(wrapper)
    end

    private def valid_method_body_owner(body_index : Int32, parents : Array(Int32)) : Int32?
      body = @nodes[body_index]?
      return nil unless body && body.kind.method_body?
      method_index = parents[body_index]?
      return nil unless method_index && method_index >= 0
      method = @nodes[method_index]?
      return nil unless method && method.kind.method_def? && method.children.last? == body.ref
      owner = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      return nil unless owner.valid?(method_index, parents, allow_visibility_wrapper: true) &&
                        owner.valid_source_prefix?(method_index, parents, allow_visibility_wrapper: true)
      method_index
    end

    private def valid_proc_body_owner(body_index : Int32, parents : Array(Int32)) : Bool
      body = @nodes[body_index]?
      return false unless body && body.kind.proc_literal_body?
      proc_index = parents[body_index]?
      return false unless proc_index && proc_index >= 0
      proc_literal = @nodes[proc_index]?
      !!(proc_literal && proc_literal.kind.proc_literal? && proc_literal.children.last? == body.ref)
    end

    private def valid_parenthesized_direct_owner?(
      wrapper_index : Int32,
      wrapper : SyntaxNode,
      parents : Array(Int32),
      slots : Array(Int32),
    ) : Bool
      return false unless wrapper.children.size == 2
      call = node_for(wrapper.children.first)
      block = node_for(wrapper.children.last)
      return false unless call.call_form == CallForm::ParenthesizedDirect && call.children.size == 1 &&
                          block.children.size == 1 && node_for(block.children.first).kind.call?

      assignment_index = parents[wrapper_index]?
      assignment_slot = slots[wrapper_index]?
      return false unless assignment_index && assignment_index >= 0 && assignment_slot == 1
      assignment = @nodes[assignment_index]?
      return false unless assignment && assignment.kind.assign? && assignment.children.size == 2 &&
                          assignment.children[1]? == wrapper.ref &&
                          valid_local_assignment_target?(node_for(assignment.children[0]))

      block_index = parents[assignment_index]?
      block_slot = slots[assignment_index]?
      return false unless block_index && block_index >= 0 && block_slot && block_slot >= 0
      callback_block = @nodes[block_index]?
      return false unless callback_block && callback_block.kind.block? && do_end_block?(callback_block) &&
                          callback_block.children[block_slot]? == assignment.ref

      outer_wrapper_index = parents[block_index]?
      outer_slot = slots[block_index]?
      return false unless outer_wrapper_index && outer_wrapper_index >= 0 && outer_slot == 1
      outer_wrapper = @nodes[outer_wrapper_index]?
      return false unless outer_wrapper && outer_wrapper.kind.call_with_block? &&
                          valid_call_with_block_shell?(outer_wrapper)
      outer_call = node_for(outer_wrapper.children.first)
      return false unless outer_call.receiver_call_block_owner? ||
                          (outer_call.call_form == CallForm::Implicit && outer_call.children.empty?)

      method_index = nominal_method_body_ancestor(outer_wrapper_index, parents)
      !!(method_index && valid_parenthesized_direct_method_owner?(method_index, parents))
    end

    private def nominal_method_body_ancestor(index : Int32, parents : Array(Int32)) : Int32?
      cursor = index
      remaining = @nodes.size
      while remaining > 0
        remaining -= 1
        parent_index = parents[cursor]?
        return nil unless parent_index && parent_index >= 0
        parent = @nodes[parent_index]?
        return nil unless parent
        if parent.kind.method_body?
          method_index = parents[parent_index]?
          method = method_index && method_index >= 0 ? @nodes[method_index]? : nil
          return nil unless method_index && method && method.kind.method_def? && method.children.last? == parent.ref
          return method_index
        end
        cursor = parent_index
      end
      nil
    end

    private def valid_parenthesized_direct_method_owner?(method_index : Int32, parents : Array(Int32)) : Bool
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def?
      receiver_ref = method.children.first?
      receiver = receiver_ref ? @nodes[receiver_ref.index.to_i32]? : nil

      if receiver && receiver.kind.method_self_receiver?
        member_index = parents[method_index]?
        return false unless member_index && member_index >= 0
        member = @nodes[member_index]?
        return false unless member
        if member.kind.visibility_modifier?
          fact = @visibility_receiver_method_owner_facts[method_index]?
          fact ||= authenticated_visibility_receiver_owner_fact(method_index, member_index, parents)
          return false unless fact && fact.method_ref == method.ref && fact.visibility_ref == member.ref
          body_index = parents[member_index]?
          body = body_index && body_index >= 0 ? @nodes[body_index]? : nil
          return false unless body_index && body && fact.nominal_body_ref == body.ref
          owner_index = parents[body_index]?
          owner = owner_index && owner_index >= 0 ? @nodes[owner_index]? : nil
          return !!(owner && fact.nominal_owner_ref == owner.ref)
        end
        return !DirectSelfNominalMethodOwnerFact.authenticate(@nodes, @layout, method_index, parents).nil?
      end

      ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout).valid?(
        method_index,
        parents,
        allow_visibility_wrapper: true
      )
    end

    private def authenticated_visibility_receiver_owner_fact(
      method_index : Int32,
      visibility_index : Int32,
      parents : Array(Int32),
    ) : VisibilityReceiverMethodOwnerFact?
      method = @nodes[method_index]?
      wrapper = @nodes[visibility_index]?
      return nil unless method && wrapper && method.kind.method_def? && method.children.size == 3 &&
                        method.children[0].index.to_i32 >= 0 && method.children[1].index.to_i32 >= 0 &&
                        method.children[2].index.to_i32 >= 0 && parents[method_index]? == visibility_index &&
                        wrapper.kind.visibility_modifier? && wrapper.children.size == 1 &&
                        wrapper.children.first? == method.ref && wrapper.visibility
      receiver = @nodes[method.children[0].index.to_i32]?
      signature = @nodes[method.children[1].index.to_i32]?
      body = @nodes[method.children[2].index.to_i32]?
      visibility = wrapper.visibility
      return nil unless receiver && signature && body && receiver.kind.method_self_receiver? &&
                        signature.kind.method_signature? && body.kind.method_body? &&
                        method.children[2]? == body.ref && visibility &&
                        (visibility.private? || visibility.protected?)

      keyword = visibility.private? ? "private" : "protected"
      return nil unless @layout.keyword_matches_at?(wrapper.span.start_byte, keyword)
      keyword_end = wrapper.span.start_byte + keyword.bytesize
      return nil unless method.span.start_byte > keyword_end &&
                        @layout.skip_horizontal_only(keyword_end, method.span.start_byte) == method.span.start_byte &&
                        @layout.keyword_matches_at?(method.span.start_byte, "def")
      definition_end = method.span.start_byte + "def".bytesize
      return nil unless receiver.span.start_byte > definition_end &&
                        @layout.skip_horizontal_only(definition_end, receiver.span.start_byte) == receiver.span.start_byte
      nominal_body_index = parents[visibility_index]?
      return nil unless nominal_body_index && nominal_body_index >= 0
      nominal_body = @nodes[nominal_body_index]?
      return nil unless nominal_body && nominal_body.kind.nominal_body?
      owner_index = parents[nominal_body_index]?
      return nil unless owner_index && owner_index >= 0
      owner = @nodes[owner_index]?
      return nil unless owner && owner.kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) &&
                        owner.children.last? == nominal_body.ref

      VisibilityReceiverMethodOwnershipValidator.new(@nodes, @layout).validate!(method_index, visibility_index, parents)
    end

    private def valid_brace_call_block?(wrapper : SyntaxNode) : Bool
      return false unless wrapper.kind.call_with_block? && wrapper.children.size == 2 &&
                          wrapper.name.nil? && wrapper.value.nil? && wrapper.integer_literal.nil? &&
                          wrapper.call_form.nil? && wrapper.name_span.nil? && !wrapper.path_is_absolute &&
                          !wrapper.is_struct && !wrapper.is_abstract && wrapper.visibility.nil? && wrapper.end_span.nil?
      call = node_for(wrapper.children[0])
      block = node_for(wrapper.children[1])
      form = call.call_form
      return false unless call.kind.call? && form &&
                          form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized, CallForm::ParenthesizedDirect)
      return false unless (form == CallForm::Receiver ? call.children.size == 1 : !call.children.empty?)
      return false if form == CallForm::ParenthesizedDirect && call.children.size != 1
      arguments = form == CallForm::ParenthesizedDirect ? call.children : call.children.skip(1)
      return false unless arguments.none? { |argument| node_for(argument).kind.named_argument? }
      return false unless block.kind.block? && brace_block?(block) && block.children.size == 1 &&
                          block.block_parameters.size == 1 && block.header_span && block.end_span
      return false unless @block_parameter_validator.valid_for?(block.span, block.block_parameters, block.header_span)

      ending = block.end_span.not_nil!
      body = node_for(block.children.first)
      wrapper.span.start_byte == call.span.start_byte && wrapper.span.end_byte == block.span.end_byte &&
        block.span.end_byte == ending.end_byte && @layout.span_matches?(ending, "}") &&
        @layout.skip_horizontal_only(call.span.end_byte, block.span.start_byte) == block.span.start_byte &&
        @layout.skip_horizontal_only(block.header_span.not_nil!.end_byte, body.span.start_byte) == body.span.start_byte &&
        @layout.skip_horizontal_only(body.span.end_byte, ending.start_byte) == ending.start_byte &&
        @layout.line_terminator_free?(block.span.start_byte, block.span.end_byte)
    end

    private def valid_call_with_block_shell?(wrapper : SyntaxNode) : Bool
      return false unless wrapper.children.size == 2 && wrapper.kind.call_with_block?
      call = node_for(wrapper.children[0])
      block = node_for(wrapper.children[1])
      return false unless call.kind.call? && block.kind.block? && wrapper.span.start_byte == call.span.start_byte &&
                          wrapper.span.end_byte == block.span.end_byte
      if brace_block?(block)
        valid_brace_call_block?(wrapper)
      else
        do_end_block?(block) && (call.receiver_call_block_owner? ||
          (call.call_form == CallForm::Implicit && call.children.empty?))
      end
    end

    private def deferred_receiver_control_condition?(index : Int32, wrapper : SyntaxNode, parents : Array(Int32), slots : Array(Int32)) : Bool
      parent_index = parents[index]?
      slot = slots[index]?
      return false unless parent_index && parent_index >= 0 && slot == 0
      control = @nodes[parent_index]?
      return false unless control && (control.kind.if? || control.kind.unless?) && control.end_span.nil? &&
                          control.children.size == 3 && control.children.first? == wrapper.ref
      call = node_for(wrapper.children.first)
      call.kind.call? && call.call_form == CallForm::Receiver && call.children.size == 1
    end

    private def valid_local_assignment_target?(target : SyntaxNode) : Bool
      name = target.name
      !!(target.kind.var? && target.children.empty? && name && name != "_" &&
        !Lexer::KEYWORDS.includes?(name) && @layout.valid_identifier_spelling?(name, allow_suffix: false) &&
        @layout.span_matches?(target.span, name))
    end

    private def brace_call_block_candidate?(wrapper : SyntaxNode) : Bool
      return false unless wrapper.kind.call_with_block? && wrapper.children.size == 2
      block = node_for(wrapper.children.last)
      brace_block?(block)
    end

    private def brace_block?(block : SyntaxNode) : Bool
      block.kind.block? && block.span.start_byte < @revision.byte_size && block.span.end_byte > block.span.start_byte &&
        @revision.byte_at(block.span.start_byte) == '{'.ord.to_u8 &&
        @revision.byte_at(block.span.end_byte - 1) == '}'.ord.to_u8
    end

    private def do_end_block?(block : SyntaxNode) : Bool
      block.kind.block? && @layout.keyword_matches_at?(block.span.start_byte, "do") &&
        block.end_span.try { |ending| @layout.keyword_span_matches?(ending, "end") } == true
    end

    private def build_parent_routes : Tuple(Array(Int32), Array(Int32))
      parents = Array(Int32).new(@nodes.size, -1)
      slots = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each_with_index do |ref, slot|
          child = ref.index.to_i32
          next if child < 0 || child >= @nodes.size
          parents[child] = parent.to_i32
          slots[child] = slot.to_i32
        end
      end
      {parents, slots}
    end

    private def node_for(ref : NodeRef) : SyntaxNode
      @nodes[ref.index.to_i32]
    end
  end
end
