module AdamasV2
  class ScalarLoweringResult
    getter tree : ScalarTree?
    getter diagnostic : NativeDiagnostic?

    def initialize(@tree : ScalarTree?, @diagnostic : NativeDiagnostic?)
      raise ArgumentError.new("successful scalar lowering requires a tree") if @tree.nil? == @diagnostic.nil?
    end

    def success? : Bool
      !@tree.nil?
    end
  end

  private class ScalarLoweringAbort < Exception
    getter diagnostic : NativeDiagnostic

    def initialize(@diagnostic : NativeDiagnostic)
      super(@diagnostic.message)
    end
  end

  # Lowers only the parser's admitted scalar AST forms. Name binding is fresh
  # for each lowering invocation and follows parser statement order.
  class ScalarLowerer
    @nodes : Array(ScalarNode)
    @local_slots : Hash(String, Int32)
    @arena_id : ArenaId

    def initialize(@revision : SourceRevision)
      @nodes = [] of ScalarNode
      @local_slots = {} of String => Int32
      @arena_id = ArenaId.create(@revision, "scalar")
    end

    def lower(syntax_tree : SyntaxTree) : ScalarLoweringResult
      unless syntax_tree.revision.id == @revision.id
        return failure(NativeDiagnosticCode::InvalidScalarTree, "syntax tree belongs to another source revision")
      end

      @nodes.clear
      @local_slots.clear
      @arena_id = ArenaId.create(@revision, "scalar")

      syntax_root = syntax_tree.resolve(syntax_tree.root)
      statement_refs = if syntax_root.kind.nop?
                         [] of NodeRef
                       elsif syntax_root.kind.expressions?
                         syntax_root.children
                       else
                         [syntax_tree.root]
                       end

      lowered_statements = statement_refs.map { |ref| lower_node(syntax_tree, ref) }
      root = append(
        ScalarNodeKind::Sequence,
        syntax_root.span,
        nil,
        nil,
        nil,
        lowered_statements
      )
      tree = ScalarTree.new(@revision, @arena_id, root, @local_slots.size.to_i32, @nodes)
      ScalarLoweringResult.new(tree, nil)
    rescue abort : ScalarLoweringAbort
      ScalarLoweringResult.new(nil, abort.diagnostic)
    rescue error : ArgumentError
      failure(NativeDiagnosticCode::InvalidScalarTree, "scalar IR validation failed: #{error.message}")
    end

    private def lower_node(syntax_tree : SyntaxTree, ref : NodeRef) : NodeRef
      syntax_node = syntax_tree.resolve(ref)
      case syntax_node.kind
      when .nop?
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "Nop is only valid as the source root", syntax_node.span)
      when .expressions?
        children = syntax_node.children.map { |child| lower_node(syntax_tree, child) }
        append(ScalarNodeKind::Sequence, syntax_node.span, nil, nil, nil, children)
      when .expressions_paren?
        child = lower_node(syntax_tree, syntax_node.children.first)
        append(ScalarNodeKind::Group, syntax_node.span, nil, nil, nil, [child])
      when .number_literal?
        spelling = syntax_node.value || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "number literal has no spelling", syntax_node.span)
        value = spelling.to_i32?
        unless value && value >= 0
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "only nonnegative Int32 literals are admitted", syntax_node.span)
        end
        append(ScalarNodeKind::Int32Literal, syntax_node.span, value, nil, nil, [] of NodeRef)
      when .var?
        name = syntax_node.name || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "variable node has no name", syntax_node.span)
        slot = @local_slots[name]?
        unless slot
          fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "parser published an unbound variable as a local", syntax_node.span)
        end
        append(ScalarNodeKind::LocalRead, syntax_node.span, nil, slot, name, [] of NodeRef)
      when .assign?
        syntax_children = syntax_node.children
        target = syntax_tree.resolve(syntax_children.first)
        unless target.kind.var?
          fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "assignment target is not a local", syntax_node.span)
        end
        name = target.name || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "assignment target has no name", target.span)

        # Lower the RHS before introducing a fresh binding. Reassignments keep
        # their old slot available while the RHS is evaluated.
        value = lower_node(syntax_tree, syntax_children.last)
        slot = @local_slots[name]?
        unless slot
          slot = @local_slots.size.to_i32
          @local_slots[name] = slot
        end
        append(ScalarNodeKind::Assign, syntax_node.span, nil, slot, name, [value])
      when .call?
        name = syntax_node.name || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "call node has no name", syntax_node.span)
        if name.in?("+", "*")
          children = syntax_node.children.map { |child| lower_node(syntax_tree, child) }
          unless children.size == 2
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "only binary Int32 arithmetic is admitted", syntax_node.span)
          end
          kind = name == "+" ? ScalarNodeKind::AddChecked : ScalarNodeKind::MultiplyChecked
          append(kind, syntax_node.span, nil, nil, nil, children)
        elsif syntax_node.children.empty?
          fail_lowering(NativeDiagnosticCode::UnresolvedImplicitCall, "unresolved zero-argument call #{name}", syntax_node.span)
        else
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "call form is outside the scalar slice", syntax_node.span)
        end
      else
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "syntax node is outside the scalar slice", syntax_node.span)
      end
    end

    private def append(
      kind : ScalarNodeKind,
      span : SourceSpan,
      value : Int32?,
      local_slot : Int32?,
      name : String?,
      children : Array(NodeRef),
    ) : NodeRef
      span.validate_for!(@revision)
      ref = NodeRef.new(@arena_id, @nodes.size.to_i64)
      @nodes << ScalarNode.new(ref, kind, span, value, local_slot, name, children)
      ref
    end

    private def fail_lowering(code : NativeDiagnosticCode, message : String, range : SourceSpan | RawByteRange) : NoReturn
      raise ScalarLoweringAbort.new(NativeDiagnostic.new(code, message, range))
    end

    private def failure(code : NativeDiagnosticCode, message : String) : ScalarLoweringResult
      ScalarLoweringResult.new(nil, NativeDiagnostic.new(code, message))
    end
  end
end
