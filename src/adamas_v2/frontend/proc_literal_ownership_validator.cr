module AdamasV2
  # Authenticates the expression-parent path from a ProcLiteral to one of the
  # existing source-owned root or method-body owners.
  private class ProcLiteralOwnershipValidator
    @layout : SyntaxSourceLayout
    @call_block_source_shape_validator : CallBlockSourceShapeValidator
    @exception_handler_owner : ExceptionHandlerOwnershipValidator?
    @brace_call_block_routes : Array(Bool)
    @common_call_block_routes : Array(Bool)
    @postfix_control_source_edges : PostfixControlSourceEdgeFact
    @owner_parent_index : Array(Int32)
    @owner_parent_slot : Array(Int32)

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @exception_handler_owner : ExceptionHandlerOwnershipValidator? = nil,
      @brace_call_block_routes : Array(Bool) = [] of Bool,
      call_block_source_shape_validator : CallBlockSourceShapeValidator? = nil,
      common_call_block_routes : Array(Bool) = [] of Bool,
      *,
      @language_profile : SourceLanguageProfile = SourceLanguageProfile::Crystal,
      source_layout : SyntaxSourceLayout? = nil,
    )
      @layout = source_layout || SyntaxSourceLayout.new(@revision, @nodes, language_profile: @language_profile)
      @postfix_control_source_edges = PostfixControlSourceEdgeFact.new(@nodes, @layout)
      @call_block_source_shape_validator = call_block_source_shape_validator ||
                                           CallBlockSourceShapeValidator.new(@revision, @layout, @nodes)
      @common_call_block_routes = common_call_block_routes.dup
      @owner_parent_index = [] of Int32
      @owner_parent_slot = [] of Int32
    end

    # ParseSession calls this before publishing an arena. Malformed topology or
    # an unadmitted Proc owner returns the first ProcLiteral for tree-free
    # UnsupportedSyntax reporting.
    def first_unadmitted : SyntaxNode?
      first_related = @nodes.find { |node| proc_literal_node?(node) }
      return nil unless first_related
      return first_related unless valid_tree_routes?

      parents, slots = build_parent_routes
      @owner_parent_index = parents
      @owner_parent_slot = slots
      @nodes.each_with_index do |node, index|
        case node.kind
        when .proc_literal?
          return node unless valid_proc_children?(node) && admitted_owner?(index.to_i32, parents, slots)
        when .proc_literal_arrow?, .proc_literal_parameter?, .proc_literal_body?
          return node unless valid_helper_owner?(index.to_i32, parents, slots)
        end
      end
      nil
    end

    # SyntaxTreeValidator calls this after all refs, source spans, parent
    # counts, reachability, and node shapes have been validated.
    def validate_ownership!(parent_index : Array(Int32)) : Nil
      unless parent_index.size == @nodes.size && valid_tree_routes?
        raise ArgumentError.new("ProcLiteral ownership requires a complete syntax tree")
      end
      parents, slots = build_parent_routes
      unless parent_index == parents
        raise ArgumentError.new("ProcLiteral ownership parent routes must match the syntax arena")
      end
      @owner_parent_index = parents
      @owner_parent_slot = slots
      @nodes.each_with_index do |node, index|
        case node.kind
        when .proc_literal?
          unless valid_proc_children?(node) && admitted_owner?(index.to_i32, parent_index, slots)
            raise ArgumentError.new("ProcLiteral is outside an admitted expression owner")
          end
        when .proc_literal_arrow?, .proc_literal_parameter?, .proc_literal_body?
          unless valid_helper_owner?(index.to_i32, parent_index, slots)
            raise ArgumentError.new("ProcLiteral helper nodes require their exact ProcLiteral parent and slot")
          end
        end
      end
    end

    private def proc_literal_node?(node : SyntaxNode) : Bool
      node.kind.in?(SyntaxNodeKind::ProcLiteral, SyntaxNodeKind::ProcLiteralArrow,
        SyntaxNodeKind::ProcLiteralParameter, SyntaxNodeKind::ProcLiteralBody)
    end

    private def valid_helper_owner?(index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      return false if index < 0 || index >= @nodes.size
      node = @nodes[index]?
      return false unless node && node.kind.in?(SyntaxNodeKind::ProcLiteralArrow,
                            SyntaxNodeKind::ProcLiteralParameter, SyntaxNodeKind::ProcLiteralBody)
      parent_index = parents[index]?
      slot = slots[index]?
      return false unless parent_index && parent_index >= 0 && slot && slot >= 0
      parent = @nodes[parent_index]?
      return false unless parent && parent.kind.proc_literal? && valid_proc_children?(parent)
      refs = parent.children
      return false unless refs[slot]? == node.ref

      case node.kind
      when .proc_literal_arrow?
        slot == 0 && refs.first? == node.ref
      when .proc_literal_parameter?
        slot > 0 && slot < refs.size - 1
      when .proc_literal_body?
        slot == refs.size - 1 && refs.last? == node.ref
      else
        false
      end
    end

    private def valid_tree_routes? : Bool
      return false unless valid_root?

      root_index = @root.index.to_i32
      parent_counts = Array(Int32).new(@nodes.size, 0)
      @nodes.each_with_index do |node, index|
        return false unless node.ref.index == index.to_i64 && node.ref.owner == @root.owner

        node.children.each do |ref|
          return false unless ref.owner == @root.owner && ref.index >= 0 && ref.index < @nodes.size.to_i64
          child_index = ref.index.to_i32
          return false unless @nodes[child_index].ref == ref
          parent_counts[child_index] += 1
          return false if parent_counts[child_index] > 1
        end
      end
      return false unless parent_counts[root_index] == 0 && parent_counts.each_with_index.all? do |count, index|
                            index == root_index || count == 1
                          end

      reachable = Array(Bool).new(@nodes.size, false)
      pending = [root_index]
      until pending.empty?
        index = pending.pop
        next if reachable[index]

        reachable[index] = true
        @nodes[index].children.each { |ref| pending << ref.index.to_i32 }
      end
      reachable.all?
    end

    private def valid_root? : Bool
      return false if @nodes.empty? || @root.index < 0 || @root.index >= @nodes.size.to_i64
      index = @root.index.to_i32
      index == @nodes.size - 1 && @nodes[index].ref == @root
    end

    private def build_parent_routes : Tuple(Array(Int32), Array(Int32))
      parents = Array(Int32).new(@nodes.size, -1)
      slots = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each_with_index do |ref, slot|
          child = ref.index.to_i32
          parents[child] = parent.to_i32
          slots[child] = slot.to_i32
        end
      end
      {parents, slots}
    end

    private def admitted_owner?(index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      return false if index < 0 || index >= @nodes.size

      current_index = index
      remaining = @nodes.size
      while remaining > 0
        current = @nodes[current_index]?
        return false unless current
        return true if current.ref == @root

        parent_index = parents[current_index]?
        slot = slots[current_index]?
        return false unless parent_index && parent_index >= 0 && slot && slot >= 0
        parent = @nodes[parent_index]?
        return false unless parent && parent.children[slot]? == current.ref

        # Assignment is not in the ordinary-expression category because its
        # left edge is a binding target. The shared Assign shape/source
        # validators authenticate the full layout; Proc values may ascend only
        # through the single right-hand value child.
        if parent.kind.assign?
          return false unless parent.children.size == 2 && slot == 1
          current_index = parent_index
          remaining -= 1
          next
        end

        # A typed-local declaration has only one expression-valued edge: its
        # optional initializer. The declaration validator authenticates the
        # target, recursive type, source operator, and exact child spans.
        if parent.kind.typed_local_declaration?
          return false unless parent.children.size == 3 && slot == 2
          current_index = parent_index
          remaining -= 1
          next
        end

        # Match arm bodies are expression owners through their exact
        # WhenBody/WhenArm or ElseArm edges.
        if parent.kind.when_body? || parent.kind.else_arm?
          current_index = parent_index
          remaining -= 1
          next
        end
        if parent.kind.when_arm?
          return false unless slot == 1 && parent.children[1]? == current.ref
          current_index = parent_index
          remaining -= 1
          next
        end
        if parent.kind.case? && (current.kind.when_arm? || current.kind.else_arm?)
          return false unless parent.value == "match" && slot > 0
          current_index = parent_index
          remaining -= 1
          next
        end

        # Root and method body sequences are terminal owners. Nested
        # Expressions sequences are ordinary ordered body edges, so continue
        # through their authenticated parent instead of imposing a direct-body
        # placement rule.
        if parent.kind.expressions?
          return true if parent_index.to_i64 == @root.index || method_body_expressions?(parent_index, parents)
          current_index = parent_index
          remaining -= 1
          next
        end
        return true if parent.kind.nominal_body? && parent.children[slot]? == current.ref
        return true if parent.kind.in?(SyntaxNodeKind::MethodBody, SyntaxNodeKind::FunctionBody) &&
                       direct_method_body_expression?(parent_index, slot, current_index, parents)

        # A Proc nested in another Proc body is authorized by the exact final
        # ProcLiteralBody edge. The enclosing Proc is independently visited by
        # this validator's global node pass, so do not recursively revalidate
        # its body here.
        if parent.kind.proc_literal_body?
          return admitted_proc_literal_body_statement?(parent_index, slot, current, parents, slots)
        end

        # Call-block statements are not owners by themselves. Cross the Block
        # only through its authenticated common CallWithBlock wrapper, then
        # keep walking until the existing expression/root/method owner is
        # reached.
        if parent.kind.block?
          wrapper_index = common_call_block_wrapper_for_statement(
            parent_index, slot, current.ref, parents, slots
          )
          return false unless wrapper_index
          current_index = wrapper_index
          remaining -= 1
          next
        end

        # A nested Proc may also occur in the Call side of an authenticated
        # CallWithBlock expression (for example, a Proc argument before the
        # attached block). Keep the wrapper in the parent chain so its outer
        # expression owner is still authenticated below.
        if parent.kind.call_with_block?
          return false unless slot == 0 && parent.children.first? == current.ref &&
                              authenticated_common_call_block_wrapper?(parent)
          current_index = parent_index
          remaining -= 1
          next
        end

        if parent.kind.named_argument?
          return false unless slot == 0 && parent.children.size == 1 &&
                              parent.children.first? == current.ref &&
                              valid_proc_named_argument_shell?(parent, current)
          current_index = parent_index
          remaining -= 1
          next
        end

        # An explicit block argument owns exactly one operand. Its complete
        # source span and final Call slot are authenticated by the shared
        # BlockArgument shape and owner checks before this tree-level pass.
        if parent.kind.block_argument?
          return false unless slot == 0 && parent.children.size == 1 && parent.children.first? == current.ref
          current_index = parent_index
          remaining -= 1
          next
        end

        if parent.kind.call?
          return false unless valid_proc_call_value_edge?(parent, slot)
          current_index = parent_index
          remaining -= 1
          next
        end

        if parent.kind.return? && slot == 0 && parent.children.size == 1
          current_index = parent_index
          remaining -= 1
          next
        end

        if SyntaxNodeExpressionValidator.ordinary_expression_kind?(parent.kind)
          current_index = parent_index
          remaining -= 1
          next
        end

        return false
      end
      false
    end

    private def valid_proc_call_value_edge?(call : SyntaxNode, slot : Int32) : Bool
      # Call children are source-authenticated receiver/argument/value edges;
      # the CallShape and named-argument validators enforce each form's slots.
      slot >= 0 && slot < call.children.size
    end

    private def admitted_proc_literal_body_statement?(
      body_index : Int32,
      slot : Int32,
      statement : SyntaxNode,
      parents : Array(Int32),
      slots : Array(Int32),
    ) : Bool
      body = @nodes[body_index]?
      return false unless body && body.kind.proc_literal_body? && body.children[slot]? == statement.ref

      proc_index = parents[body_index]?
      proc_slot = slots[body_index]?
      proc_literal = proc_index.try { |value| @nodes[value]? }
      !!(proc_index && proc_index >= 0 && proc_slot && proc_slot >= 0 && proc_literal &&
        proc_literal.kind.proc_literal? && proc_slot == proc_literal.children.size - 1 &&
        proc_literal.children.last? == body.ref)
    end

    private def common_call_block_wrapper_for_statement(
      block_index : Int32,
      slot : Int32,
      statement : NodeRef,
      parents : Array(Int32),
      slots : Array(Int32),
    ) : Int32?
      block = @nodes[block_index]?
      return nil unless block && block.kind.block? && block.children[slot]? == statement

      wrapper_index = parents[block_index]?
      wrapper_slot = slots[block_index]?
      wrapper = wrapper_index.try { |value| @nodes[value]? }
      return nil unless wrapper_index && wrapper_index >= 0 && wrapper_slot == 1 && wrapper &&
                        wrapper.children.last? == block.ref && authenticated_common_call_block_wrapper?(wrapper)

      wrapper_index
    end

    private def method_body_expressions?(expressions_index : Int32, parents : Array(Int32)) : Bool
      method_body_index = parents[expressions_index]?
      return false unless method_body_index && method_body_index >= 0
      method_body = @nodes[method_body_index]?
      expressions = @nodes[expressions_index]?
      return false unless method_body && expressions &&
                          method_body.kind.in?(SyntaxNodeKind::MethodBody, SyntaxNodeKind::FunctionBody) &&
                          method_body.children.size == 1 && method_body.children.first == expressions.ref

      method_def_index = parents[method_body_index]?
      return false unless method_def_index && method_def_index >= 0
      authenticated_method_owner?(method_def_index, parents)
    end

    private def direct_method_body_expression?(
      method_body_index : Int32,
      slot : Int32,
      expression_index : Int32,
      parents : Array(Int32),
    ) : Bool
      method_body = @nodes[method_body_index]?
      expression = @nodes[expression_index]?
      return false unless method_body && expression &&
                          method_body.kind.in?(SyntaxNodeKind::MethodBody, SyntaxNodeKind::FunctionBody) &&
                          method_body.children.size == 1 && slot == 0 &&
                          method_body.children.first == expression.ref
      method_def_index = parents[method_body_index]?
      return false unless method_def_index && method_def_index >= 0
      authenticated_method_owner?(method_def_index, parents)
    end

    private def authenticated_method_owner?(method_index : Int32, parents : Array(Int32)) : Bool
      method = @nodes[method_index]?
      return false unless method && method.kind.in?(SyntaxNodeKind::FunctionDef, SyntaxNodeKind::MethodDef)
      return true if ReturnWhileOwnershipValidator.new(@revision, @nodes, @root, @language_profile, layout: @layout)
                       .valid_root_callable_owner?(method_index, parents)

      return false unless method.kind.method_def?
      ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout).valid?(method_index, parents, true)
    end

    private def valid_proc_children?(node : SyntaxNode) : Bool
      refs = node.children
      return false if refs.size < 2
      return false unless ref_resolves_to_kind?(refs.first, SyntaxNodeKind::ProcLiteralArrow)
      return false unless ref_resolves_to_kind?(refs.last, SyntaxNodeKind::ProcLiteralBody)

      body = resolve_ref(refs.last)
      return false unless body

      names = [] of String
      valid_parameters = refs[1...-1].all? do |ref|
        parameter = resolve_ref(ref)
        next false unless parameter && parameter.kind.proc_literal_parameter? && parameter.children.size == 1

        name = parameter.name
        next false unless name && !names.includes?(name)
        names << name

        restriction = resolve_ref(parameter.children.first)
        next false unless restriction
        case restriction.kind
        when .path?
          valid_path_node?(restriction)
        when .generic_type?, .nilable_type?, .grouped_type?, .union_type?, .tuple_type?, .static_array_type?
          true
        else
          false
        end
      end
      valid_parameters && names.size == refs.size - 2 &&
        body.children.all? { |statement| valid_body_statement_tree?(statement) }
    end

    private def valid_body_statement_tree?(root_ref : NodeRef) : Bool
      node = resolve_ref(root_ref)
      return false unless node
      # LibDef is an opaque statement here. Its complete source and child-role
      # ownership is validated by LibSourceOwnershipValidator before publication.
      return true if node.kind.lib_def?

      if node.kind.assign?
        target_ref = node.children[0]?
        value_ref = node.children[1]?
        return false unless node.children.size == 2 && target_ref && value_ref
        target = resolve_ref(target_ref)
        return false unless target && valid_proc_assignment_target?(target)
        value = resolve_ref(value_ref)
        return false unless value
        return valid_proc_exception_handler_tree?(value) if value.kind.exception_handler?
        valid_proc_body_expression_tree?(value_ref)
      else
        valid_proc_body_expression_tree?(root_ref)
      end
    end

    private def valid_proc_assignment_target?(target : SyntaxNode) : Bool
      if target.kind.var?
        return target.children.empty? && local_name_source_owned?(target, allow_suffix: false)
      end

      target.kind.discard_target? && target.children.empty? && target.name.nil? && target.value.nil? &&
        target.call_form.nil? && target.name_span.nil? && !target.path_is_absolute && !target.is_struct &&
        !target.is_abstract && target.visibility.nil? && target.end_span.nil? && target.integer_literal.nil? &&
        target.block_parameters.empty? && target.header_span.nil? && target.multi_assignment_layout.nil? &&
        target.external_parameter_name.nil? && target.float_literal.nil? && @layout.span_matches?(target.span, "_")
    end

    private def valid_proc_body_expression_tree?(root_ref : NodeRef) : Bool
      node = resolve_ref(root_ref)
      return false unless node
      return valid_proc_exception_handler_tree?(node) if node.kind.exception_handler?
      return valid_proc_begin_expression_tree?(node) if node.kind.begin_expression?

      valid_body_expression_tree?(root_ref)
    end

    private def valid_proc_begin_expression_tree?(begin_node : SyntaxNode) : Bool
      owner = @exception_handler_owner
      body = begin_node.children.first?.try { |ref| resolve_ref(ref) }
      !!(owner && begin_node.kind.begin_expression? && begin_node.children.size == 1 && body &&
        owner.authenticated_begin_expression?(begin_node.ref.index.to_i32) &&
        owner.proc_body_begin_expression?(begin_node.ref.index.to_i32) &&
        valid_proc_handler_body_tree?(body, protected_region: false))
    end

    # Explicit handlers are admitted only when their exact source-owned body
    # edge belongs to this validated ProcLiteralBody or a handler nested below it.
    private def valid_proc_exception_handler_tree?(handler : SyntaxNode) : Bool
      owner = @exception_handler_owner
      index = handler.ref.index.to_i32
      return false unless owner && handler.kind.exception_handler? && owner.authenticated_handler?(index)
      return false if handler.children.size < 2 || !owner.proc_body_expression_edge?(index, 0)

      protected_node = resolve_ref(handler.children.first)
      return false unless protected_node && valid_proc_handler_body_tree?(protected_node, protected_region: true)

      handler.children.skip(1).all? do |arm_ref|
        arm = resolve_ref(arm_ref)
        next false unless arm
        case arm.kind
        when .rescue_arm?
          body_slot = proc_rescue_body_slot(arm)
          next false unless body_slot && owner.proc_body_expression_edge?(arm.ref.index.to_i32, body_slot)
          type_list = body_slot == 1 ? resolve_ref(arm.children.first) : nil
          next false if body_slot == 1 && (!type_list || !type_list.kind.rescue_type_list? ||
                        type_list.children.empty? || !type_list.children.all? { |ref| resolve_ref(ref).try { |path| valid_path_node?(path) } == true })
          next false unless proc_rescue_binder_owned?(arm)
          body = resolve_ref(arm.children[body_slot])
          !!(body && valid_proc_handler_body_tree?(body, protected_region: false))
        when .exception_else_arm?, .exception_ensure_arm?
          body = arm.children.size == 1 ? resolve_ref(arm.children.first) : nil
          !!(body && owner.proc_body_expression_edge?(arm.ref.index.to_i32, 0) &&
            valid_proc_handler_body_tree?(body, protected_region: false))
        else
          false
        end
      end
    end

    private def proc_rescue_body_slot(arm : SyntaxNode) : Int32?
      return nil unless arm.kind.rescue_arm?
      if first = arm.children.first?.try { |ref| resolve_ref(ref) }
        return 1 if first.kind.rescue_type_list? && arm.children.size == 2
      end
      arm.children.size == 1 ? 0 : nil
    end

    private def proc_rescue_binder_owned?(arm : SyntaxNode) : Bool
      name = arm.name
      name_span = arm.name_span
      return name.nil? && name_span.nil? if name.nil? || name_span.nil?
      name != "_" && @layout.valid_identifier_spelling?(name, allow_suffix: false) &&
        @layout.span_matches?(name_span, name)
    end

    private def valid_proc_handler_body_tree?(body : SyntaxNode, protected_region : Bool) : Bool
      return body.children.empty? if body.kind.nop?
      statements = [] of SyntaxNode
      if body.kind.expressions?
        body.children.each do |ref|
          statement = resolve_ref(ref)
          return false unless statement
          statements << statement
        end
      else
        statements << body
      end
      statements.all? do |statement|
        if statement.kind.assign?
          valid_body_statement_tree?(statement.ref)
        elsif protected_region
          valid_proc_protected_expression_tree?(statement)
        else
          valid_proc_body_expression_tree?(statement.ref)
        end
      end
    end

    # NamedArgument is admitted only as a direct argument of the exact
    # protected Call. Its independent source owner authenticates keys/order;
    # this validator still closes the value expression family here.
    private def valid_proc_protected_expression_tree?(node : SyntaxNode) : Bool
      return valid_body_expression_tree?(node.ref) unless node.kind.call?
      return valid_body_expression_tree?(node.ref) unless node.children.any? do |ref|
                                                            resolve_ref(ref).try(&.kind.named_argument?) == true
                                                          end

      form = node.call_form
      return false unless form && form.in?(CallForm::ParenthesizedDirect, CallForm::ReceiverParenthesized) &&
                          !node.children.empty?
      node.children.each_with_index.all? do |ref, slot|
        child = resolve_ref(ref)
        next false unless child
        if child.kind.named_argument?
          slot > 0 && valid_proc_named_argument_value?(child)
        else
          valid_body_expression_tree?(ref)
        end
      end
    end

    private def valid_proc_named_argument_value?(argument : SyntaxNode) : Bool
      return false unless argument.children.size == 1 && argument.name && argument.name_span
      value = resolve_ref(argument.children.first)
      !!(value && valid_proc_named_argument_shell?(argument, value) && valid_body_expression_tree?(value.ref))
    end

    private def valid_proc_named_argument_shell?(argument : SyntaxNode, value : SyntaxNode) : Bool
      name = argument.name
      key = argument.name_span
      !!(name && key && @layout.valid_identifier_spelling?(name) && @layout.span_matches?(key, name) &&
        argument.span.start_byte == key.start_byte && argument.span.end_byte == value.span.end_byte &&
        value.span.start_byte > key.end_byte)
    end

    private def admitted_common_call_block?(wrapper : SyntaxNode) : Bool
      return false unless authenticated_common_call_block_wrapper?(wrapper)
      block = resolve_ref(wrapper.children.last)
      !!(block && block.children.all? { |statement| valid_body_statement_tree?(statement) })
    end

    private def authenticated_common_call_block_wrapper?(wrapper : SyntaxNode) : Bool
      index = wrapper.ref.index.to_i32
      return false unless index >= 0 && index < @common_call_block_routes.size &&
                          @common_call_block_routes[index] && wrapper.kind.call_with_block? &&
                          wrapper.children.size == 2
      call = resolve_ref(wrapper.children[0])
      block = resolve_ref(wrapper.children[1])
      return false unless call && block && call.kind.call? && block.kind.block? &&
                          @call_block_source_shape_validator.valid_wrapper?(wrapper, call, block) &&
                          wrapper.children[0] == call.ref && wrapper.children[1] == block.ref

      true
    end

    private def valid_body_expression_tree?(root_ref : NodeRef) : Bool
      root = resolve_ref(root_ref)
      return false unless root && valid_proc_body_expression_root?(root.kind)

      pending = [root_ref]
      until pending.empty?
        ref = pending.pop
        node = resolve_ref(ref)
        return false unless node

        case node.kind
        when .var?
          return false unless node.children.empty? &&
                              (node.name == "self" ? @layout.span_matches?(node.span, "self") : local_name_source_owned?(node, allow_suffix: false))
        when .assign?
          # The shared tree validators authenticate Assign shape, source
          # association, and child layout. Proc ownership reuses its existing
          # local/discard target policy and visits only the RHS as a value.
          return false unless node.children.size == 2
          target = resolve_ref(node.children[0])
          return false unless target && valid_proc_assignment_target?(target)
          pending << node.children[1]
        when .typed_local_declaration?
          # Typed locals are expression atoms in the shared syntax grammar,
          # but only their optional initializer is an expression edge. The
          # declaration/type validators authenticate the target and recursive
          # type slots before this owner walk is published.
          refs = node.children
          return false unless refs.size == 2 || refs.size == 3
          target = resolve_ref(refs[0])
          type = resolve_ref(refs[1])
          return false unless target && target.kind.var? && target.children.empty? &&
                              local_name_source_owned?(target, allow_suffix: false) && type &&
                              type.kind.common_type_root?
          pending << refs[2] if refs.size == 3
        when .uninitialized_value?
          # Only a type follows the word; the type validators authenticate it.
          type = node.children.first?.try { |ref| resolve_ref(ref) }
          return false unless node.children.size == 1 && type && type.kind.common_type_root?
        when .call?
          return false unless admitted_body_call?(node)
          if form = node.call_form
            command_shorthand = form.in?(CallForm::ImplicitArguments, CallForm::ReceiverCommandArguments) &&
                                node.children.last?.try { |ref| resolve_ref(ref).try(&.kind.shorthand_block?) == true } == true
            if node.children.any? { |ref| resolve_ref(ref).try(&.kind.shorthand_block?) == true }
              return false unless command_shorthand
            end
            unless form.in?(CallForm::Implicit, CallForm::ImplicitArguments, CallForm::ParenthesizedDirect,
                     CallForm::Receiver, CallForm::ReceiverParenthesized, CallForm::ReceiverCommandArguments,
                     CallForm::Operator,
                     CallForm::IndexRead, CallForm::IndexReadSafe, CallForm::IndexWrite)
              return false
            end
          else
            return false
          end
          node.children.each { |child| pending << child }
        when .block_argument?
          # A block argument is transparent only in the final explicit-block
          # slot of a Call. The shared shape and owner validators authenticate
          # its source span and operand; confirm the local parent route here
          # before walking the operand as part of this Proc body expression.
          return false unless node.children.size == 1
          node_index = node.ref.index.to_i32
          parent_index = @owner_parent_index[node_index]?
          parent_slot = @owner_parent_slot[node_index]?
          return false unless parent_index && parent_index >= 0 && parent_slot && parent_slot >= 0
          parent = @nodes[parent_index]?
          return false unless parent && parent.kind.call? &&
                              parent.children[parent_slot]? == node.ref &&
                              parent.children.last? == node.ref &&
                              parent.call_form.try(&.in?(CallForm::ParenthesizedDirect,
                                CallForm::ReceiverParenthesized, CallForm::ImplicitArguments,
                                CallForm::ReceiverCommandArguments)) == true
          pending << node.children.first
        when .shorthand_block?
          return false unless valid_proc_command_shorthand_block?(node)
          pending << node.children.first
        when .implicit_block_receiver?
          return false unless node.children.empty? && proc_shorthand_receiver_owned?(node)
        when .return?, .break?, .next?
          # Transfer atoms are syntax expressions here. Their source shape and
          # payload slots are authenticated by the shared validators; semantic
          # target legality remains outside this parser profile.
          return false if node.children.size > 1
          node.children.each { |child| pending << child }
        when .call_with_block?
          return false unless admitted_common_call_block?(node)
          call = resolve_ref(node.children[0])
          return false unless call
          # The shared owner check has already validated each Block child as a
          # statement. Re-walking them as expressions would reject admitted
          # local assignments and bypass their statement-specific authority.
          call.children.each { |child| pending << child }
        when .proc_literal?
          # The global Proc node pass authenticates this literal's child shape,
          # body, and owner exactly once. Treat it as an expression leaf here
          # so enclosing bodies compose without recursively revisiting it.
        when .named_argument?
          return false unless admitted_proc_body_named_argument?(node)
          pending << node.children.first
        when .begin_expression?
          return false unless valid_proc_begin_expression_tree?(node)
        when .exception_handler?
          return false unless valid_proc_exception_handler_tree?(node)
        when .if?, .unless?
          return false unless node.children.size == 3
          if node.end_span
            # Prefix controls own statement/value branches. Their source and
            # chain membership is authenticated by the final tree seal.
            pending << node.children[0]
            true_branch = resolve_ref(node.children[1])
            false_branch = resolve_ref(node.children[2])
            return false unless true_branch && false_branch &&
                                valid_proc_handler_body_tree?(true_branch, protected_region: false) &&
                                valid_proc_handler_body_tree?(false_branch, protected_region: false)
          else
            return false unless @postfix_control_source_edges.valid?(node.ref.index.to_i32, @owner_parent_index)
            # The source fact authenticates the exact postfix form and its empty
            # else Nop. Only the condition and body are expression edges here.
            pending << node.children[0]
            pending << node.children[1]
          end
        when .cast?
          receiver = node.children.first?
          type_ref = node.children.last?
          return false unless receiver && type_ref
          type = resolve_ref(type_ref)
          return false unless type && type.kind.common_type_root?
          pending << receiver
        when .nilable_cast?
          receiver = node.children.first?
          type_ref = node.children.last?
          return false unless receiver && type_ref
          type = resolve_ref(type_ref)
          return false unless type && (type.kind.path? || type.kind.nilable_type?)
          pending << receiver
        when .is_a_predicate?
          # IsAPredicateShapeValidator owns the shared recursive type grammar.
          # Proc traversal only visits the expression receiver; a local kind list
          # here would drift from that validator as the type grammar grows.
          receiver = node.children.first?
          return false unless receiver && node.children.size == 2
          pending << receiver
        else
          # The root gate above uses the shared ordinary-expression grammar.
          # Descendants can also be source-role helpers (for example Case arms
          # or interpolation wrappers), whose slots are sealed by the shared
          # shape and ownership validators. Walk them structurally so Proc
          # checks below still see assignments, locals, and calls without
          # maintaining a second ordinary-expression kind list here.
          return false if proc_body_context_forbidden_kind?(node.kind)
          node.children.each { |child| pending << child }
        end
      end
      true
    end

    private def valid_proc_body_expression_root?(kind : SyntaxNodeKind) : Bool
      return false if proc_body_context_forbidden_kind?(kind)

      ExpressionGrammar.ordinary_expression_kind?(kind) || kind.assign? || kind.control_transfer? ||
        kind.in?(SyntaxNodeKind::NamedArgument, SyntaxNodeKind::BlockArgument, SyntaxNodeKind::ShorthandBlock,
          SyntaxNodeKind::UninitializedValue)
    end

    private def proc_body_context_forbidden_kind?(kind : SyntaxNodeKind) : Bool
      # These forms remain outside the admitted Proc body profile even though
      # some are part of the broader expression grammar. Do not admit them by
      # reaching them through a structural helper subtree.
      kind.in?(SyntaxNodeKind::OpAssign, SyntaxNodeKind::MultiAssign, SyntaxNodeKind::While, SyntaxNodeKind::Until)
    end

    private def admitted_proc_body_named_argument?(argument : SyntaxNode) : Bool
      return false unless argument.children.size == 1 && argument.name && argument.name_span
      argument_index = argument.ref.index.to_i32
      call_index = @owner_parent_index[argument_index]?
      argument_slot = @owner_parent_slot[argument_index]?
      return false unless call_index && call_index >= 0
      call = @nodes[call_index]?
      return false unless call && call.kind.call? && argument_slot && argument_slot >= 0 &&
                          call.children[argument_slot]? == argument.ref
      value = resolve_ref(argument.children.first)
      return false unless value && valid_proc_named_argument_shell?(argument, value)
      form = call.call_form
      return false unless form
      offset = case form
               when .parenthesized_direct?
                 0
               when .receiver_parenthesized?
                 1
               else
                 return false
               end
      return false if argument_slot < offset
      if offset == 1
        receiver = resolve_ref(call.children.first)
        return false unless receiver
        return false if receiver.kind.path? && receiver.path_is_absolute
      end
      true
    end

    private def admitted_body_call?(node : SyntaxNode) : Bool
      form = node.call_form
      return false unless form
      case form
      when .implicit?
        node.children.empty?
      when .implicit_arguments?, .parenthesized_direct?, .receiver?, .receiver_parenthesized?, .operator?,
           .receiver_command_arguments?, .index_read?, .index_read_safe?, .index_write?
        true
      else
        false
      end
    end

    private def valid_proc_command_shorthand_block?(block : SyntaxNode) : Bool
      return false unless block.children.size == 1 && block.span.end_byte - block.span.start_byte >= 2 &&
                          @revision.byte_at(block.span.start_byte) == '&'.ord.to_u8 &&
                          @revision.byte_at(block.span.start_byte + 1) == '.'.ord.to_u8

      parent_index = @owner_parent_index[block.ref.index.to_i32]?
      return false unless parent_index && parent_index >= 0
      owner = @nodes[parent_index]
      form = owner.call_form
      !!(owner.kind.call? && form.try(&.in?(CallForm::ImplicitArguments, CallForm::ReceiverCommandArguments)) == true &&
        owner.children.last?.try(&.index) == block.ref.index)
    end

    private def proc_shorthand_receiver_owned?(receiver : SyntaxNode) : Bool
      current = receiver.ref.index.to_i32
      loop do
        parent = @owner_parent_index[current]?
        return false unless parent && parent >= 0
        owner = @nodes[parent]
        return valid_proc_command_shorthand_block?(owner) if owner.kind.shorthand_block?
        current = parent
      end
    end

    private def local_name_source_owned?(node : SyntaxNode, allow_suffix : Bool) : Bool
      name = node.name
      return false unless name
      name != "_" && ContextualNameGrammar.local_binding_name?(name) &&
        @layout.valid_identifier_spelling?(name, allow_suffix: allow_suffix) &&
        @layout.span_matches?(node.span, name)
    end

    private def ref_resolves_to_kind?(ref : NodeRef, kind : SyntaxNodeKind) : Bool
      node = resolve_ref(ref)
      return false unless node
      node.kind == kind
    end

    private def resolve_ref(ref : NodeRef) : SyntaxNode?
      return nil unless ref.owner == @root.owner && ref.index >= 0 && ref.index < @nodes.size.to_i64
      node = @nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end

    private def valid_path_node?(node : SyntaxNode) : Bool
      return false unless node.kind.path? && !node.children.empty?

      node.children.all? do |ref|
        segment = resolve_ref(ref)
        next false unless segment
        segment.kind.path_segment? && segment.children.empty?
      end
    end
  end
end
