module AdamasV2
  # Proves that each new UnionType/GroupedType occurrence stays beneath the
  # exact source owner that granted its parser capability. Existing Generic
  # ownership is validated separately before this pass runs.
  private class TypeCompositionOwnershipValidator
    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @stored_field_union_owner : StoredFieldUnionOwnerValidator,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @parent_index = [] of Int32
      @parent_slot = [] of Int32
      @has_generic = [] of Bool
      @has_self_type = [] of Bool
      @has_union = [] of Bool
      @has_group = [] of Bool
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      @parent_index = parent_index
      @parent_slot = Array(Int32).new(@nodes.size, -1)
      @has_generic = Array(Bool).new(@nodes.size, false)
      @has_self_type = Array(Bool).new(@nodes.size, false)
      @has_union = Array(Bool).new(@nodes.size, false)
      @has_group = Array(Bool).new(@nodes.size, false)

      # Children precede parents in the immutable arena. Compute descendant
      # facts once so a wide Union or deeply grouped type is not rescanned for
      # each composition node.
      @nodes.each_with_index do |node, index|
        node.children.each_with_index do |ref, slot|
          @parent_slot[ref.index.to_i32] = slot
        end
        @has_generic[index] = node.kind.generic_type? || node.children.any? { |ref| @has_generic[ref.index.to_i32] }
        @has_self_type[index] = node.kind.self_type? || node.children.any? { |ref| @has_self_type[ref.index.to_i32] }
        @has_union[index] = node.kind.to_s == "UnionType" || node.children.any? { |ref| @has_union[ref.index.to_i32] }
        @has_group[index] = node.kind.to_s == "GroupedType" || node.children.any? { |ref| @has_group[ref.index.to_i32] }
      end

      @nodes.each_with_index do |node, index|
        next unless composition_node?(node)

        validate_grouping_boundary!(index) if node.kind.to_s == "GroupedType"

        validate_composition_route!(index, parent_index)
      end
    end

    private def validate_grouping_boundary!(group_index : Int32) : Nil
      group = @nodes[group_index]
      child_index = group.children.first.index.to_i32
      return unless @has_group[child_index] && !@has_union[child_index]

      raise ArgumentError.new("nested singleton grouping is outside the measured type slice")
    end

    private def validate_composition_route!(composition_index : Int32, parent_index : Array(Int32)) : Nil
      current_index = composition_index
      crossed_generic_argument = false

      loop do
        parent = parent_index[current_index]
        unless parent >= 0
          raise ArgumentError.new("UnionType/GroupedType requires an admitted source owner")
        end

        owner = @nodes[parent]
        slot = child_slot(owner, current_index)
        owner_kind = owner.kind.to_s
        if transparent_type_wrapper?(owner_kind)
          unless valid_transparent_child_slot?(owner_kind, slot)
            raise ArgumentError.new("UnionType/GroupedType composition has an invalid wrapper slot")
          end
          current_index = parent
          next
        end

        if owner_kind == "GenericType" && slot && slot > 0
          crossed_generic_argument = true
          current_index = parent
          next
        end

        if owner_kind == "NamedTypeArgument"
          unless slot == 0 && owner.children.size == 1
            raise ArgumentError.new("UnionType/GroupedType composition has an invalid NamedTypeArgument value slot")
          end
          generic_index = parent_index[parent]
          unless generic_index >= 0 && kind_name(generic_index) == "GenericType" &&
                 child_slot(@nodes[generic_index], parent).try { |generic_slot| generic_slot > 0 }
            raise ArgumentError.new("NamedTypeArgument composition requires an authenticated GenericType argument owner")
          end
          crossed_generic_argument = true
          current_index = generic_index
          next
        end

        slot_root = current_index
        case owner_kind
        when "IsAPredicate"
          validate_is_a_predicate_union_route!(parent, slot, slot_root)
        when "Parameter"
          validate_function_parameter_route!(parent, slot, slot_root, parent_index)
        when "InstanceVariableParameter"
          validate_instance_variable_parameter_route!(parent, slot, slot_root, parent_index)
        when "MethodParameter"
          validate_nominal_generic_parameter_route!(parent, slot, slot_root, crossed_generic_argument, composition_index, parent_index)
        when "MethodSignature"
          validate_nominal_method_result_union_route!(parent, slot, slot_root, crossed_generic_argument, composition_index, parent_index)
        when "TypeAlias"
          validate_type_alias_union_route!(parent, slot, slot_root, crossed_generic_argument, composition_index, parent_index)
        when "TypeDeclaration"
          declaration = owner
          target = declaration.children.first?.try { |ref| @nodes[ref.index.to_i32] }
          if target && target.kind.instance_variable?
            @stored_field_union_owner.validate!(
              parent,
              slot,
              slot_root,
              crossed_generic_argument,
              composition_index,
              parent_index
            )
          else
            validate_getter_type_declaration_route!(parent, slot, slot_root, crossed_generic_argument, composition_index, parent_index)
          end
        else
          raise ArgumentError.new("UnionType/GroupedType composition is outside an admitted parameter or getter type slot")
        end
        break
      end
    end

    private def validate_is_a_predicate_union_route!(predicate_index : Int32, slot : Int32?, type_root_index : Int32) : Nil
      predicate = @nodes[predicate_index]
      type_root = @nodes[type_root_index]
      unless slot == 1 && predicate.children.size == 2 && predicate.children[1] == type_root.ref &&
             type_root.kind.to_s == "UnionType" && type_root.children.size >= 2 &&
             type_root.children.all? { |ref| @nodes[ref.index.to_i32].kind.path? }
        raise ArgumentError.new("IsAPredicate permits only a direct flat Path-arm UnionType target")
      end
    end

    private def validate_function_parameter_route!(parameter_index : Int32, slot : Int32?, type_root_index : Int32, parent_index : Array(Int32)) : Nil
      parameter = @nodes[parameter_index]
      unless slot == 0 && parameter.children.size == 1 && !contains_kind?(type_root_index, "GenericType") &&
             !contains_kind?(type_root_index, "SelfType")
        raise ArgumentError.new("function UnionType/GroupedType composition requires a path-only typed parameter")
      end

      signature_index = parent_index[parameter_index]
      unless signature_index >= 0 && @nodes[signature_index].kind.to_s == "FunctionSignature"
        raise ArgumentError.new("function UnionType/GroupedType composition requires a FunctionSignature parameter")
      end
      signature = @nodes[signature_index]
      parameter_slot = child_slot(signature, parameter_index)
      unless parameter_slot && parameter_slot < signature.children.size - 1
        raise ArgumentError.new("function UnionType/GroupedType composition cannot occupy a function result slot")
      end

      function_index = parent_index[signature_index]
      unless function_index >= 0 && valid_function_definition_parent?(function_index, signature_index, parent_index)
        raise ArgumentError.new("function UnionType/GroupedType composition requires a root-level FunctionDef")
      end

      function = @nodes[function_index]
      root_index = @root.index.to_i32
      root_expressions_member = parent_index[function_index] == root_index &&
                                @nodes[root_index].kind.to_s == "Expressions"
      unless function_index == root_index || root_expressions_member
        raise ArgumentError.new("function UnionType/GroupedType composition requires a root-level FunctionDef")
      end
    end

    private def validate_instance_variable_parameter_route!(parameter_index : Int32, slot : Int32?, type_root_index : Int32, parent_index : Array(Int32)) : Nil
      parameter = @nodes[parameter_index]
      unless slot == 0 && parameter.children.size == 1 && !contains_kind?(type_root_index, "GenericType") &&
             !contains_kind?(type_root_index, "SelfType")
        raise ArgumentError.new("instance-variable UnionType/GroupedType composition requires a no-default Path-only restriction")
      end
      validate_direct_nominal_method_parameter_owner!(parameter_index, parent_index)
    end

    private def validate_nominal_generic_parameter_route!(parameter_index : Int32, slot : Int32?, type_root_index : Int32,
                                                          crossed_generic_argument : Bool, composition_index : Int32,
                                                          parent_index : Array(Int32)) : Nil
      parameter = @nodes[parameter_index]
      unless slot == 0 && parameter.children.size == 1 && crossed_generic_argument &&
             generic_parameter_root?(type_root_index) && !contains_kind?(type_root_index, "SelfType") &&
             !contains_kind?(composition_index, "GenericType") && !contains_kind?(composition_index, "SelfType")
        raise ArgumentError.new("nominal method UnionType/GroupedType composition requires an existing no-default Generic root")
      end
      validate_direct_nominal_method_parameter_owner!(parameter_index, parent_index)
    end

    private def validate_nominal_method_result_union_route!(signature_index : Int32, slot : Int32?, type_root_index : Int32,
                                                            crossed_generic_argument : Bool, composition_index : Int32,
                                                            parent_index : Array(Int32)) : Nil
      signature = @nodes[signature_index]
      composition = @nodes[composition_index]
      unless slot == signature.children.size - 1 && signature.children.last? == composition.ref &&
             !crossed_generic_argument && type_root_index == composition_index &&
             composition.kind.to_s == "UnionType" && composition.children.size >= 2 &&
             composition.children.all? { |ref| @nodes[ref.index.to_i32].kind.path? } &&
             @layout.line_terminator_free?(composition.span.start_byte, composition.span.end_byte)
        raise ArgumentError.new("nominal MethodSignature result permits only a direct flat Path-arm UnionType")
      end

      method_index = parent_index[signature_index]
      owner_validator = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      unless method_index >= 0 && owner_validator.valid?(method_index, parent_index, allow_visibility_wrapper: true)
        raise ArgumentError.new("nominal MethodSignature result UnionType requires an admitted receiver-free nominal MethodDef")
      end
    end

    private def validate_getter_type_declaration_route!(declaration_index : Int32, slot : Int32?, type_root_index : Int32,
                                                        crossed_generic_argument : Bool, composition_index : Int32,
                                                        parent_index : Array(Int32)) : Nil
      declaration = @nodes[declaration_index]
      target = declaration.children.first?.try { |ref| @nodes[ref.index.to_i32] }
      target_name = target.try(&.name)
      unless slot == 1 && declaration.children.size == 2 && target && target.kind.var? && target_name &&
             @layout.valid_identifier_spelling?(target_name) && @layout.span_matches?(target.span, target_name)
        raise ArgumentError.new("getter UnionType/GroupedType composition requires a plain typed getter declaration")
      end

      call_index = parent_index[declaration_index]
      unless call_index >= 0
        raise ArgumentError.new("getter UnionType/GroupedType composition requires its exact implicit getter Call")
      end
      call = @nodes[call_index]
      unless call.kind.call? && call.name == "getter" && call.call_form.try(&.implicit_arguments?) == true &&
             call.children.size == 1 && call.children.first == declaration.ref
        raise ArgumentError.new("getter UnionType/GroupedType composition requires its exact implicit getter Call")
      end
      validate_direct_nominal_member_owner!(call_index, parent_index)

      composition = @nodes[composition_index]
      if crossed_generic_argument
        generic_root_index = getter_generic_root_index(declaration)
        unless generic_root_index && composition.kind.to_s == "UnionType" &&
               getter_generic_argument_corridor?(composition_index, generic_root_index, parent_index) &&
               !contains_kind?(composition_index, "GenericType") && !contains_kind?(composition_index, "SelfType") &&
               composition.children.all? { |ref| @nodes[ref.index.to_i32].kind.path? }
          raise ArgumentError.new("getter Generic composition permits only a flat Path-arm Union in its recursive GenericArgument corridor")
        end
      else
        unless composition.kind.to_s == "UnionType" && type_root_index == composition_index &&
               !contains_kind?(composition_index, "GenericType") && !contains_kind?(composition_index, "SelfType") &&
               composition.children.all? { |ref| @nodes[ref.index.to_i32].kind.path? }
          raise ArgumentError.new("direct getter composition permits only a flat Path-arm Union root")
        end
      end
    end

    private def validate_type_alias_union_route!(alias_index : Int32, slot : Int32?, type_root_index : Int32,
                                                 crossed_generic_argument : Bool, composition_index : Int32,
                                                 parent_index : Array(Int32)) : Nil
      declaration = @nodes[alias_index]
      composition = @nodes[composition_index]
      unless slot == 1 && !crossed_generic_argument && declaration.kind.type_alias? &&
             declaration.children.size == 2 && declaration.children[1] == composition.ref &&
             type_root_index == composition_index && composition.kind.union_type? && composition.children.size >= 2 &&
             composition.children.all? { |ref| @nodes[ref.index.to_i32].kind.path? }
        raise ArgumentError.new("TypeAlias composition permits only a direct flat Path-arm UnionType value")
      end
      body_index = parent_index[alias_index]
      unless body_index >= 0 && @nodes[body_index].kind.nominal_body? && @nodes[body_index].children.includes?(declaration.ref)
        raise ArgumentError.new("TypeAlias union must be a direct NominalBody member")
      end
      owner_index = parent_index[body_index]
      unless owner_index >= 0 && @nodes[owner_index].kind.module_def? && @nodes[owner_index].children.last? == @nodes[body_index].ref
        raise ArgumentError.new("TypeAlias union requires the final NominalBody of a direct ModuleDef")
      end
    end

    private def getter_generic_root_index(declaration : SyntaxNode) : Int32?
      return nil unless declaration.children.size == 2

      current = declaration.children[1].index.to_i32
      while kind_name(current) == "NilableType"
        node = @nodes[current]
        return nil unless node.children.size == 1
        current = node.children.first.index.to_i32
      end
      kind_name(current) == "GenericType" ? current : nil
    end

    # From the Generic node that directly owns the Union argument, only
    # GenericType argument edges and their exact NamedTypeArgument value edge
    # may lead toward the getter's root. In particular, a GroupedType or
    # NilableType beneath that root cannot borrow the getter's measured
    # Path-union capability.
    private def getter_generic_argument_corridor?(composition_index : Int32, root_index : Int32,
                                                  parent_index : Array(Int32)) : Bool
      current = composition_index
      until current == root_index
        owner_index = parent_index[current]?
        return false unless owner_index && owner_index >= 0

        owner = @nodes[owner_index]?
        return false unless owner
        if kind_name(owner_index) == "GenericType"
          return false unless child_slot(owner, current).try { |slot| slot > 0 }
          current = owner_index
        elsif kind_name(owner_index) == "NamedTypeArgument"
          return false unless owner.children.size == 1 && child_slot(owner, current) == 0
          generic_index = parent_index[owner_index]?
          return false unless generic_index && generic_index >= 0 && kind_name(generic_index) == "GenericType" &&
                              child_slot(@nodes[generic_index], owner_index).try { |slot| slot > 0 }
          current = generic_index
        else
          return false
        end
      end
      true
    end

    private def validate_direct_nominal_method_parameter_owner!(parameter_index : Int32, parent_index : Array(Int32)) : Nil
      signature_index = parent_index[parameter_index]
      unless signature_index >= 0 && @nodes[signature_index].kind.to_s == "MethodSignature"
        raise ArgumentError.new("nominal UnionType/GroupedType composition requires a receiver-free MethodDef parameter")
      end
      method_index = parent_index[signature_index]
      unless method_index >= 0
        raise ArgumentError.new("nominal UnionType/GroupedType composition requires a receiver-free MethodDef parameter")
      end
      owner_validator = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      unless owner_validator.valid?(method_index, parent_index, allow_visibility_wrapper: true)
        raise ArgumentError.new("nominal UnionType/GroupedType composition requires an admitted receiver-free nominal MethodDef parameter")
      end
    end

    private def validate_direct_nominal_member_owner!(member_index : Int32, parent_index : Array(Int32)) : Nil
      body_index = parent_index[member_index]
      unless body_index >= 0 && @nodes[body_index].kind.nominal_body?
        raise ArgumentError.new("UnionType/GroupedType owner must be a direct NominalBody member")
      end
      body = @nodes[body_index]
      owner_index = parent_index[body_index]
      unless owner_index >= 0 && @nodes[owner_index].kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
             @nodes[owner_index].children.last? == body.ref
        raise ArgumentError.new("UnionType/GroupedType owner requires the final NominalBody of a ClassDef/ModuleDef")
      end
    end

    private def valid_function_definition_parent?(function_index : Int32, signature_index : Int32, parent_index : Array(Int32)) : Bool
      function = @nodes[function_index]
      return false unless function.kind.function_def? && function.children.size == 2 && function.children.first == @nodes[signature_index].ref &&
                          @nodes[function.children.last.index.to_i32].kind.function_body?

      parent_index[signature_index] == function_index
    end

    private def generic_parameter_root?(index : Int32) : Bool
      current = index
      while kind_name(current) == "NilableType"
        node = @nodes[current]
        return false unless node.children.size == 1
        current = node.children.first.index.to_i32
      end
      kind_name(current) == "GenericType"
    end

    private def composition_node?(node : SyntaxNode) : Bool
      node.kind.to_s.in?("UnionType", "GroupedType")
    end

    private def transparent_type_wrapper?(kind : String) : Bool
      kind.in?("UnionType", "GroupedType", "NilableType")
    end

    private def valid_transparent_child_slot?(kind : String, slot : Int32?) : Bool
      case kind
      when "GroupedType", "NilableType"
        slot == 0
      when "UnionType"
        !slot.nil? && slot >= 0
      else
        false
      end
    end

    private def child_slot(parent : SyntaxNode, child_index : Int32) : Int32?
      return nil unless @parent_index[child_index] == parent.ref.index.to_i32

      @parent_slot[child_index] >= 0 ? @parent_slot[child_index] : nil
    end

    private def contains_kind?(root_index : Int32, sought_kind : String) : Bool
      case sought_kind
      when "GenericType"
        @has_generic[root_index]
      when "SelfType"
        @has_self_type[root_index]
      when "UnionType"
        @has_union[root_index]
      else
        false
      end
    end

    private def kind_name(index : Int32) : String
      @nodes[index].kind.to_s
    end

    @layout : SyntaxSourceLayout
    @parent_index : Array(Int32)
    @parent_slot : Array(Int32)
    @has_generic : Array(Bool)
    @has_self_type : Array(Bool)
    @has_union : Array(Bool)
    @has_group : Array(Bool)
  end
end
