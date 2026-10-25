require "set"

module AdamasV2
  # Authenticates expression-owned generic roots without changing the existing
  # GenericType annotation owner table.
  private class GenericApplicationOwnershipValidator
    @nodes : Array(SyntaxNode)
    @proc_body_brace_call_block_routes : Array(Bool)
    @exception_handler_owner : ExceptionHandlerOwnershipValidator?

    def initialize(
      @nodes : Array(SyntaxNode),
      @proc_body_brace_call_block_routes : Array(Bool) = [] of Bool,
      @exception_handler_owner : ExceptionHandlerOwnershipValidator? = nil,
    )
    end

    def first_unadmitted(root : NodeRef) : SyntaxNode?
      first_unadmitted_with_error(root).try { |failure| failure[0] }
    end

    def first_unadmitted_with_error(root : NodeRef) : Tuple(SyntaxNode, String)?
      unless root.index == @nodes.size.to_i64 - 1
        offender = @nodes.last?
        return {offender, "syntax root is not the final arena node"} if offender
        return nil
      end

      parent_index = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each do |child|
          child_index = child.index.to_i32
          return {node, "GenericApplication source tree contains an invalid child link"} unless child_index >= 0 && child_index < @nodes.size
          parent_index[child_index] = parent.to_i32
        end
      end

      @nodes.each_with_index do |node, index|
        next unless node.kind.generic_application?
        if reason = root_route_error?(index, parent_index)
          return {node, reason}
        end
      end
      nil
    end

    def validate_ownership!(parent_index : Array(Int32)) : Set(Int32)
      raise ArgumentError.new("generic application parent map must match the syntax arena") unless parent_index.size == @nodes.size

      authenticated = Set(Int32).new
      @nodes.each_with_index do |node, index|
        next unless node.kind.generic_application?

        if error = root_route_error?(index, parent_index)
          raise ArgumentError.new(error)
        end
        authenticated << index.to_i32
      end
      authenticated
    end

    # This walk composes structural expression edges only. ParseSession uses it
    # to pre-admit parser-built nodes; SyntaxTree validation separately checks
    # source spans, control shape, and branch/loop ownership before publication.
    private def root_route_error?(application_index : Int32, parent_index : Array(Int32)) : String?
      current_index = application_index
      loop do
        owner_index = parent_index[current_index]?
        unless owner_index && owner_index >= 0
          return "GenericApplication requires an authenticated method expression owner"
        end

        owner = @nodes[owner_index]
        current = @nodes[current_index]
        slot = owner.children.index(current.ref)
        unless slot
          return "GenericApplication parent edge is absent from its source tree"
        end

        case owner.kind
        when .call?
          unless valid_call_expression_edge?(owner, slot)
            return "GenericApplication Call edge is outside the measured receiver or positional argument slots"
          end
          current_index = owner_index
        when .call_with_block?
          if reason = generic_receiver_call_block_edge_error(owner_index, owner, current, slot, parent_index)
            return reason
          end
          current_index = owner_index
        when .block?
          unless slot >= 0
            return "GenericApplication Block edge must be a body statement"
          end
          current_index = owner_index
        when .nil_predicate?
          unless owner.children.size == 1 && slot == 0
            return "GenericApplication NilPredicate edge must be its exact value child"
          end
          current_index = owner_index
        when .cast?
          unless owner.children.size == 2 && slot == 0
            return "GenericApplication Cast edge must be its exact expression receiver child"
          end
          current_index = owner_index
        when .assign?
          unless valid_assignment_rhs_edge?(owner, current, slot)
            return "GenericApplication Assign edge must be the exact RHS child of a local or instance-variable assignment"
          end
          current_index = owner_index
        when .expressions?
          unless slot >= 0
            return "GenericApplication Expressions edge must be a statement slot"
          end
          current_index = owner_index
        when .expressions_paren?
          unless owner.children.size == 1 && slot == 0
            return "GenericApplication ExpressionsParen edge must be its exact expression child"
          end
          current_index = owner_index
        when .if?, .unless?
          unless owner.children.size == 3 && slot >= 0 && slot < 3
            return "GenericApplication If/Unless edge must be its exact condition, then, or else slot"
          end
          current_index = owner_index
        when .while?, .until?
          unless owner.children.size == 2 && slot >= 0 && slot < 2
            return "GenericApplication While/Until edge must be its exact condition or body slot"
          end
          current_index = owner_index
        when .exception_handler?, .rescue_arm?, .exception_else_arm?, .exception_ensure_arm?
          return nil if @exception_handler_owner.try(&.proc_body_expression_edge?(owner_index, slot)) == true
          return "GenericApplication is outside an authenticated exception-handler expression edge"
        when .method_body?
          unless owner.children.size == 1 && slot == 0 && valid_method_body_owner?(owner_index, parent_index)
            return "GenericApplication requires a direct source-owned MethodBody expression"
          end
          return nil
        when .proc_literal_body?
          unless valid_proc_literal_body_owner?(owner_index, current, slot, parent_index)
            return "GenericApplication requires a direct source-owned ProcLiteralBody statement"
          end
          return nil
        else
          return "GenericApplication is outside the admitted expression owner corridor"
        end
      end
    end

    private def valid_call_expression_edge?(call : SyntaxNode, slot : Int32) : Bool
      form = call.call_form
      return false unless form

      case form
      when .receiver?
        call.children.size == 1 && slot == 0
      when .receiver_parenthesized?
        call.children.size >= 1 && slot >= 0
      when .parenthesized_direct?
        slot >= 0
      when .index_read?, .index_read_safe?
        call.children.size >= 1 && slot == 0
      else
        false
      end
    end

    private def generic_receiver_call_block_edge_error(
      call_block_index : Int32,
      call_block : SyntaxNode,
      current : SyntaxNode,
      slot : Int32,
      parent_index : Array(Int32),
    ) : String?
      return "GenericApplication CallWithBlock must have exactly Call and Block children" unless call_block.children.size == 2
      if proc_body_brace_call_block_route?(call_block_index)
        return "GenericApplication Proc-body CallWithBlock edge must be its exact Call or Block child" unless (slot == 0 && current.kind.call? && call_block.children[0] == current.ref) ||
                                                                                                              (slot == 1 && current.kind.block? && call_block.children[1] == current.ref)
        return nil
      end
      call = @nodes[call_block.children.first.index.to_i32]
      if slot == 0
        unless current.kind.call? && call.ref == current.ref
          return "GenericApplication CallWithBlock receiver edge must be its exact Call child"
        end
        unless call.call_form == CallForm::Receiver && call.children.size == 1
          return "GenericApplication CallWithBlock receiver Call must be a one-child Receiver form"
        end
        receiver = call.children.first?
        return "GenericApplication CallWithBlock receiver Call is missing its receiver" unless receiver
        return nil if @nodes[receiver.index.to_i32].kind.generic_application?

        "GenericApplication CallWithBlock receiver Call must directly receive GenericApplication"
      end

      unless current.kind.block? && call_block.children.last == current.ref
        return "GenericApplication CallWithBlock body edge must be its exact Block child"
      end
      return nil if valid_call_block_body_owner?(call_block_index, parent_index)

      "GenericApplication CallWithBlock body must be inside an authenticated method block or initializer"
    end

    private def valid_call_block_body_owner?(call_block_index : Int32, parent_index : Array(Int32)) : Bool
      current_index = call_block_index
      loop do
        owner_index = parent_index[current_index]?
        return false unless owner_index && owner_index >= 0

        owner = @nodes[owner_index]
        current = @nodes[current_index]
        slot = owner.children.index(current.ref)
        return false unless slot

        case owner.kind
        when .method_body?
          return owner.children.size == 1 && slot == 0 && valid_method_body_owner?(owner_index, parent_index)
        when .expressions?
          return slot >= 0 && parent_index[owner_index]?.try { |method_body| method_body >= 0 &&
            @nodes[method_body].kind.method_body? && @nodes[method_body].children.includes?(owner.ref) &&
            valid_method_body_owner?(method_body, parent_index) } == true
        when .exception_handler?, .rescue_arm?, .exception_else_arm?, .exception_ensure_arm?
          return @exception_handler_owner.try(&.proc_body_expression_edge?(owner_index, slot)) == true
        when .assign?
          return slot == 1 && valid_call_block_assignment_rhs_root?(owner, current)
        when .block?
          outer_call_block_index = parent_index[owner_index]?
          return false unless outer_call_block_index && outer_call_block_index >= 0
          outer_call_block = @nodes[outer_call_block_index]
          outer_call = outer_call_block.children.first?.try { |ref| @nodes[ref.index.to_i32] }
          outer_receiver = outer_call.try { |node| node.children.first? }
          return false unless outer_call_block.kind.call_with_block? && outer_call_block.children.size == 2 &&
                              outer_call_block.children.last == owner.ref &&
                              outer_call.try(&.call_form) == CallForm::Receiver && outer_call.try(&.children.size) == 1 &&
                              outer_receiver && @nodes[outer_receiver.index.to_i32].kind.generic_application?
          current_index = outer_call_block_index
        else
          return false
        end
      end
    end

    private def valid_assignment_rhs_edge?(assignment : SyntaxNode, rhs : SyntaxNode, slot : Int32) : Bool
      return false unless slot == 1 && assignment.children.size == 2 && assignment.children[1]? == rhs.ref
      target = @nodes[assignment.children.first.index.to_i32]
      target.kind.var? || target.kind.instance_variable?
    end

    # Keep this separate from ordinary assignment ownership; it retains the
    # existing CallWithBlock body policy.
    private def valid_call_block_assignment_rhs_root?(assignment : SyntaxNode, rhs : SyntaxNode) : Bool
      return false unless assignment.children.size == 2 && assignment.children.last == rhs.ref
      target = @nodes[assignment.children.first.index.to_i32]
      return false unless target.kind.var? || target.kind.instance_variable?

      case rhs.kind
      when .generic_application?
        true
      when .call?
        rhs.call_form == CallForm::Receiver && rhs.children.size == 1 &&
          @nodes[rhs.children.first.index.to_i32].kind.generic_application?
      when .call_with_block?
        proc_body_brace_call_block_route?(rhs.ref.index.to_i32) || rhs.children.size == 2 && begin
          call = @nodes[rhs.children.first.index.to_i32]
          call.call_form == CallForm::Receiver && call.children.size == 1 &&
            @nodes[call.children.first.index.to_i32].kind.generic_application?
        end
      else
        false
      end
    end

    private def proc_body_brace_call_block_route?(index : Int32) : Bool
      index >= 0 && index < @proc_body_brace_call_block_routes.size &&
        @proc_body_brace_call_block_routes[index]
    end

    private def valid_method_body_owner?(body_index : Int32, parent_index : Array(Int32)) : Bool
      method_index = parent_index[body_index]?
      return false unless method_index && method_index >= 0
      method = @nodes[method_index]
      method.kind.method_def? && method.children.last? == @nodes[body_index].ref
    end

    private def valid_proc_literal_body_owner?(body_index : Int32, statement : SyntaxNode, slot : Int32, parent_index : Array(Int32)) : Bool
      body = @nodes[body_index]?
      return false unless body && body.kind.proc_literal_body? && slot >= 0 && body.children[slot]? == statement.ref
      proc_index = parent_index[body_index]?
      return false unless proc_index && proc_index >= 0
      proc_literal = @nodes[proc_index]?
      return false unless proc_literal
      proc_literal.kind.proc_literal? && proc_literal.children.last? == body.ref
    end
  end
end
