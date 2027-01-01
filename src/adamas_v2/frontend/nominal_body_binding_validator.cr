require "set"

module AdamasV2
  private enum NominalBodyBindingState
    Initializing
    Bound
  end

  # Authenticates lexical local classification only in the nominal-body
  # expression corridor. Existing declaration owners keep their own targets.
  private class NominalBodyBindingValidator
    include MatchPatternBindings
    @layout : SyntaxSourceLayout
    @bindings : Hash(String, NominalBodyBindingState)
    @argument_value_roots : ArgumentValueRootIndex
    @parent_index : Array(Int32)
    @postfix_control_source_edges : PostfixControlSourceEdgeFact

    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode), @root : NodeRef)
      @layout = SyntaxSourceLayout.new(@revision)
      @bindings = {} of String => NominalBodyBindingState
      @argument_value_roots = ArgumentValueRootIndex.new(@nodes)
      @parent_index = build_parent_index
      @postfix_control_source_edges = PostfixControlSourceEdgeFact.new(@nodes, @layout)
    end

    def validate! : Nil
      walk_top_level(node_for(@root))
    end

    private def walk_top_level(node : SyntaxNode) : Nil
      case node.kind
      when .expressions?
        node.children.each { |child| walk_top_level(node_for(child)) }
      when .module_def?, .class_def?
        walk_nominal_body(last_child(node))
      when .multi_assign?
        process_root_multi_assignment(node)
      when .assign?
        target = first_child(node)
        if node.children.size == 2
          value = node_for(node.children[1])
          if target.kind.var?
            # The type of an uninitialized value already sees the new local.
            seed_root_local(target) if value.kind.uninitialized_value?
            walk_top_level(value)
            seed_root_local(target)
          elsif target.kind.discard_target?
            walk_top_level(value)
          elsif target.kind.class_variable? || target.kind.path?
            with_empty_bindings { walk_top_level(value) }
          elsif target.kind.instance_variable?
            with_isolated_instance_variable_assignment_bindings { walk_top_level(value) }
          end
        end
      when .op_assign?
        target = first_child(node)
        walk_top_level(node_for(node.children.last)) if node.children.size == 2 && target.kind.var?
      when .out_argument?
        target = first_child(node)
        seed_root_local(target) if target.kind.var?
      when .uninitialized_value?
        walk_type_syntax(first_child(node))
      when .call?
        validate_command_regex_argument_binding!(node)
        node.children.each { |child| walk_top_level(node_for(child)) }
      when .if?, .unless?
        children = node.children.map { |child| node_for(child) }
        if SyntaxNodeExpressionValidator.postfix_control_node?(node, children)
          authenticate_postfix_control!(node)
          # Postfix expressions are classified in source order: the body is
          # visited before the trailing condition, which may read a new local.
          walk_top_level(children[1])
          walk_top_level(children[0])
          walk_top_level(children[2])
        else
          node.children.each { |child| walk_top_level(node_for(child)) }
        end
      when .method_def?, .method_body?, .function_def?, .parameter_default?, .proc_literal?, .proc_literal_body?, .block?
        # Callable bodies and callback scopes keep their own binding environments.
      when .macro_def?
        # Macro bodies are compile-time templates and do not participate in
        # the surrounding nominal body's local-binding environment.
      when .type_declaration?
        walk_type_syntax(node_for(node.children[1])) if node.children.size >= 2
        if node.children.size == 3
          target = first_child(node)
          if target.kind.var?
            walk_top_level(node_for(node.children[2]))
            seed_root_local(target)
          end
        end
      when .typed_local_declaration?
        process_typed_local_declaration(node, top_level: true)
      when .macro_expression?, .macro_output_expression?, .macro_template_begin?, .macro_template_if?, .macro_template_unless?
        walk_expression(node)
      when .type_alias?
        walk_type_syntax(last_child(node))
      when .type_of?
        walk_type_syntax(node)
      when .case?
        if node.value == "match"
          walk_expression(node)
        else
          node.children.each { |child| walk_top_level(node_for(child)) }
        end
      else
        node.children.each { |child| walk_top_level(node_for(child)) }
      end
    end

    private def process_root_multi_assignment(assignment : SyntaxNode) : Nil
      layout = assignment.multi_assignment_layout ||
               raise ArgumentError.new("root MultiAssign requires layout metadata")
      target_count = layout.target_count
      unless target_count >= 2 && assignment.children.size > target_count
        raise ArgumentError.new("root MultiAssign has an invalid target/value split")
      end

      value_count = assignment.children.size - target_count
      unless value_count == 1 || value_count == target_count
        raise ArgumentError.new("root MultiAssign has an unsupported RHS count")
      end

      targets = assignment.children[0...target_count].map { |ref| node_for(ref) }
      target_names = targets.map do |target|
        multi_assignment_local_name!(target)
      end
      last_name = target_names.last
      last_target = targets.last
      first_value = node_for(assignment.children[target_count])
      if last_name
        previous = @bindings[last_name]?
        if previous == NominalBodyBindingState::Initializing
          raise ArgumentError.new("local #{last_name} is still initializing")
        end
        @bindings[last_name] = NominalBodyBindingState::Initializing if previous.nil?
      end

      if last_name
        walk_top_level(first_value)
      elsif last_target.kind.discard_target?
        walk_top_level(first_value)
      else
        with_empty_bindings { walk_top_level(first_value) }
      end
      @bindings[last_name] = NominalBodyBindingState::Bound if last_name

      (target_count + 1...assignment.children.size).each do |index|
        walk_top_level(node_for(assignment.children[index]))
      end
      target_names[0...-1].compact.each do |name|
        @bindings[name] = NominalBodyBindingState::Bound
      end
    end

    private def seed_root_local(target : SyntaxNode) : Nil
      name = local_name!(target)
      @bindings[name] = NominalBodyBindingState::Bound
    end

    private def walk_nominal_body(body : SyntaxNode) : Nil
      return unless body.kind.nominal_body?

      body.children.each { |child| walk_nominal_member(node_for(child)) }
    end

    private def walk_nominal_member(member : SyntaxNode) : Nil
      case member.kind
      when .module_def?, .class_def?
        walk_nominal_body(last_child(member))
      when .nominal_body?
        walk_nominal_body(member)
      when .visibility_modifier?
        member.children.each { |child| walk_nominal_member(node_for(child)) }
      when .type_declaration?
        walk_type_syntax(node_for(member.children[1])) if member.children.size >= 2
        walk_expression(node_for(member.children[2])) if member.children.size == 3
      when .typed_local_declaration?
        process_typed_local_declaration(member)
      when .type_alias?
        walk_type_syntax(last_child(member))
      when .enum_def?
        # Enum value expressions share this nominal body's lexical bindings
        # and may introduce locals visible in later members.
        walk_expression(member)
      when .method_def?, .include?, .extend?, .instance_variable?, .class_variable?
        # These declaration targets and their method scopes are separately owned.
      when .macro_def?
        # Macro parameters and template expressions have their own source
        # ownership and do not bind runtime locals in this nominal body.
      when .assign?
        target = first_child(member)
        process_assignment(member, target)
      when .op_assign?
        process_op_assignment(member)
      when .call?
        case member.call_form
        when CallForm::NominalProperty
          walk_property_arguments(member)
        when CallForm::ImplicitArguments
          walk_implicit_arguments(member)
        else
          walk_expression(member)
        end
      else
        walk_expression(member)
      end
    end

    private def walk_expression(node : SyntaxNode, macro_names : Bool = false) : Nil
      case node.kind
      when .var?
        validate_local_read!(node) unless macro_names
      when .out_argument?
        # `out name` introduces the local at the argument; it is not a read.
        target = first_child(node)
        if target.kind.var? && (name = target.name)
          @bindings[name] = NominalBodyBindingState::Bound
        end
      when .uninitialized_value?
        walk_type_syntax(first_child(node), macro_names)
      when .call?
        validate_command_regex_argument_binding!(node, macro_names)
        case node.call_form
        when CallForm::Implicit
          validate_implicit_name!(node)
        when CallForm::NominalProperty
          walk_property_arguments(node, macro_names)
        else
          node.children.each { |child| walk_expression(node_for(child), macro_names) }
        end
      when .macro_expression?, .macro_output_expression?
        node.children.each { |child| walk_expression(node_for(child), true) }
      when .macro_template_begin?, .macro_template_if?, .macro_template_unless?
        node.children.each { |child| walk_expression(node_for(child), true) }
      when .type_of?
        with_copied_bindings do
          node.children.each { |child| walk_expression(node_for(child), macro_names) }
        end
      when .case?
        if node.value == "match"
          walk_match_case(node) { |child| walk_expression(child, macro_names) }
        else
          node.children.each { |child| walk_expression(node_for(child), macro_names) }
        end
      when .lib_aggregate_field?
        # Foreign field names are declarations, not reads of nominal locals.
        walk_type_syntax(last_child(node), macro_names)
      when .custom_collection_literal?
        unless node.children.size == 2
          raise ArgumentError.new("nominal binding: CustomCollectionLiteral requires type head and brace body")
        end
        walk_type_syntax(node_for(node.children[0]), macro_names)
        walk_expression(node_for(node.children[1]), macro_names)
      when .assign?
        process_assignment(node, first_child(node), macro_names)
      when .multi_assign?
        process_root_multi_assignment(node)
      when .op_assign?
        process_op_assignment(node, macro_names)
      when .type_declaration?
        walk_type_syntax(node_for(node.children[1]), macro_names) if node.children.size >= 2
        if node.children.size == 3
          walk_expression(node_for(node.children[2]), macro_names)
        end
      when .typed_local_declaration?
        process_typed_local_declaration(node, macro_names)
      when .if?, .unless?
        children = node.children.map { |child| node_for(child) }
        if SyntaxNodeExpressionValidator.postfix_control_node?(node, children)
          authenticate_postfix_control!(node)
          walk_expression(children[1], macro_names)
          walk_expression(children[0], macro_names)
          walk_expression(children[2], macro_names)
        else
          node.children.each { |child| walk_expression(node_for(child), macro_names) }
        end
      when .method_def?, .method_body?, .parameter_default?,
           .proc_literal?, .proc_literal_body?, .call_with_block?, .block?
        # These forms have distinct scope or owner authorities.
      else
        node.children.each { |child| walk_expression(node_for(child), macro_names) }
      end
    end

    private def walk_property_arguments(call : SyntaxNode, macro_names : Bool = false) : Nil
      call.children.each do |argument_ref|
        argument = node_for(argument_ref)
        if argument.kind.assign?
          target = first_child(argument)
          if target.kind.var? || target.kind.discard_target?
            process_assignment(argument, target, macro_names)
          end
        elsif argument.kind.type_declaration? && argument.children.size.in?(2, 3)
          walk_type_syntax(node_for(argument.children[1]), macro_names)
          walk_expression(node_for(argument.children[2]), macro_names) if argument.children.size == 3
        elsif argument.kind.typed_local_declaration?
          process_typed_local_declaration(argument, macro_names)
        end
      end
    end

    private def walk_implicit_arguments(call : SyntaxNode) : Nil
      validate_command_regex_argument_binding!(call)
      call.children.each do |argument_ref|
        argument = node_for(argument_ref)
        if argument.kind.type_declaration? && argument.children.size >= 2
          walk_type_syntax(node_for(argument.children[1]))
        else
          walk_expression(argument)
        end
      end
    end

    private def validate_command_regex_argument_binding!(call : SyntaxNode, macro_names : Bool = false) : Nil
      return if macro_names || call.call_form != CallForm::ImplicitArguments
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
        raise ArgumentError.new("command regex call head is not source-owned")
      end

      return unless ContextualNameGrammar.local_binding_name?(name) &&
                    !name.ends_with?('?') && !name.ends_with?('!')

      case @bindings[name]?
      when NominalBodyBindingState::Bound, NominalBodyBindingState::Initializing
        raise ArgumentError.new("command regex argument follows a bound local")
      end
    end

    private def process_assignment(assignment : SyntaxNode, target : SyntaxNode, macro_names : Bool = false) : Nil
      return if assignment.children.size != 2

      value = node_for(assignment.children[1])
      case target.kind
      when .var?
        process_local_assignment(target, value, macro_names)
      when .class_variable?, .path?
        with_empty_bindings { walk_expression(value, macro_names) }
      when .instance_variable?
        with_isolated_instance_variable_assignment_bindings { walk_expression(value, macro_names) }
      else
        # Declaration-owned targets are not local reads; the RHS still shares
        # the surrounding lexical context unless its owner clears that scope.
        walk_expression(value, macro_names)
      end
    end

    private def process_op_assignment(assignment : SyntaxNode, macro_names : Bool = false) : Nil
      return if assignment.children.size != 2

      target = node_for(assignment.children[0])
      value = node_for(assignment.children[1])
      validate_local_read!(target) if target.kind.var?
      if target.kind.call? && target.call_form.try(&.receiver?) == true
        # A receiver-property compound assignment reads its getter target
        # before evaluating the RHS. Walk the target through the ordinary
        # expression path so nested receiver bindings and local reads retain
        # that source order.
        walk_expression(target, macro_names)
      end
      # The established ClassVariable OpAssign parser keeps its own scope rule.
      walk_expression(value, macro_names)
    end

    private def process_local_assignment(target : SyntaxNode, value : SyntaxNode, macro_names : Bool = false) : Nil
      name = local_name!(target)
      previous = @bindings[name]?
      if previous == NominalBodyBindingState::Initializing
        raise ArgumentError.new("local #{name} is still initializing")
      end

      # The type of an uninitialized value already sees the new local.
      initial = value.kind.uninitialized_value? ? NominalBodyBindingState::Bound : NominalBodyBindingState::Initializing
      @bindings[name] = initial if previous.nil?
      walk_expression(value, macro_names)
      @bindings[name] = NominalBodyBindingState::Bound
    end

    private def process_typed_local_declaration(
      declaration : SyntaxNode,
      macro_names : Bool = false,
      top_level : Bool = false,
    ) : Nil
      unless declaration.children.size.in?(2, 3)
        raise ArgumentError.new("TypedLocalDeclaration has an invalid child layout")
      end

      target = first_child(declaration)
      name = local_name!(target)
      previous = @bindings[name]?
      if previous == NominalBodyBindingState::Initializing
        raise ArgumentError.new("local #{name} is still initializing")
      end

      walk_type_syntax(node_for(declaration.children[1]), macro_names)

      if declaration.children.size == 3
        initializer = node_for(declaration.children[2])
        if top_level
          walk_top_level(initializer)
        else
          walk_expression(initializer, macro_names)
        end
      end

      unless @argument_value_roots.includes_source_start?(target.span.start_byte) ||
             declaration.children.size == 2 && previous == NominalBodyBindingState::Bound
        @bindings[name] = NominalBodyBindingState::Bound
      end
    end

    private def authenticate_postfix_control!(control : SyntaxNode) : Nil
      unless @postfix_control_source_edges.valid?(control.ref.index.to_i32, @parent_index) ||
             @postfix_control_source_edges.valid_after_consumed_body_delimiter?(control.ref.index.to_i32, @parent_index)
        raise ArgumentError.new("nominal binding: postfix If/Unless is not source-authenticated")
      end
    end

    private def walk_type_syntax(node : SyntaxNode, macro_names : Bool = false) : Nil
      case node.kind
      when .type_of?
        walk_expression(node, macro_names)
      when .nilable_type?, .static_array_type?, .grouped_type?, .union_type?, .tuple_type?, .named_type_argument?, .proc_type?, .proc_type_inputs?
        node.children.each { |child| walk_type_syntax(node_for(child), macro_names) }
      when .generic_type?
        node.children[1..]?.try do |arguments|
          arguments.each { |child| walk_type_syntax(node_for(child), macro_names) }
        end
      end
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

    private def validate_local_read!(node : SyntaxNode) : Nil
      return if node.name == "self" && @layout.span_matches?(node.span, "self")

      name = local_name!(node)
      case @bindings[name]?
      when NominalBodyBindingState::Bound
        # Source-owned Var is the required classification for a bound local.
      when NominalBodyBindingState::Initializing
        raise ArgumentError.new("Var read of local #{name} while it is initializing")
      else
        raise ArgumentError.new("Var read of unbound local #{name}")
      end
    end

    private def validate_implicit_name!(node : SyntaxNode) : Nil
      name = node.name
      name_span = node.name_span
      # `super` never names a local. ParenthesizedSuperOwnerFact checks its token.
      unless name && name_span && name != "_" && (name == "super" || ContextualNameGrammar.local_binding_name?(name)) &&
             @layout.valid_identifier_spelling?(name) && @layout.span_matches?(name_span, name) &&
             @layout.span_matches?(node.span, name)
        raise ArgumentError.new("implicit Call name is not source-owned")
      end

      case @bindings[name]?
      when NominalBodyBindingState::Bound
        raise ArgumentError.new("implicit Call for bound local #{name} must be a Var")
      when NominalBodyBindingState::Initializing
        raise ArgumentError.new("implicit Call for local #{name} while it is initializing")
      else
        # An unbound bare identifier remains a childless implicit Call.
      end
    end

    private def local_name!(node : SyntaxNode) : String
      name = node.name
      unless node.kind.var? && name && name != "_" && ContextualNameGrammar.local_binding_name?(name) &&
             @layout.valid_identifier_spelling?(name, allow_suffix: false) &&
             @layout.span_matches?(node.span, name)
        raise ArgumentError.new("local Var name is not source-owned")
      end
      name
    end

    private def multi_assignment_local_name!(node : SyntaxNode) : String?
      case node.kind
      when .var?
        local_name!(node)
      when .instance_variable?
        nil
      when .discard_target?
        nil
      else
        raise ArgumentError.new("MultiAssign target must be a local Var or InstanceVariable")
      end
    end

    private def with_empty_bindings(&block : -> T) : T forall T
      outer_bindings = @bindings
      @bindings = {} of String => NominalBodyBindingState
      begin
        yield
      ensure
        @bindings = outer_bindings
      end
    end

    private def with_match_pattern_bindings(names : Array(String), &block : -> T) : T forall T
      return yield if names.empty?
      with_copied_bindings do
        names.each { |name| @bindings[name] = NominalBodyBindingState::Bound }
        yield
      end
    end

    private def with_copied_bindings(&block : -> T) : T forall T
      outer_bindings = @bindings
      @bindings = @bindings.dup
      begin
        yield
      ensure
        @bindings = outer_bindings
      end
    end

    private def with_isolated_instance_variable_assignment_bindings(&block : -> T) : T forall T
      outer_bindings = @bindings
      @bindings = {} of String => NominalBodyBindingState
      outer_bindings.each do |name, state|
        @bindings[name] = state if state == NominalBodyBindingState::Initializing
      end
      begin
        yield
      ensure
        @bindings = outer_bindings
      end
    end

    private def first_child(node : SyntaxNode) : SyntaxNode
      child = node.children.first?
      raise ArgumentError.new("nominal binding walk requires an assignment target") unless child
      node_for(child)
    end

    private def last_child(node : SyntaxNode) : SyntaxNode
      child = node.children.last?
      raise ArgumentError.new("nominal binding walk requires a nominal body") unless child
      node_for(child)
    end

    private def node_for(ref : NodeRef) : SyntaxNode
      @nodes[ref.index.to_i32]
    end
  end
end
