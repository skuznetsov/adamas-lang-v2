require "set"

module AdamasV2
  # Derives direct statement membership for validated root and
  # method routes, then follows only source-owned local control bodies.
  # Callers must run syntax topology and expression source-shape validation
  # first; this index is not an independent authenticator for arbitrary graphs.
  # Expression children are never promoted to statement members.
  private class StatementMembershipIndex
    getter members : Set(NodeRef)

    @sequence : StatementSequenceSource
    @routes : StatementSourceRoutes
    @visited_expression_nodes : Set(NodeRef)

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @parent_index : Array(Int32),
      @sealed_if_chain_members : Set(NodeRef),
      @prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator,
      @exception_handler_owner : ExceptionHandlerOwnershipValidator,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @sequence = StatementSequenceSource.new(@revision, @nodes, @layout)
      @routes = StatementSourceRoutes.new(@revision, @nodes, @root, @layout, @sequence)
      @members = Set(NodeRef).new
      @visited_expression_nodes = Set(NodeRef).new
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
        # Case arms have their own deferred statement profile. The subject is
        # still an expression and may contain an independently owned control.
        discover_child(node, 0)
        return
      elsif node.kind.call_with_block?
        # The Call remains in the surrounding expression route. Its Block is
        # a lexical callback boundary and is not traversed here.
        discover_child(node, 0)
        return
      elsif node.kind.exception_handler?
        admit_implicit_method_tail_handler_body(node) if @members.includes?(node.ref)
        # Handler clauses remain outside statement membership. Only the
        # authenticated protected body can extend this direct method route.
        return
      end

      node.children.each_with_index { |_child, index| discover_child(node, index) }
    end

    private def admit_implicit_method_tail_handler_body(handler : SyntaxNode) : Nil
      return unless handler.header_span.nil? && handler.end_span.nil?

      handler_index = handler.ref.index.to_i32
      method_body_index = @parent_index[handler_index]?
      return unless method_body_index && method_body_index >= 0
      method_body = @nodes[method_body_index]?
      return unless method_body && method_body.kind.method_body? &&
                    method_body.children.size == 1 && method_body.children.first == handler.ref

      return unless @exception_handler_owner.authenticated_handler?(handler_index) &&
                    @exception_handler_owner.handler_body_expression_edge?(handler_index, 0)

      protected_body_ref = handler.children.first? || return
      admit_body(handler, protected_body_ref)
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
