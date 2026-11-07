require "set"

module AdamasV2
  # Derives direct statement membership for validated root and
  # method routes, then follows only source-owned local control and callback bodies.
  # Callers must run syntax topology and expression source-shape validation
  # first; this index is not an independent authenticator for arbitrary graphs.
  # Expression children are never promoted to statement members.
  private class StatementMembershipIndex
    getter members : Set(NodeRef)

    @sequence : StatementSequenceSource
    @routes : StatementSourceRoutes
    @visited_expression_nodes : Set(NodeRef)
    @authenticated_common_call_block_routes : Array(Bool)

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @parent_index : Array(Int32),
      @sealed_if_chain_members : Set(NodeRef),
      @prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator,
      @exception_handler_owner : ExceptionHandlerOwnershipValidator,
      authenticated_common_call_block_routes : Array(Bool)? = nil,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @sequence = StatementSequenceSource.new(@revision, @nodes, @layout)
      @routes = StatementSourceRoutes.new(@revision, @nodes, @root, @layout, @sequence)
      @members = Set(NodeRef).new
      @visited_expression_nodes = Set(NodeRef).new
      @authenticated_common_call_block_routes = authenticated_common_call_block_routes ||
                                                Array(Bool).new(@nodes.size, false)
      build!
    end

    def direct_statement?(ref : NodeRef) : Bool
      ref.owner.validate_for!(@revision)
      ref.validate_for!(@root.owner, @nodes.size.to_i64)
      @members.includes?(ref)
    rescue ArgumentError
      false
    end

    private def build! : Nil
      unless @parent_index.size == @nodes.size && @root.index >= 0 && @root.index < @nodes.size
        raise ArgumentError.new("statement membership requires one complete syntax arena")
      end
      unless @authenticated_common_call_block_routes.size == @nodes.size
        raise ArgumentError.new("statement membership requires complete CallWithBlock route facts")
      end

      root_members = @routes.root_members || return
      admit_route_members(root_members)

      @nodes.each_with_index do |node, index|
        next unless node.kind.method_def?

        method_members = @routes.method_body_members(index.to_i32, @parent_index)
        next unless method_members
        admit_route_members(method_members)
      end
    end

    private def admit_route_members(refs : Array(NodeRef)) : Nil
      refs.each do |ref|
        node = resolve(ref) || next
        @members << ref
        discover_nested_controls(node)
      end
    end

    # A control nested in an expression is not itself promoted to a statement
    # member. Its own source-authenticated body can still contain statements
    # in the current lexical route (for example an `if` used as a call arg).
    private def discover_nested_controls(node : SyntaxNode) : Nil
      return if lexical_boundary?(node)
      return if @visited_expression_nodes.includes?(node.ref)

      @visited_expression_nodes << node.ref
      admit_postfix_multi_assignment_body(node) if @members.includes?(node.ref)
      if node.kind.if?
        # SyntaxTreeValidator has already authenticated prefix-If end and
        # branch geometry before constructing this index. The chain index
        # intentionally contains only elsif chains, so ordinary prefix If
        # nodes are admitted here from their validated end span as well.
        if node.children.size == 3 && (!node.end_span.nil? || @sealed_if_chain_members.includes?(node.ref))
          admit_body(node, node.children[1])
          admit_body(node, node.children[2])
          discover_child(node, 0)
          return
        end
      elsif node.kind.unless?
        # The shape validator authenticates the complete `unless ... end`
        # frame. Postfix unless has no owned end and grants no body slot.
        if node.end_span && node.children.size == 3
          admit_body(node, node.children[1])
          admit_body(node, node.children[2])
          discover_child(node, 0)
          return
        end
      elsif node.kind.while? || node.kind.until?
        if @prefix_loop_source_shape_validator.valid_loop?(node) && node.children.size == 2
          admit_body(node, node.children[1])
          discover_child(node, 0)
          return
        end
      elsif node.kind.case?
        # Case shape/ownership is authenticated before this index is built.
        # Only direct arm-body statements are admitted; subject and header
        # expressions remain expressions but can contain their own controls.
        admit_case_arm_members(node)
        discover_child(node, 0)
        return
      elsif node.kind.call_with_block?
        # A previously authenticated common route lets the Block body
        # contribute direct statements to the inherited route. This traversal
        # does not promote an expression-position wrapper into membership.
        admit_authenticated_call_block_body(node)
        discover_child(node, 0)
        return
      elsif node.kind.begin_expression?
        # A clause-free `begin ... end` stays an expression. Its authenticated
        # body sequence can still own statements on the inherited route.
        admit_authenticated_begin_expression_body(node)
        return
      elsif node.kind.exception_handler?
        # Handler wrappers stay in their authored outer slot. Only direct
        # statements in authenticated protected/clause bodies extend the
        # inherited route; headers and rescue metadata remain expressions.
        admit_authenticated_exception_handler_bodies(node)
        return
      end

      node.children.each_with_index { |_child, index| discover_child(node, index) }
    end

    private def admit_authenticated_call_block_body(wrapper : SyntaxNode) : Nil
      wrapper_index = wrapper.ref.index.to_i32
      return unless wrapper_index >= 0 && resolve(wrapper.ref) == wrapper &&
                    @authenticated_common_call_block_routes[wrapper_index]? == true
      return unless wrapper.kind.call_with_block? && wrapper.children.size == 2

      call = resolve(wrapper.children[0]) || return
      block = resolve(wrapper.children[1]) || return
      block_index = block.ref.index.to_i32
      return unless call.kind.call? && @parent_index[call.ref.index.to_i32]? == wrapper_index &&
                    block.kind.block? && @parent_index[block_index]? == wrapper_index

      statements = [] of SyntaxNode
      block.children.each do |statement_ref|
        statement = resolve(statement_ref) || return
        return unless @parent_index[statement.ref.index.to_i32]? == block_index
        statements << statement
      end

      statements.each do |statement|
        @members << statement.ref
        discover_nested_controls(statement)
      end
    end

    private def admit_authenticated_begin_expression_body(begin_expression : SyntaxNode) : Nil
      begin_index = begin_expression.ref.index.to_i32
      return unless @exception_handler_owner.authenticated_begin_expression?(begin_index) &&
                    begin_expression.kind.begin_expression? && begin_expression.children.size == 1

      body_ref = begin_expression.children.first? || return
      admit_body(begin_expression, body_ref)
    end

    private def admit_authenticated_exception_handler_bodies(handler : SyntaxNode) : Nil
      handler_index = handler.ref.index.to_i32
      return unless handler.kind.exception_handler? && @exception_handler_owner.authenticated_handler?(handler_index)

      handler.children.each_with_index do |child_ref, child_slot|
        child = resolve(child_ref) || return
        child_index = child.ref.index.to_i32
        return unless @parent_index[child_index]? == handler_index

        if child_slot == 0
          next unless @exception_handler_owner.handler_body_expression_edge?(handler_index, child_slot.to_i32)
          admit_body(handler, child_ref)
          next
        end

        next unless child.kind.in?(SyntaxNodeKind::RescueArm, SyntaxNodeKind::ExceptionElseArm,
                      SyntaxNodeKind::ExceptionEnsureArm)

        child.children.each_with_index do |body_ref, body_slot|
          next unless @exception_handler_owner.handler_body_expression_edge?(child_index, body_slot.to_i32)
          admit_body(child, body_ref)
        end
      end
    end

    private def admit_postfix_multi_assignment_body(node : SyntaxNode) : Nil
      return unless node.kind.if? || node.kind.unless?
      return unless node.end_span.nil? && node.children.size == 3

      children = [] of SyntaxNode
      node.children.each do |ref|
        child = resolve(ref)
        return unless child
        children << child
      end
      return unless SyntaxNodeExpressionValidator.postfix_control_node?(node, children)

      body = children[1]
      return unless body.kind.multi_assign? && @parent_index[body.ref.index.to_i32]? == node.ref.index.to_i32

      @members << body.ref
    end

    private def admit_body(owner : SyntaxNode, body_ref : NodeRef) : Nil
      body = resolve(body_ref) || return
      body_index = body.ref.index.to_i32
      return unless @parent_index[body_index]? == owner.ref.index.to_i32

      members = @sequence.direct_members(body) || return
      if body.kind.expressions? || body.kind.nominal_body?
        members.each do |member_ref|
          member = resolve(member_ref) || return
          return unless @parent_index[member.ref.index.to_i32]? == body_index
        end
      end

      members.each do |member_ref|
        member = resolve(member_ref) || next
        @members << member_ref
        discover_nested_controls(member)
      end
    end

    private def admit_case_arm_members(case_node : SyntaxNode) : Nil
      case_index = case_node.ref.index.to_i32
      return if case_node.children.size < 2

      statement_refs = [] of NodeRef
      header_expression_refs = [] of NodeRef
      case_node.children.each_with_index do |arm_ref, child_index|
        next if child_index == 0

        arm = resolve(arm_ref) || return
        arm_index = arm.ref.index.to_i32
        return unless @parent_index[arm_index]? == case_index

        if arm.kind.when_arm?
          return unless arm.children.size == 2
          header = resolve(arm.children[0]) || return
          body = resolve(arm.children[1]) || return
          header_index = header.ref.index.to_i32
          body_index = body.ref.index.to_i32
          return unless header.kind.when_header? && body.kind.when_body? &&
                        @parent_index[header_index]? == arm_index &&
                        @parent_index[body_index]? == arm_index

          header.children.each do |expression_ref|
            expression = resolve(expression_ref) || return
            return unless @parent_index[expression.ref.index.to_i32]? == header_index
            header_expression_refs << expression_ref
          end
          body.children.each do |statement_ref|
            statement = resolve(statement_ref) || return
            return unless @parent_index[statement.ref.index.to_i32]? == body_index
            statement_refs << statement_ref
          end
        elsif arm.kind.else_arm?
          return unless child_index == case_node.children.size - 1
          arm.children.each do |statement_ref|
            statement = resolve(statement_ref) || return
            return unless @parent_index[statement.ref.index.to_i32]? == arm_index
            statement_refs << statement_ref
          end
        else
          return
        end
      end

      # The expression nodes are never promoted. A control nested in a subject
      # or condition can still expose its own authenticated statement bodies.
      header_expression_refs.each do |expression_ref|
        expression = resolve(expression_ref) || next
        discover_nested_controls(expression)
      end
      admit_route_members(statement_refs)
    end

    private def discover_child(node : SyntaxNode, child_index : Int32) : Nil
      child_ref = node.children[child_index]?
      return unless child_ref

      child = resolve(child_ref) || return
      discover_nested_controls(child)
    end

    private def lexical_boundary?(node : SyntaxNode) : Bool
      node.kind.in?(
        SyntaxNodeKind::Block,
        SyntaxNodeKind::ProcLiteral,
        SyntaxNodeKind::ProcLiteralArrow,
        SyntaxNodeKind::ProcLiteralBody,
        SyntaxNodeKind::MethodDef,
        SyntaxNodeKind::FunctionDef,
        SyntaxNodeKind::LibDef,
        SyntaxNodeKind::ClassDef,
        SyntaxNodeKind::ModuleDef,
        SyntaxNodeKind::EnumDef,
        SyntaxNodeKind::BeginRescue,
        SyntaxNodeKind::BeginEnsure
      )
    end

    private def resolve(ref : NodeRef) : SyntaxNode?
      ref.validate_for!(@root.owner, @nodes.size.to_i64)
      return nil if ref.index < 0

      node = @nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    rescue ArgumentError
      nil
    end
  end
end
