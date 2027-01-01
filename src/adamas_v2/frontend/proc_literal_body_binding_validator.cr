module AdamasV2
  private enum ProcLiteralBindingState
    Initializing
    Bound
  end

  # Replays lexical scope and source-order binding classification inside Proc
  # statements and bounded MethodBody brace call blocks. MultiAssign RHS replay
  # applies a strict Var/implicit-Call check without changing runtime order.
  private class ProcLiteralBodyBindingValidator
    include MatchPatternBindings
    @layout : SyntaxSourceLayout
    @bindings : Hash(String, ProcLiteralBindingState)
    @nominal_depth : Int32
    @method_depth : Int32
    @function_depth : Int32
    @multi_assignment_rhs_depth : Int32
    @macro_name_mode_depth : Int32
    @proc_literal_depth : Int32
    @exception_handler_owner : ExceptionHandlerOwnershipValidator?
    @call_block_source_shape_validator : CallBlockSourceShapeValidator
    @prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator
    @method_body_brace_parameter_names : Hash(Int32, Set(String))
    @method_body_brace_routes : Array(Bool)
    @active_method_body_brace_parameter_names : Set(String)?
    @active_call_block_index : Int32?
    @argument_value_roots : ArgumentValueRootIndex
    @parent_index : Array(Int32)
    @postfix_control_source_edges : PostfixControlSourceEdgeFact

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @call_block_source_shape_validator : CallBlockSourceShapeValidator,
      @exception_handler_owner : ExceptionHandlerOwnershipValidator? = nil,
      @method_body_brace_parameter_names : Hash(Int32, Set(String)) = {} of Int32 => Set(String),
      @method_body_brace_routes : Array(Bool) = [] of Bool,
      *,
      @prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @bindings = {} of String => ProcLiteralBindingState
      @nominal_depth = 0
      @method_depth = 0
      @function_depth = 0
      @multi_assignment_rhs_depth = 0
      @macro_name_mode_depth = 0
      @proc_literal_depth = 0
      @active_method_body_brace_parameter_names = nil
      @active_call_block_index = nil
      @argument_value_roots = ArgumentValueRootIndex.new(@nodes)
      @parent_index = build_parent_index
      @postfix_control_source_edges = PostfixControlSourceEdgeFact.new(@nodes, @layout)
    end

    def validate! : Nil
      walk_source(node_for(@root))
    end

    private def walk_source(node : SyntaxNode) : Nil
      case node.kind
      when .expressions?
        node.children.each { |child| walk_source(node_for(child)) }
      when .module_def?, .class_def?
        walk_nominal_body(last_child(node))
      when .method_def?
        walk_method(node)
      when .function_def?
        walk_function(node)
      when .var?
        unless @macro_name_mode_depth > 0
          if @multi_assignment_rhs_depth > 0
            validate_local_read!(node, "Multi-assignment binding: ")
          elsif projected_method_body_brace_name?(node.name)
            validate_local_read!(node, "MethodBody brace CallWithBlock binding: ")
          end
        end
      when .macro_expression?, .macro_output_expression?
        with_macro_name_mode do
          node.children.each { |child| walk_source(node_for(child)) }
        end
      when .macro_template_begin?, .macro_template_if?, .macro_template_unless?
        with_macro_name_mode do
          node.children.each { |child| walk_source(node_for(child)) }
        end
      when .macro_def?
        # Macro declarations are compile-time templates with their own name
        # and local-binding scope; they do not mutate the enclosing runtime
        # binding environment.
      when .proc_literal?
        walk_proc_literal(node)
      when .case?
        if node.value == "match"
          walk_match_case(node) { |child| walk_source(child) }
        else
          node.children.each { |child| walk_source(node_for(child)) }
        end
      when .multi_assign?
        process_source_multi_assignment(node)
      when .if?, .unless?
        children = node.children.map { |child| node_for(child) }
        postfix = SyntaxNodeExpressionValidator.postfix_control_node?(node, children)
        if postfix
          authenticate_postfix_control!(node, "Source binding: ")
          # Pin classifies postfix controls in source order: the body precedes
          # the condition for local-binding decisions. Prefix controls retain
          # their ordinary condition-first AST order.
          walk_source(children[1])
          walk_source(children[0])
          walk_source(children[2])
        else
          node.children.each { |child| walk_source(node_for(child)) }
        end
      when .assign?
        walk_source_assignment(node)
      when .op_assign?
        walk_source_op_assignment(node)
      when .typed_local_declaration?
        walk_typed_local_declaration(node)
      when .type_declaration?
        walk_type_declaration_initializer(node)
      when .type_alias?
        walk_proc_type_syntax(last_child(node), "TypeAlias binding: ")
      when .type_of?
        walk_proc_expression(node)
      when .block_argument?
        operand_ref = node.children.first?
        unless node.children.size == 1 && operand_ref
          raise ArgumentError.new("BlockArgument binding requires one authenticated operand")
        end
        # Unlike an ordinary value traversal, explicit block arguments replay
        # their operand under the current lexical bindings. The wrapper adds
        # no scope of its own; a nested ProcLiteral installs its own scope below.
        walk_proc_expression(node_for(operand_ref), "BlockArgument binding: ")
      when .out_argument?
        bind_out_argument(node)
      when .uninitialized_value?
        walk_proc_type_syntax(last_child(node), "Uninitialized value binding: ")
      when .call_argument_splat?
        operand_ref = node.children.first?
        unless node.children.size == 1 && operand_ref
          raise ArgumentError.new("CallArgumentSplat binding requires one authenticated operand")
        end
        # A call-argument splat does not introduce a binding scope. Replay its
        # operand under the current lexical bindings, as for an explicit block argument.
        walk_proc_expression(node_for(operand_ref), "CallArgumentSplat binding: ")
      when .call_with_block?
        if method_body_brace_route?(node)
          walk_method_body_brace_call_block(node)
        else
          walk_call_with_block(node)
        end
      when .call?
        validate_command_regex_argument_binding!(node)
        if multi_assignment_rhs_local_candidate?(node)
          validate_implicit_name!(node, "Multi-assignment binding: ")
        elsif node.call_form == CallForm::Implicit && projected_method_body_brace_name?(node.name)
          validate_implicit_name!(node, "MethodBody brace CallWithBlock binding: ")
        else
          node.children.each { |child| walk_source(node_for(child)) }
        end
      when .exception_handler?
        if block_index = @active_call_block_index
          walk_proc_exception_handler(node, "CallWithBlock binding: ")
        elsif active_method_body_brace_projection?
          unless authenticated_exception_handler?(node)
            raise ArgumentError.new("MethodBody brace CallWithBlock binding: exception handler owner is not admitted")
          end
          walk_method_exception_handler(node)
        else
          node.children.each { |child| walk_source(node_for(child)) }
        end
      when .block?
        with_copied_bindings do
          node.children.each { |child| walk_source(node_for(child)) }
        end
      else
        node.children.each { |child| walk_source(node_for(child)) }
      end
    end

    private def process_source_multi_assignment(assignment : SyntaxNode) : Nil
      unless @function_depth == 0 && (@method_depth > 0 || @nominal_depth == 0)
        raise ArgumentError.new("MultiAssign has no admitted lexical binding owner")
      end

      layout = assignment.multi_assignment_layout ||
               raise ArgumentError.new("MultiAssign requires layout metadata")
      target_count = layout.target_count
      unless target_count >= 2 && assignment.children.size > target_count
        raise ArgumentError.new("MultiAssign has an invalid target/value split")
      end

      value_count = assignment.children.size - target_count
      unless value_count == 1 || value_count == target_count
        raise ArgumentError.new("MultiAssign has an unsupported RHS count")
      end

      target_names = Array(String?).new(target_count) do |index|
        multi_assignment_local_name!(node_for(assignment.children[index]))
      end
      last_name = target_names.last
      last_target = node_for(assignment.children[target_count - 1])
      first_value = node_for(assignment.children[target_count])
      if last_name
        previous = @bindings[last_name]?
        if previous == ProcLiteralBindingState::Initializing
          raise ArgumentError.new("Multi-assignment binding: local #{last_name} is still initializing")
        end
        @bindings[last_name] = ProcLiteralBindingState::Initializing if previous.nil?
      end

      if last_target.kind.instance_variable? && file_root_scope?
        with_empty_bindings { walk_multi_assignment_rhs(first_value) }
      else
        walk_multi_assignment_rhs(first_value)
      end
      @bindings[last_name] = ProcLiteralBindingState::Bound if last_name

      (target_count + 1...assignment.children.size).each do |index|
        walk_multi_assignment_rhs(node_for(assignment.children[index]))
      end
      target_names[0...-1].compact.each do |name|
        @bindings[name] = ProcLiteralBindingState::Bound
      end
    end

    private def walk_nominal_body(body : SyntaxNode) : Nil
      return unless body.kind.nominal_body?

      outer_rhs_depth = @multi_assignment_rhs_depth
      @multi_assignment_rhs_depth = 0
      @nominal_depth += 1
      begin
        body.children.each { |child| walk_nominal_member(node_for(child)) }
      ensure
        @nominal_depth -= 1
        @multi_assignment_rhs_depth = outer_rhs_depth
      end
    end

    private def walk_nominal_member(member : SyntaxNode) : Nil
      case member.kind
      when .module_def?, .class_def?
        walk_nominal_body(last_child(member))
      when .nominal_body?
        walk_nominal_body(member)
      when .visibility_modifier?
        member.children.each { |child| walk_nominal_member(node_for(child)) }
      when .method_def?
        walk_method(member)
      when .assign?
        walk_source_assignment(member)
      when .op_assign?
        walk_source_op_assignment(member)
      when .call?
        validate_command_regex_argument_binding!(member)
        case member.call_form
        when CallForm::NominalProperty
          walk_property_arguments(member)
        when CallForm::ImplicitArguments
          walk_implicit_argument_type_slots(member)
        else
          walk_source(member)
        end
      when .type_declaration?
        walk_type_declaration_initializer(member)
      when .type_alias?
        walk_proc_type_syntax(last_child(member), "TypeAlias binding: ")
      when .class_variable?, .instance_variable?, .enum_def?
        # Declaration-owned names/types are not lexical value reads.
      else
        walk_source(member)
      end
    end

    private def walk_source_assignment(assignment : SyntaxNode) : Nil
      return unless assignment.children.size == 2
      target = node_for(assignment.children.first)
      value = node_for(assignment.children.last)

      case target.kind
      when .var?
        process_source_local_assignment(target, value)
      when .path?
        with_empty_bindings { walk_source(value) }
      when .class_variable?
        if @method_depth == 0 && @function_depth == 0
          with_empty_bindings { walk_source(value) }
        else
          walk_source(value)
        end
      when .instance_variable?
        if @method_depth == 0 && @function_depth == 0
          with_isolated_instance_variable_assignment_bindings { walk_source(value) }
        else
          walk_source(value)
        end
      else
        walk_source(value)
      end
    end

    private def walk_source_op_assignment(assignment : SyntaxNode) : Nil
      return unless assignment.children.size == 2
      # Plain ClassVariable OpAssign keeps the parser's existing scope rule.
      walk_source(node_for(assignment.children.last))
    end

    private def process_source_local_assignment(target : SyntaxNode, value : SyntaxNode) : Nil
      name = target.name
      return unless name && name != "_"
      previous = @bindings[name]?
      @bindings[name] = initial_binding_state(value) if previous.nil?
      walk_source(value)
      @bindings[name] = ProcLiteralBindingState::Bound
    end

    # The type of an uninitialized value already sees the new local.
    private def initial_binding_state(value : SyntaxNode) : ProcLiteralBindingState
      value.kind.uninitialized_value? ? ProcLiteralBindingState::Bound : ProcLiteralBindingState::Initializing
    end

    private def walk_typed_local_declaration(declaration : SyntaxNode) : Nil
      return unless declaration.children.size.in?(2, 3)
      target = node_for(declaration.children[0])
      name = target.name
      return unless target.kind.var? && name && name != "_"

      previous = @bindings[name]?
      raise ArgumentError.new("Typed local binding: local #{name} is still initializing") if previous == ProcLiteralBindingState::Initializing

      walk_proc_type_syntax(node_for(declaration.children[1]), "Typed local binding: ")

      if declaration.children.size == 3
        # The initializer is evaluated before a fresh binding is installed.
        # An earlier binding remains visible while a same-name declaration is
        # checked, matching the parser's Var/Call classification.
        walk_source(node_for(declaration.children[2]))
      end

      unless direct_argument_value_root?(target) || declaration.children.size == 2 && previous == ProcLiteralBindingState::Bound
        @bindings[name] = ProcLiteralBindingState::Bound
      end
    end

    private def walk_type_declaration_initializer(declaration : SyntaxNode) : Nil
      return unless declaration.children.size.in?(2, 3)

      walk_proc_type_syntax(node_for(declaration.children[1]), "TypeDeclaration binding: ")
      walk_source(node_for(declaration.children[2])) if declaration.children.size == 3
    end

    private def walk_implicit_argument_type_slots(call : SyntaxNode) : Nil
      call.children.each do |argument_ref|
        argument = node_for(argument_ref)
        if argument.kind.type_declaration? && argument.children.size >= 2
          walk_proc_type_syntax(node_for(argument.children[1]), "Implicit argument type binding: ")
        end
      end
    end

    private def walk_proc_type_syntax(
      node : SyntaxNode,
      diagnostic_prefix : String = "Proc body binding: ",
    ) : Nil
      case node.kind
      when .type_of?
        walk_proc_expression(node, diagnostic_prefix)
      when .nilable_type?, .static_array_type?, .union_type?, .grouped_type?, .tuple_type?, .named_type_argument?, .proc_type?, .proc_type_inputs?
        node.children.each { |child| walk_proc_type_syntax(node_for(child), diagnostic_prefix) }
      when .generic_type?
        node.children.skip(1).each { |child| walk_proc_type_syntax(node_for(child), diagnostic_prefix) }
      end
    end

    private def walk_property_arguments(call : SyntaxNode) : Nil
      call.children.each do |ref|
        argument = node_for(ref)
        if argument.kind.assign?
          walk_source_assignment(argument)
        elsif argument.kind.type_declaration?
          walk_type_declaration_initializer(argument)
        end
      end
    end

    private def walk_method(method : SyntaxNode) : Nil
      outer = @bindings
      outer_projection = @active_method_body_brace_parameter_names
      outer_call_block_index = @active_call_block_index
      outer_rhs_depth = @multi_assignment_rhs_depth
      @bindings = {} of String => ProcLiteralBindingState
      @multi_assignment_rhs_depth = 0
      @active_method_body_brace_parameter_names = @method_body_brace_parameter_names[method.ref.index.to_i32]?
      @active_call_block_index = nil
      @method_depth += 1
      begin
        signature = method.children.find { |ref| node_for(ref).kind.method_signature? }
        if signature
          signature_node = node_for(signature.not_nil!)
          signature_node.children.each do |parameter_ref|
            formal = node_for(parameter_ref)
            parameter = if formal.kind.method_splat_parameter?
                          node_for(formal.children.first)
                        else
                          formal
                        end
            case parameter.kind
            when .method_parameter?, .instance_variable_parameter?, .method_block_parameter?
              restriction = parameter.children.find do |child|
                !node_for(child).kind.parameter_default?
              end
              if restriction
                restriction_node = node_for(restriction.not_nil!)
                if type_syntax_kind?(restriction_node.kind)
                  walk_proc_type_syntax(restriction_node, "Method signature binding: ")
                end
              end
              default = parameter.children.find { |child| node_for(child).kind.parameter_default? }
              walk_source(node_for(node_for(default.not_nil!).children.first)) if default
              bind_parameter(parameter.name)
            end
          end
          signature_node.children.each do |child_ref|
            child = node_for(child_ref)
            if !child.kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::InstanceVariableParameter,
                 SyntaxNodeKind::MethodSplatParameter, SyntaxNodeKind::MethodBlockParameter,
                 SyntaxNodeKind::MethodKeywordSeparator) && type_syntax_kind?(child.kind)
              walk_proc_type_syntax(child, "Method signature binding: ")
            end
          end
        end
        method.children.each do |child_ref|
          child = node_for(child_ref)
          walk_source(child) if child.kind.method_body?
        end
      ensure
        @method_depth -= 1
        @bindings = outer
        @multi_assignment_rhs_depth = outer_rhs_depth
        @active_method_body_brace_parameter_names = outer_projection
        @active_call_block_index = outer_call_block_index
      end
    end

    private def walk_function(function : SyntaxNode) : Nil
      outer = @bindings
      outer_projection = @active_method_body_brace_parameter_names
      outer_call_block_index = @active_call_block_index
      outer_rhs_depth = @multi_assignment_rhs_depth
      @bindings = {} of String => ProcLiteralBindingState
      @multi_assignment_rhs_depth = 0
      @active_method_body_brace_parameter_names = nil
      @active_call_block_index = nil
      @function_depth += 1
      begin
        signature = function.children.first?
        if signature
          signature_node = node_for(signature)
          signature_node.children.each do |parameter_ref|
            parameter = node_for(parameter_ref)
            if parameter.kind.parameter?
              if type = parameter.children.first?
                walk_proc_type_syntax(node_for(type), "Function signature binding: ")
              end
              bind_parameter(parameter.name)
            end
          end
          if result_type = signature_node.children.last?
            result = node_for(result_type)
            walk_proc_type_syntax(result, "Function signature binding: ") if type_syntax_kind?(result.kind)
          end
        end
        body_ref = function.children.last?
        walk_source(node_for(body_ref)) if body_ref
      ensure
        @function_depth -= 1
        @bindings = outer
        @multi_assignment_rhs_depth = outer_rhs_depth
        @active_method_body_brace_parameter_names = outer_projection
        @active_call_block_index = outer_call_block_index
      end
    end

    private def walk_method_body_brace_call_block(call_block : SyntaxNode) : Nil
      walk_proc_call_with_block(
        call_block,
        "MethodBody brace CallWithBlock binding: "
      )
    end

    private def walk_method_exception_handler(handler : SyntaxNode) : Nil
      owner = @exception_handler_owner
      handler_index = handler.ref.index.to_i32
      unless owner && owner.authenticated_handler?(handler_index) && handler.children.size >= 2 &&
             owner.handler_body_expression_edge?(handler_index, 0)
        raise ArgumentError.new("MethodBody brace CallWithBlock binding: exception handler has no admitted source owner")
      end

      walk_source(node_for(handler.children.first))
      handler.children.skip(1).each do |arm_ref|
        arm = node_for(arm_ref)
        case arm.kind
        when .rescue_arm?
          body_slot = rescue_body_slot(arm)
          unless body_slot && owner.handler_body_expression_edge?(arm.ref.index.to_i32, body_slot)
            raise ArgumentError.new("MethodBody brace CallWithBlock binding: RescueArm has no owned body")
          end
          bind_rescue_name!(arm, "MethodBody brace CallWithBlock binding: ")
          walk_source(node_for(arm.children[body_slot]))
        when .exception_else_arm?, .exception_ensure_arm?
          body_ref = arm.children.first?
          unless arm.children.size == 1 && body_ref && owner.handler_body_expression_edge?(arm.ref.index.to_i32, 0)
            raise ArgumentError.new("MethodBody brace CallWithBlock binding: exception clause has no owned body")
          end
          walk_source(node_for(body_ref))
        else
          raise ArgumentError.new("MethodBody brace CallWithBlock binding: unknown exception clause")
        end
      end
    end

    private def callback_block_contains_node?(node_index : Int32, block_index : Int32) : Bool
      return false unless node_index >= 0 && node_index < @parent_index.size &&
                          block_index >= 0 && block_index < @nodes.size && node_index != block_index

      cursor = node_index
      seen = Set(Int32).new
      loop do
        return false unless seen.add?(cursor)
        parent_index = @parent_index[cursor]?
        return false unless parent_index && parent_index >= 0
        return true if parent_index == block_index

        parent = @nodes[parent_index]?
        return false unless parent
        return false if callback_scope_boundary?(parent.kind)
        cursor = parent_index
      end
    end

    private def callback_scope_boundary?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::Block, SyntaxNodeKind::CallWithBlock, SyntaxNodeKind::ProcLiteral,
        SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef, SyntaxNodeKind::MethodDef,
        SyntaxNodeKind::FunctionDef, SyntaxNodeKind::MethodBody, SyntaxNodeKind::FunctionBody)
    end

    private def with_call_block_handler_context(block : SyntaxNode, &body : -> T) : T forall T
      outer = @active_call_block_index
      @active_call_block_index = block.ref.index.to_i32
      begin
        yield
      ensure
        @active_call_block_index = outer
      end
    end

    private def bind_call_block_parameters(block : SyntaxNode) : Nil
      block.block_parameters.each do |parameter|
        parameter.named_leaves.each do |leaf|
          @bindings[leaf.name] = ProcLiteralBindingState::Bound
        end
      end
    end

    private def exception_handler_body_edge?(
      owner : ExceptionHandlerOwnershipValidator,
      parent_index : Int32,
      child_slot : Int32,
      callback_owned : Bool,
    ) : Bool
      if callback_owned || @proc_literal_depth == 0
        owner.handler_body_expression_edge?(parent_index, child_slot)
      else
        owner.proc_body_expression_edge?(parent_index, child_slot)
      end
    end

    private def authenticated_exception_handler?(handler : SyntaxNode) : Bool
      owner = @exception_handler_owner
      !!(owner && owner.authenticated_handler?(handler.ref.index.to_i32))
    end

    private def rescue_body_slot(arm : SyntaxNode) : Int32?
      return nil unless arm.kind.rescue_arm?
      if first = arm.children.first?.try { |ref| @nodes[ref.index.to_i32]? }
        return 1 if first.kind.rescue_type_list? && arm.children.size == 2
      end
      arm.children.size == 1 ? 0 : nil
    end

    private def bind_rescue_name!(arm : SyntaxNode, diagnostic_prefix : String) : Nil
      name = arm.name
      name_span = arm.name_span
      if name.nil? || name_span.nil?
        raise ArgumentError.new("#{diagnostic_prefix}RescueArm binder metadata is incomplete") unless name.nil? && name_span.nil?
        return
      end
      unless name != "_" && @layout.valid_identifier_spelling?(name, allow_suffix: false) &&
             @layout.span_matches?(name_span, name)
        raise ArgumentError.new("#{diagnostic_prefix}RescueArm binder is not source-owned")
      end
      @bindings[name] = ProcLiteralBindingState::Bound
    end

    private def active_method_body_brace_projection? : Bool
      @method_depth > 0 && @function_depth == 0 && !!@active_method_body_brace_parameter_names
    end

    private def projected_method_body_brace_name?(name : String?) : Bool
      return false unless active_method_body_brace_projection?
      !!(name && @active_method_body_brace_parameter_names.try(&.includes?(name)))
    end

    private def method_body_brace_route?(node : SyntaxNode) : Bool
      index = node.ref.index.to_i32
      index >= 0 && index < @method_body_brace_routes.size && @method_body_brace_routes[index]
    end

    private def walk_call_with_block(call : SyntaxNode) : Nil
      unless call.children.size == 2
        raise ArgumentError.new("CallWithBlock binding: wrapper must have one Call and one Block")
      end
      call_node = node_for(call.children[0])
      block = node_for(call.children[1])
      unless call_node.kind.call? && block.kind.block? &&
             @call_block_source_shape_validator.valid_wrapper?(call, call_node, block)
        raise ArgumentError.new("CallWithBlock binding: wrapper is outside the authenticated source form")
      end

      walk_source(call_node)
      with_copied_bindings do
        with_call_block_handler_context(block) do
          bind_call_block_parameters(block)
          block.children.each { |child| walk_source(node_for(child)) }
        end
      end
    end

    private def walk_proc_literal(proc_literal : SyntaxNode) : Nil
      body_ref = proc_literal.children.last?
      return unless body_ref
      body = node_for(body_ref)
      return unless body.kind.proc_literal_body?

      outer = @bindings
      outer_call_block_index = @active_call_block_index
      @bindings = @bindings.dup
      @active_call_block_index = nil
      @proc_literal_depth += 1
      begin
        proc_literal.children[1...-1].each do |parameter_ref|
          parameter = node_for(parameter_ref)
          if parameter.kind.proc_literal_parameter?
            walk_proc_type_syntax(node_for(parameter.children.first), "Proc parameter binding: ")
            @bindings[parameter.name.not_nil!] = ProcLiteralBindingState::Bound
          end
        end
        body.children.each { |statement_ref| walk_proc_statement(node_for(statement_ref)) }
      ensure
        @proc_literal_depth -= 1
        @bindings = outer
        @active_call_block_index = outer_call_block_index
      end
    end

    private def walk_proc_statement(
      statement : SyntaxNode,
      diagnostic_prefix : String = "Proc body binding: ",
    ) : Nil
      case statement.kind
      when .assign?
        target = statement.children.first?.try { |ref| node_for(ref) }
        if target && target.kind.var?
          process_proc_assignment(statement, diagnostic_prefix)
        elsif value_ref = statement.children.last?
          # Instance/class/constant writes do not introduce a local binding;
          # still inspect their value in the current ordered scope.
          walk_proc_expression(node_for(value_ref), diagnostic_prefix)
        end
      when .expressions?
        statement.children.each { |child| walk_proc_statement(node_for(child), diagnostic_prefix) }
      when .if?, .unless?
        walk_proc_if_control(statement, diagnostic_prefix)
      when .while?, .until?
        if statement.children.size == 2 && @prefix_loop_source_shape_validator.valid_loop?(statement)
          walk_proc_expression(node_for(statement.children[0]), diagnostic_prefix)
          walk_proc_statement(node_for(statement.children[1]), diagnostic_prefix)
        else
          walk_proc_expression(statement, diagnostic_prefix)
        end
      when .return?, .break?, .next?
        statement.children.each { |child| walk_proc_statement(node_for(child), diagnostic_prefix) }
      when .exception_handler?
        walk_proc_exception_handler(statement, diagnostic_prefix)
      else
        walk_proc_expression(statement, diagnostic_prefix)
      end
    end

    private def process_proc_assignment(
      assignment : SyntaxNode,
      diagnostic_prefix : String = "Proc body binding: ",
    ) : Nil
      unless assignment.children.size == 2
        raise ArgumentError.new("#{diagnostic_prefix}local assignment must have target and value slots")
      end
      target = node_for(assignment.children.first)
      value = node_for(assignment.children.last)
      name = local_name!(target, diagnostic_prefix)
      previous = @bindings[name]?
      if previous == ProcLiteralBindingState::Initializing
        raise ArgumentError.new("#{diagnostic_prefix}local #{name} is still initializing")
      end

      @bindings[name] = initial_binding_state(value) if previous.nil?
      if value.kind.exception_handler?
        walk_proc_exception_handler(value, diagnostic_prefix)
      else
        walk_proc_expression(value, diagnostic_prefix)
      end
      @bindings[name] = ProcLiteralBindingState::Bound
    end

    private def walk_proc_exception_handler(
      handler : SyntaxNode,
      diagnostic_prefix : String = "Proc body binding: ",
    ) : Nil
      owner = @exception_handler_owner
      handler_index = handler.ref.index.to_i32
      callback_block_index = @active_call_block_index
      callback_owned = false
      if block_index = callback_block_index
        unless callback_block_contains_node?(handler_index, block_index)
          raise ArgumentError.new("#{diagnostic_prefix}exception handler is outside its authenticated callback Block")
        end
        callback_owned = true
      end
      unless owner && owner.authenticated_handler?(handler_index) && handler.children.size >= 2
        raise ArgumentError.new("#{diagnostic_prefix}exception handler has no exact Proc body owner")
      end
      unless exception_handler_body_edge?(owner, handler_index, 0, callback_owned)
        message = callback_owned ? "exception handler has no exact callback Block body owner" : "exception handler has no exact Proc body owner"
        raise ArgumentError.new("#{diagnostic_prefix}#{message}")
      end

      walk_proc_handler_body(node_for(handler.children.first), diagnostic_prefix)
      handler.children.skip(1).each do |arm_ref|
        arm = node_for(arm_ref)
        case arm.kind
        when .rescue_arm?
          body_slot = rescue_body_slot(arm)
          unless body_slot && exception_handler_body_edge?(owner, arm.ref.index.to_i32, body_slot, callback_owned)
            raise ArgumentError.new("#{diagnostic_prefix}RescueArm has no owned body")
          end
          bind_rescue_name!(arm, diagnostic_prefix)
          walk_proc_handler_body(node_for(arm.children[body_slot]), diagnostic_prefix)
        when .exception_else_arm?, .exception_ensure_arm?
          body_ref = arm.children.first?
          unless arm.children.size == 1 && body_ref && exception_handler_body_edge?(owner, arm.ref.index.to_i32, 0, callback_owned)
            raise ArgumentError.new("#{diagnostic_prefix}exception clause has no owned body")
          end
          walk_proc_handler_body(node_for(body_ref), diagnostic_prefix)
        else
          raise ArgumentError.new("#{diagnostic_prefix}unknown exception clause")
        end
      end
    end

    private def walk_proc_handler_body(
      body : SyntaxNode,
      diagnostic_prefix : String = "Proc body binding: ",
    ) : Nil
      return if body.kind.nop? && body.children.empty?
      if body.kind.expressions?
        body.children.each { |child| walk_proc_statement(node_for(child), diagnostic_prefix) }
      elsif body.kind.assign?
        walk_proc_statement(body, diagnostic_prefix)
      else
        walk_proc_expression(body, diagnostic_prefix)
      end
    end

    private def walk_proc_expression(
      node : SyntaxNode,
      diagnostic_prefix : String = "Proc body binding: ",
    ) : Nil
      case node.kind
      when .var?
        validate_local_read!(node, diagnostic_prefix) unless @macro_name_mode_depth > 0
      when .out_argument?
        bind_out_argument(node)
      when .uninitialized_value?
        walk_proc_type_syntax(last_child(node), diagnostic_prefix)
      when .call?
        validate_command_regex_argument_binding!(node, diagnostic_prefix)
        if node.call_form == CallForm::Implicit
          validate_implicit_name!(node, diagnostic_prefix)
        else
          node.children.each { |child| walk_proc_expression(node_for(child), diagnostic_prefix) }
        end
      when .assign?
        walk_proc_statement(node, diagnostic_prefix)
      when .multi_assign?
        process_source_multi_assignment(node)
      when .call_with_block?
        walk_proc_call_with_block(node, diagnostic_prefix)
      when .proc_literal?
        walk_proc_literal(node)
      when .case?
        if node.value == "match"
          walk_match_case(node) { |child| walk_proc_expression(child, diagnostic_prefix) }
        else
          node.children.each { |child| walk_proc_expression(node_for(child), diagnostic_prefix) }
        end
      when .type_of?
        with_copied_bindings do
          node.children.each { |child| walk_proc_expression(node_for(child), diagnostic_prefix) }
        end
      when .custom_collection_literal?
        unless node.children.size == 2
          raise ArgumentError.new("#{diagnostic_prefix}CustomCollectionLiteral requires type head and brace body")
        end
        walk_proc_type_syntax(node_for(node.children[0]), diagnostic_prefix)
        walk_proc_expression(node_for(node.children[1]), diagnostic_prefix)
      when .nilable_type?, .static_array_type?, .generic_type?, .union_type?, .grouped_type?, .tuple_type?, .named_type_argument?, .proc_type?, .proc_type_inputs?
        walk_proc_type_syntax(node, diagnostic_prefix)
      when .if?, .unless?
        walk_proc_if_control(node, diagnostic_prefix)
      when .typed_local_declaration?
        walk_proc_typed_local_declaration(node, diagnostic_prefix)
      when .type_declaration?
        walk_type_declaration_initializer(node)
      when .type_alias?
        walk_proc_type_syntax(last_child(node), diagnostic_prefix)
      when .exception_handler?
        walk_proc_exception_handler(node, diagnostic_prefix)
      when .begin_expression?
        walk_proc_begin_expression(node, diagnostic_prefix)
      when .path?, .type_parameter?, .type_parameter_list?, .forall_type_parameter_list?
        # Type operands are not lexical value reads.
      else
        node.children.each { |child| walk_proc_expression(node_for(child), diagnostic_prefix) }
      end
    end

    # `out name` introduces the local at the argument; it is not a read of it.
    private def bind_out_argument(node : SyntaxNode) : Nil
      target = first_child(node)
      return unless target.kind.var? && (name = target.name)

      @bindings[name] = ProcLiteralBindingState::Bound
    end

    private def walk_proc_if_control(
      control : SyntaxNode,
      diagnostic_prefix : String,
    ) : Nil
      unless control.children.size == 3
        raise ArgumentError.new("#{diagnostic_prefix}If/Unless requires condition and both branch slots")
      end

      children = control.children.map { |ref| node_for(ref) }
      if SyntaxNodeExpressionValidator.postfix_control_node?(control, children)
        authenticate_postfix_control!(control, diagnostic_prefix)
        walk_proc_statement(children[1], diagnostic_prefix)
        walk_proc_expression(children[0], diagnostic_prefix)
        walk_proc_statement(children[2], diagnostic_prefix)
      else
        walk_proc_expression(children[0], diagnostic_prefix)
        walk_proc_statement(children[1], diagnostic_prefix)
        walk_proc_statement(children[2], diagnostic_prefix)
      end
    end

    private def with_match_pattern_bindings(names : Array(String), &block : -> T) : T forall T
      return yield if names.empty?
      with_copied_bindings do
        names.each { |name| @bindings[name] = ProcLiteralBindingState::Bound }
        yield
      end
    end

    private def walk_proc_typed_local_declaration(
      declaration : SyntaxNode,
      diagnostic_prefix : String,
    ) : Nil
      unless declaration.children.size.in?(2, 3)
        raise ArgumentError.new("#{diagnostic_prefix}TypedLocalDeclaration has an invalid child layout")
      end

      target = node_for(declaration.children[0])
      name = local_name!(target, diagnostic_prefix)
      previous = @bindings[name]?
      if previous == ProcLiteralBindingState::Initializing
        raise ArgumentError.new("#{diagnostic_prefix}local #{name} is still initializing")
      end

      walk_proc_type_syntax(node_for(declaration.children[1]), diagnostic_prefix)

      if declaration.children.size == 3
        walk_proc_expression(node_for(declaration.children[2]), diagnostic_prefix)
      end

      unless direct_argument_value_root?(target) || declaration.children.size == 2 && previous == ProcLiteralBindingState::Bound
        @bindings[name] = ProcLiteralBindingState::Bound
      end
    end

    private def authenticate_postfix_control!(control : SyntaxNode, diagnostic_prefix : String) : Nil
      unless @postfix_control_source_edges.valid?(control.ref.index.to_i32, @parent_index) ||
             @postfix_control_source_edges.valid_after_consumed_body_delimiter?(control.ref.index.to_i32, @parent_index)
        raise ArgumentError.new("#{diagnostic_prefix}postfix If/Unless is not source-authenticated")
      end
    end

    private def direct_argument_value_root?(target : SyntaxNode) : Bool
      @argument_value_roots.includes_source_start?(target.span.start_byte)
    end

    private def type_syntax_kind?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType, SyntaxNodeKind::NilableType,
        SyntaxNodeKind::GroupedType, SyntaxNodeKind::UnionType, SyntaxNodeKind::TupleType, SyntaxNodeKind::ProcType,
        SyntaxNodeKind::ProcTypeInputs, SyntaxNodeKind::TypeOf)
    end

    private def build_parent_index : Array(Int32)
      parents = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent_index|
        node.children.each do |child|
          child_index = child.index.to_i32
          parents[child_index] = parent_index.to_i32 if child_index >= 0 && child_index < parents.size
        end
      end
      parents
    end

    private def walk_proc_begin_expression(
      begin_node : SyntaxNode,
      diagnostic_prefix : String = "Proc body binding: ",
    ) : Nil
      owner = @exception_handler_owner
      begin_index = begin_node.ref.index.to_i32
      body_ref = begin_node.children.first?
      unless owner && begin_node.kind.begin_expression? && begin_node.children.size == 1 && body_ref &&
             owner.authenticated_begin_expression?(begin_index)
        raise ArgumentError.new("#{diagnostic_prefix}BeginExpression has no exact Proc expression owner")
      end

      if block_index = @active_call_block_index
        unless callback_block_contains_node?(begin_index, block_index)
          raise ArgumentError.new("#{diagnostic_prefix}BeginExpression is outside its authenticated callback Block")
        end
      elsif @proc_literal_depth > 0 && !owner.proc_body_begin_expression?(begin_index)
        raise ArgumentError.new("#{diagnostic_prefix}BeginExpression has no exact Proc expression owner")
      end

      walk_proc_handler_body(node_for(body_ref), diagnostic_prefix)
    end

    private def walk_proc_call_with_block(
      call_block : SyntaxNode,
      diagnostic_prefix : String = "Proc body binding: ",
    ) : Nil
      unless call_block.children.size == 2
        raise ArgumentError.new("#{diagnostic_prefix}CallWithBlock must have one Call and one Block")
      end
      call = node_for(call_block.children[0])
      block = node_for(call_block.children[1])
      unless call.kind.call? && block.kind.block? &&
             @call_block_source_shape_validator.valid_wrapper?(call_block, call, block)
        raise ArgumentError.new("#{diagnostic_prefix}CallWithBlock children are outside the admitted brace form")
      end

      # Receiver and positional arguments are evaluated before the block's
      # parameter scope is installed.
      validate_command_regex_argument_binding!(call, diagnostic_prefix)
      call.children.each { |child| walk_proc_expression(node_for(child), diagnostic_prefix) }

      outer = @bindings
      @bindings = @bindings.dup
      begin
        with_call_block_handler_context(block) do
          bind_call_block_parameters(block)
          block.children.each { |child| walk_proc_statement(node_for(child), diagnostic_prefix) }
        end
      ensure
        @bindings = outer
      end
    end

    private def validate_local_read!(node : SyntaxNode, diagnostic_prefix : String = "Proc body binding: ") : Nil
      return if node.name == "self" && @layout.span_matches?(node.span, "self")

      name = local_name!(node, diagnostic_prefix)
      case @bindings[name]?
      when ProcLiteralBindingState::Bound
        # A source-owned Var exactly records a binding available at this point.
      when ProcLiteralBindingState::Initializing
        raise ArgumentError.new("#{diagnostic_prefix}Var read of #{name} while initializing")
      else
        raise ArgumentError.new("#{diagnostic_prefix}Var read of unbound local #{name}")
      end
    end

    private def validate_implicit_name!(node : SyntaxNode, diagnostic_prefix : String = "Proc body binding: ") : Nil
      name = node.name
      name_span = node.name_span
      # `super` never names a local. ParenthesizedSuperOwnerFact checks its token.
      unless name && name_span && node.children.empty? && name != "_" &&
             (name == "super" || ContextualNameGrammar.local_binding_name?(name)) &&
             @layout.valid_identifier_spelling?(name) &&
             @layout.span_matches?(name_span, name) && @layout.span_matches?(node.span, name)
        raise ArgumentError.new("#{diagnostic_prefix}implicit Call name is not source-owned")
      end

      case @bindings[name]?
      when ProcLiteralBindingState::Bound
        raise ArgumentError.new("#{diagnostic_prefix}implicit Call for bound local #{name} must be a Var")
      when ProcLiteralBindingState::Initializing
        raise ArgumentError.new("#{diagnostic_prefix}local #{name} is still initializing")
      else
        # An unbound bare name is the source representation of an implicit call.
      end
    end

    private def validate_command_regex_argument_binding!(
      call : SyntaxNode,
      diagnostic_prefix : String = "Proc body binding: ",
    ) : Nil
      return if @macro_name_mode_depth > 0 || call.call_form != CallForm::ImplicitArguments
      first_argument = call.children.first?
      return unless first_argument

      regex = node_for(first_argument)
      return unless regex.kind.regex_literal? && regex.span.start_byte < @revision.byte_size &&
                    @revision.byte_at(regex.span.start_byte) == '/'.ord.to_u8

      name = call.name
      name_span = call.name_span
      unless name && name_span && name != "_" && @layout.valid_identifier_spelling?(name) &&
             @layout.span_matches?(name_span, name) && call.span.start_byte == name_span.start_byte &&
             name_span.end_byte <= regex.span.start_byte
        raise ArgumentError.new("#{diagnostic_prefix}command regex call head is not source-owned")
      end

      return unless ContextualNameGrammar.local_binding_name?(name) &&
                    !name.ends_with?('?') && !name.ends_with?('!')

      case @bindings[name]?
      when ProcLiteralBindingState::Bound, ProcLiteralBindingState::Initializing
        raise ArgumentError.new("command regex argument follows a bound local")
      end
    end

    private def local_name!(node : SyntaxNode, diagnostic_prefix : String = "Proc body binding: ") : String
      name = node.name
      unless node.kind.var? && node.children.empty? && name && name != "_" && ContextualNameGrammar.local_binding_name?(name) &&
             @layout.valid_identifier_spelling?(name, allow_suffix: false) && @layout.span_matches?(node.span, name)
        raise ArgumentError.new("#{diagnostic_prefix}Var name is not source-owned")
      end
      name
    end

    private def multi_assignment_local_name!(node : SyntaxNode) : String?
      case node.kind
      when .var?
        local_name!(node, "Multi-assignment binding: ")
      when .instance_variable?
        nil
      when .discard_target?
        nil
      else
        raise ArgumentError.new("Multi-assignment binding: target must be a local Var or InstanceVariable")
      end
    end

    private def walk_multi_assignment_rhs(value : SyntaxNode) : Nil
      @multi_assignment_rhs_depth += 1
      begin
        walk_source(value)
      ensure
        @multi_assignment_rhs_depth -= 1
      end
    end

    # The wrapper kind is the immutable tree witness for macro-name mode.
    # Keep this scoped to recursive binding replay; parser contexts remain
    # immutable and do not depend on a ParseSession flag.
    private def with_macro_name_mode(&block : -> T) : T forall T
      previous_depth = @macro_name_mode_depth
      @macro_name_mode_depth = previous_depth + 1
      begin
        yield
      ensure
        @macro_name_mode_depth = previous_depth
      end
    end

    private def multi_assignment_rhs_local_candidate?(node : SyntaxNode) : Bool
      return false unless @multi_assignment_rhs_depth > 0 && node.call_form == CallForm::Implicit && node.children.empty?
      name = node.name
      !!(name && name != "_" && !name.ends_with?('?') && !name.ends_with?('!') &&
        ContextualNameGrammar.local_binding_name?(name))
    end

    private def file_root_scope? : Bool
      @method_depth == 0 && @nominal_depth == 0 && @function_depth == 0
    end

    private def bind_parameter(name : String?) : Nil
      @bindings[name.not_nil!] = ProcLiteralBindingState::Bound if name
    end

    private def with_empty_bindings(&block : -> T) : T forall T
      outer = @bindings
      @bindings = {} of String => ProcLiteralBindingState
      begin
        yield
      ensure
        @bindings = outer
      end
    end

    private def with_isolated_instance_variable_assignment_bindings(&block : -> T) : T forall T
      outer = @bindings
      @bindings = {} of String => ProcLiteralBindingState
      outer.each do |name, state|
        @bindings[name] = state if state == ProcLiteralBindingState::Initializing
      end
      begin
        yield
      ensure
        @bindings = outer
      end
    end

    private def with_copied_bindings(&block : -> T) : T forall T
      outer = @bindings
      @bindings = @bindings.dup
      begin
        yield
      ensure
        @bindings = outer
      end
    end

    private def first_child(node : SyntaxNode) : SyntaxNode
      node_for(node.children.first? || raise ArgumentError.new("Proc body binding requires the first child"))
    end

    private def last_child(node : SyntaxNode) : SyntaxNode
      node_for(node.children.last? || raise ArgumentError.new("Proc body binding requires the last child"))
    end

    private def node_for(ref : NodeRef) : SyntaxNode
      @nodes[ref.index.to_i32]
    end
  end
end
