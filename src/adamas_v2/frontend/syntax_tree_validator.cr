require "set"

module AdamasV2
  # Validates the completed immutable arena before SyntaxTree publishes it.
  # It owns cross-node topology and orders shape checks after ref/slot checks.
  private class SyntaxTreeValidator
    @shape_validator : SyntaxNodeShapeValidator?
    @if_chain_source_index : IfChainSourceIndex?

    def initialize(@revision : SourceRevision, @arena_id : ArenaId, @root : NodeRef, @nodes : Array(SyntaxNode))
      @shape_validator = nil.as(SyntaxNodeShapeValidator?)
      @if_chain_source_index = nil.as(IfChainSourceIndex?)
      @layout = SyntaxSourceLayout.new(@revision)
      @receiver_generic_owner_validator = ReceiverMethodGenericAnnotationOwnerValidator.new(@nodes, @layout)
      @validated_receiver_generic_roots = Set(Int32).new
    end

    def validate! : Tuple(Set(NodeRef), Set(NodeRef), Set(NodeRef), Set(NodeRef))
      # The dedup set is scoped to this validation pass. Clear it before any
      # checks so a reused validator cannot carry owner success across passes.
      @validated_receiver_generic_roots.clear
      @arena_id.validate_for!(@revision)
      @root.validate_for!(@arena_id, @nodes.size.to_i64)
      raise ArgumentError.new("syntax tree root must be the final arena node") unless @root.index == @nodes.size.to_i64 - 1

      # Validate every node and metadata span before constructing source indexes
      # or invoking any source-layout helper that reads bytes.
      @nodes.each_with_index do |node, index|
        node.ref.validate_for!(@arena_id, @nodes.size.to_i64)
        node.span.validate_for!(@revision)
        node.name_span.try(&.validate_for!(@revision))
        node.end_span.try(&.validate_for!(@revision))
        node.header_span.try(&.validate_for!(@revision))
        node.block_parameters.each { |parameter| parameter.name_span.validate_for!(@revision) }
        raise ArgumentError.new("syntax node ref index must match its arena slot") unless node.ref.index == index.to_i64
        if !node.kind.block? && !node.block_parameters.empty?
          raise ArgumentError.new("only Block nodes may carry block-parameter metadata")
        end
        if node.header_span && !node.kind.in?(SyntaxNodeKind::Block, SyntaxNodeKind::BeginRescue, SyntaxNodeKind::RescueArm,
             SyntaxNodeKind::BeginEnsure, SyntaxNodeKind::EnsureArm,
             SyntaxNodeKind::MethodBlockParameter, SyntaxNodeKind::ProcType)
          raise ArgumentError.new("only Block, BeginRescue, RescueArm, BeginEnsure, EnsureArm, MethodBlockParameter, and ProcType nodes may carry a header span")
        end
        node.children.each { |child| child.validate_for!(@arena_id, index.to_i64) }
      end
      # Complete the source-independent arena checks before deriving any
      # source marker facts. Child spans and links remain provisional only
      # where the later chain validator grants the exact source-backed edge.
      @nodes.each_with_index do |node, index|
        node_refs = node.children
        children = [] of SyntaxNode
        node_refs.each { |child| children << @nodes[child.index.to_i32] }
        postfix_control = SyntaxNodeExpressionValidator.postfix_control_node?(node, children)

        children.each_with_index do |child_node, child_index|
          unless child_node.span.start_byte >= node.span.start_byte && child_node.span.end_byte <= node.span.end_byte
            raise ArgumentError.new("syntax child span must be contained in its parent")
          end
          if !postfix_control && child_index > 0
            previous = children[child_index - 1]
            if child_node.span.start_byte < previous.span.end_byte
              raise ArgumentError.new("syntax child spans must be ordered and non-overlapping")
            end
          end
        end
      end

      parent_count = Array(Int32).new(@nodes.size, 0)
      parent_index = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each do |child|
          child_index = child.index.to_i32
          parent_count[child_index] += 1
          raise ArgumentError.new("syntax nodes cannot have multiple parents") if parent_count[child_index] > 1
          parent_index[child_index] = parent.to_i32
        end
      end
      raise ArgumentError.new("syntax tree root cannot have a parent") unless parent_count[@root.index.to_i32] == 0
      @nodes.each_with_index do |_, index|
        next if index == @root.index

        raise ArgumentError.new("every non-root syntax node must have one parent") unless parent_count[index] == 1
      end

      reachable = Array(Bool).new(@nodes.size, false)
      pending = [@root.index.to_i32]
      until pending.empty?
        index = pending.pop
        next if reachable[index]

        reachable[index] = true
        @nodes[index].children.each { |child| pending << child.index.to_i32 }
      end
      raise ArgumentError.new("syntax tree contains unreachable nodes") unless reachable.all?

      raise ArgumentError.new("syntax tree arena belongs to another revision") unless @revision.valid_utf8?
      @if_chain_source_index = IfChainSourceIndex.new(@revision)
      @shape_validator = SyntaxNodeShapeValidator.new(@revision, @nodes)
      @nodes.each do |node|
        node_refs = node.children
        children = [] of SyntaxNode
        node_refs.each { |child| children << @nodes[child.index.to_i32] }

        members = nominal_body_members(node, children)
        assignments = nominal_body_assignment_facts(node, children)
        parameters = method_parameter_facts(node, children)
        source_member = @if_chain_source_index.not_nil!.member_at(node.span.start_byte)
        @shape_validator.not_nil!.validate!(SyntaxNodeShapeInput.new(@revision, node, children, members, assignments, parameters, source_member))
      end

      TypeAliasOwnershipValidator.new(@revision, @nodes).validate_ownership!(parent_index)

      named_call_source_index = NamedCallArgumentsSourceIndex.new(@revision, @nodes)
      nominal_body_source_owner_fact = NominalBodySourceOwnerFact.new(@revision, @nodes, named_call_source_index)
      stored_field_union_owner = StoredFieldUnionOwnerValidator.new(@revision, @nodes, nominal_body_source_owner_fact)
      if @nodes.any? { |node| node.kind.include? }
        IncludeOwnershipValidator.new(@revision, @nodes, named_call_source_index, nominal_body_source_owner_fact)
          .validate_ownership!(parent_index)
      end
      if @nodes.any? { |node| node.kind.call? && node.name == "super" }
        ParenthesizedSuperOwnerFact.new(@revision, @nodes, named_call_source_index)
          .validate_ownership!(parent_index)
      end
      begin_rescue_source_index = BeginRescueSourceIndex.new(@revision, named_call_source_index)
      begin_rescue_owner = BeginRescueOwnershipValidator.new(
        @revision,
        @nodes,
        @root,
        begin_rescue_source_index
      )
      begin_rescue_owner.validate_ownership!(parent_index)
      BeginEnsureYieldOwnershipValidator.new(
        @revision,
        @nodes,
        @root,
        begin_rescue_source_index,
        begin_rescue_owner
      ).validate_ownership!(parent_index)

      named_call_argument_members = NamedCallArgumentsOwnerValidator.new(
        @revision,
        @nodes,
        @root,
        named_call_source_index,
        begin_rescue_owner
      ).validate_ownership!(parent_index)

      MethodKeywordSeparatorOwnershipValidator.new(@nodes, @layout).validate_ownership!(parent_index)
      MethodBlockParameterOwnershipValidator.new(@nodes, @layout).validate_ownership!(parent_index)
      ProcLiteralOwnershipValidator.new(@revision, @nodes, @root, begin_rescue_owner)
        .validate_ownership!(parent_index)
      proc_body_brace_call_block_routes = ProcBodyBraceCallBlockOwnerValidator.new(@revision, @nodes, @root)
        .validate_ownership!(parent_index)
      method_body_brace_call_block_owner = MethodBodyBraceCallBlockOwnerValidator.new(@revision, @nodes, @root)
      method_body_brace_call_block_routes = method_body_brace_call_block_owner.validate_ownership!(parent_index)
      authenticated_brace_call_block_routes = Array(Bool).new(@nodes.size) do |index|
        proc_body_brace_call_block_routes[index] || method_body_brace_call_block_routes[index]
      end

      # IsAPredicate owns only its exact type child and the measured
      # receiver-free expression corridor. Run this after the complete parent
      # and reachability facts exist, before generic/composition routes inspect
      # that child.
      IsAPredicateOwnershipValidator.new(
        @revision,
        @nodes,
        @root,
        authenticated_brace_call_block_routes,
        begin_rescue_owner
      ).validate_ownership!(parent_index)
      ShorthandBlockOwnershipValidator.new(@revision, @nodes).validate_ownership!(parent_index)
      validate_parameter_default_ownership!(parent_index)
      validate_multiline_default_and_ivar_method_owner!(parent_index)
      visibility_receiver_method_owner_facts = validate_receiver_method_ownership!(parent_index)
      ExclusiveIndexRangeOwnershipValidator.new(
        @revision,
        @nodes,
        visibility_receiver_method_owner_facts
      ).validate_ownership!(parent_index)
      PropertyMemberOwnershipValidator.new(@revision, @nodes).validate_ownership!(parent_index)
      ConstantAssignmentOwnershipValidator.new(@revision, @nodes).validate_ownership!(parent_index)
      generic_applications = GenericApplicationOwnershipValidator.new(
        @nodes,
        authenticated_brace_call_block_routes,
        begin_rescue_owner
      ).validate_ownership!(parent_index)
      NamedTypeArgumentOwnershipValidator.new(@nodes).validate_ownership!(parent_index)
      validate_generic_type_ownership!(parent_index, generic_applications)
      TypeCompositionOwnershipValidator.new(@revision, @nodes, @root, stored_field_union_owner).validate_ownership!(parent_index)
      validate_call_block_ownership!(
        parent_index,
        visibility_receiver_method_owner_facts,
        authenticated_brace_call_block_routes
      )
      CaseWhenOwnershipValidator.new(
        @revision,
        @if_chain_source_index.not_nil!,
        named_call_source_index
      ).validate_ownership!(@nodes, parent_index)
      LoopTransferOwnershipValidator.new(@revision, @nodes, @root).validate_ownership!(parent_index)
      TypedLocalDeclarationOwnershipValidator.new(@nodes, @layout).validate_ownership!(parent_index)
      validate_class_variable_assignment_ownership!(parent_index, visibility_receiver_method_owner_facts)
      IndexWriteOwnershipValidator.new(@nodes, parent_index).validate_ownership!
      if_chain_members = IfChainOwnershipValidator.new(
        @revision,
        @nodes,
        @root,
        @if_chain_source_index.not_nil!,
        visibility_receiver_method_owner_facts
      ).validate_ownership!(parent_index)

      # Return/While is a method-statement route only. Its If/elsif edges are
      # checked here after the complete source chain has sealed its exact refs.
      ReturnWhileOwnershipValidator.new(
        @revision,
        @nodes,
        @root,
        @if_chain_source_index.not_nil!
      ).validate_ownership!(parent_index, if_chain_members)

      receiver_brace_members = ReceiverBracePostfixControlOwnerValidator.new(
        @revision,
        @nodes,
        @root,
        ReceiverBracePostfixControlSourceIndex.new(@revision),
        @if_chain_source_index.not_nil!,
        if_chain_members,
        visibility_receiver_method_owner_facts,
        authenticated_brace_call_block_routes
      ).validate_ownership!(parent_index)

      assignment_rhs_if_members = AssignmentRhsIfOwnerValidator.new(
        @revision,
        @nodes,
        @root,
        AssignmentRhsIfSourceIndex.new(@revision)
      ).validate_ownership!(parent_index)

      NominalBodyBindingValidator.new(@revision, @nodes, @root).validate!
      ProcLiteralBodyBindingValidator.new(
        @revision,
        @nodes,
        @root,
        begin_rescue_owner,
        method_body_brace_call_block_owner.parameter_names_by_method,
        method_body_brace_call_block_routes
      ).validate!

      {if_chain_members, receiver_brace_members, assignment_rhs_if_members, named_call_argument_members}
    end

    private def validate_call_block_ownership!(
      parent_index : Array(Int32),
      visibility_receiver_method_owner_facts : Array(VisibilityReceiverMethodOwnerFact?),
      proc_body_brace_call_block_routes : Array(Bool),
    ) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.block?

        parent = parent_index[index]
        unless parent >= 0 && @nodes[parent].kind.call_with_block? &&
               @nodes[parent].children.last? == node.ref
          raise ArgumentError.new("Block must be the second child of one CallWithBlock owner")
        end
      end

      owner_validator = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      brace_owner_validator = ParenthesizedBraceCallBlockOwnerValidator.new(
        @revision,
        @nodes,
        visibility_receiver_method_owner_facts
      )
      @nodes.each_with_index do |node, call_block_index|
        next unless node.kind.call_with_block?
        next if proc_body_brace_call_block_routes[call_block_index]

        call_ref = node.children.first
        call = @nodes[call_ref.index.to_i32]
        block = @nodes[node.children.last.index.to_i32]
        if brace_owner_validator.brace_block?(block)
          next if postfix_receiver_brace_condition?(call_block_index, parent_index)

          brace_owner_validator.validate!(node, call, block, call_block_index, parent_index)
          next
        end
        next if call.receiver_call_block_owner?

        unless call.call_form == CallForm::Implicit && call.children.empty?
          raise ArgumentError.new("CallWithBlock owner must be a receiver Call or a childless implicit Call")
        end

        immediate_parent_index = parent_index[call_block_index]
        unless immediate_parent_index >= 0
          raise ArgumentError.new("implicit CallWithBlock must be owned by a direct MethodBody statement")
        end
        immediate_parent = @nodes[immediate_parent_index]
        method_body_index = if immediate_parent.kind.method_body?
                              if immediate_parent.children.size != 1 || immediate_parent.children.first != node.ref
                                raise ArgumentError.new("implicit CallWithBlock must be the sole direct MethodBody statement")
                              end
                              immediate_parent_index
                            elsif immediate_parent.kind.expressions?
                              method_body_parent_index = parent_index[immediate_parent_index]
                              unless method_body_parent_index >= 0 &&
                                     @nodes[method_body_parent_index].kind.method_body? &&
                                     @nodes[method_body_parent_index].children.size == 1 &&
                                     @nodes[method_body_parent_index].children.first == immediate_parent.ref &&
                                     immediate_parent.children.includes?(node.ref)
                                raise ArgumentError.new("implicit CallWithBlock must be an immediate MethodBody Expressions statement")
                              end
                              method_body_parent_index
                            else
                              raise ArgumentError.new("implicit CallWithBlock must be a direct MethodBody statement")
                            end

        method_index = parent_index[method_body_index]
        unless owner_validator.valid?(method_index, parent_index, allow_visibility_wrapper: true)
          raise ArgumentError.new("implicit CallWithBlock requires a receiver-free nominal MethodDef owner")
        end
      end
    end

    private def postfix_receiver_brace_condition?(call_block_index : Int32, parent_index : Array(Int32)) : Bool
      call_block = @nodes[call_block_index]?
      return false unless call_block && call_block.kind.call_with_block? && call_block.children.size == 2
      call = @nodes[call_block.children.first.index.to_i32]?
      return false unless call && call.kind.call? && call.call_form == CallForm::Receiver && call.children.size == 1

      parent = parent_index[call_block_index]?
      return false unless parent && parent >= 0
      control = @nodes[parent]?
      return false unless control && (control.kind.if? || control.kind.unless?) && control.end_span.nil? &&
                          control.children.size == 3 && control.children.first? == call_block.ref

      true
    end

    private def validate_parameter_default_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.parameter_default?

        parent_index_for_default = parent_index[index]
        unless parent_index_for_default >= 0
          raise ArgumentError.new("ParameterDefault must be child slot 1 of a typed method parameter")
        end
        parameter = @nodes[parent_index_for_default]
        children = parameter.children
        untyped_method_default = parameter.kind.method_parameter? && children.size == 1 && children.first == node.ref
        typed_method_default = parameter.kind.method_parameter? && typed_parameter_default_slot?(children, node.ref, allow_self_type: true)
        typed_instance_variable_default = parameter.kind.instance_variable_parameter? && typed_parameter_default_slot?(children, node.ref, allow_self_type: false)
        unless untyped_method_default || typed_method_default || typed_instance_variable_default
          raise ArgumentError.new("ParameterDefault must occupy the optional source-owned default slot of a valid method parameter")
        end
      end
    end

    private def validate_multiline_default_and_ivar_method_owner!(parent_index : Array(Int32)) : Nil
      owner_validator = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      @nodes.each_with_index do |signature, signature_index|
        next unless signature.kind.method_signature?
        next if @layout.line_terminator_free?(signature.span.start_byte, signature.span.end_byte)

        special_parameter = signature.children.any? do |ref|
          parameter = @nodes[ref.index.to_i32]
          parameter.kind.instance_variable_parameter? ||
            (parameter.kind.method_parameter? && parameter.children.any? { |child| @nodes[child.index.to_i32].kind.parameter_default? })
        end
        method_index = parent_index[signature_index]
        if method_index < 0
          if special_parameter
            raise ArgumentError.new("multiline default or instance-variable parameters require a direct receiver-free nominal MethodDef")
          end
          next
        end
        method = @nodes[method_index]
        unless method.kind.method_def?
          if special_parameter
            raise ArgumentError.new("multiline default or instance-variable parameters require a direct receiver-free nominal MethodDef")
          end
          next
        end

        member_parent = parent_index[method_index]
        if member_parent >= 0 && @nodes[member_parent].kind.visibility_modifier? && method.children.size == 2
          unless owner_validator.valid?(method_index, parent_index, allow_visibility_wrapper: true)
            raise ArgumentError.new("multiline visibility-wrapped method requires a receiver-free MethodDef in the final NominalBody")
          end
        elsif special_parameter && !owner_validator.valid?(method_index, parent_index, allow_visibility_wrapper: false)
          raise ArgumentError.new("multiline default or instance-variable parameters require a direct receiver-free nominal MethodDef")
        end
      end
    end

    private def validate_generic_type_ownership!(parent_index : Array(Int32), generic_applications : Set(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.generic_type?

        current_index = index
        loop do
          owner_index = parent_index[current_index]
          unless owner_index >= 0
            raise ArgumentError.new("GenericType requires an admitted nominal annotation slot")
          end

          owner = @nodes[owner_index]
          child_slot = owner.children.index(@nodes[current_index].ref)
          case owner.kind
          when .nilable_type?
            unless owner.children.size == 1 && child_slot == 0
              raise ArgumentError.new("NilableType may wrap GenericType only in an admitted annotation type slot")
            end
            current_index = owner_index
          when .grouped_type?
            unless owner.children.size == 1 && child_slot == 0
              raise ArgumentError.new("GroupedType may wrap GenericType only in one exact type child slot")
            end
            current_index = owner_index
          when .union_type?
            unless child_slot && child_slot >= 0
              raise ArgumentError.new("UnionType may contain GenericType only in an ordered arm slot")
            end
            current_index = owner_index
          when .generic_type?
            unless child_slot && child_slot > 0
              raise ArgumentError.new("GenericType may contain nested types only in ordered argument slots")
            end
            current_index = owner_index
          when .named_type_argument?
            unless child_slot == 0 && owner.children.size == 1
              raise ArgumentError.new("NamedTypeArgument must own exactly one type value")
            end
            generic_index = parent_index[owner_index]
            unless generic_index >= 0 && @nodes[generic_index].kind.generic_type? &&
                   child_slot_for(@nodes[generic_index], owner_index).try { |slot| slot > 0 }
              raise ArgumentError.new("NamedTypeArgument must occupy an authenticated GenericType argument slot")
            end
            current_index = generic_index
          when .generic_application?
            unless child_slot && child_slot > 0 && generic_applications.includes?(owner_index)
              raise ArgumentError.new("GenericType may occupy only an authenticated GenericApplication argument slot")
            end
            break
          when .method_parameter?
            unless child_slot == 0
              raise ArgumentError.new("GenericType must occupy the restriction slot of MethodParameter")
            end
            validate_generic_method_parameter_owner!(current_index, owner_index, parent_index)
            break
          when .instance_variable_parameter?
            unless child_slot == 0 && owner.children.size == 1
              raise ArgumentError.new("GenericType must be the sole restriction of an instance-variable MethodParameter")
            end
            validate_generic_method_owner!(owner_index, parent_index, allow_visibility_wrapper: true)
            break
          when .method_signature?
            unless child_slot == owner.children.size - 1
              raise ArgumentError.new("GenericType must occupy the result slot of MethodSignature")
            end
            validate_generic_method_result_owner!(current_index, owner_index, parent_index)
            break
          when .type_declaration?
            unless child_slot == 1
              raise ArgumentError.new("GenericType must occupy the type slot of TypeDeclaration")
            end
            validate_generic_annotation_owner!(owner_index, parent_index)
            break
          when .is_a_predicate?
            target = @nodes[current_index]
            unless child_slot == 1 && owner.children.size == 2 && owner.children[1] == target.ref &&
                   target.kind.generic_type? && target.children.size >= 2 &&
                   target.children.all? { |ref| @nodes[ref.index.to_i32].kind.path? }
              raise ArgumentError.new("GenericType requires the direct Path-based type child of IsAPredicate")
            end
            break
          else
            raise ArgumentError.new("GenericType is outside an admitted nominal annotation slot")
          end
        end
      end
    end

    private def child_slot_for(parent : SyntaxNode, child_index : Int32) : Int32?
      parent.children.index(@nodes[child_index].ref)
    end

    private def validate_generic_annotation_owner!(declaration_index : Int32, parent_index : Array(Int32)) : Nil
      declaration = @nodes[declaration_index]
      target = @nodes[declaration.children.first.index.to_i32]
      body_index = -1

      if target.kind.instance_variable?
        body_index = parent_index[declaration_index]
        unless body_index >= 0 && @nodes[body_index].kind.nominal_body? &&
               @nodes[body_index].children.includes?(declaration.ref)
          raise ArgumentError.new("GenericType field TypeDeclaration must be a direct NominalBody member")
        end
      elsif target.kind.var?
        property_call_index = parent_index[declaration_index]
        if property_call_index >= 0
          property_call = @nodes[property_call_index]
          if property_call.kind.call? && property_call.name == "property" &&
             property_call.call_form.try(&.nominal_property?) == true
            # Property ownership and source spelling were proved before this
            # generic-slot walk; keep the existing getter route below intact.
            return
          end
        end

        target_name = target.name
        unless target_name && @layout.valid_identifier_spelling?(target_name) && @layout.span_matches?(target.span, target_name)
          raise ArgumentError.new("GenericType getter TypeDeclaration target must match one source-owned identifier")
        end
        call_index = parent_index[declaration_index]
        unless call_index >= 0
          raise ArgumentError.new("GenericType getter TypeDeclaration requires an exact implicit receiver-free getter Call")
        end
        call = @nodes[call_index]
        unless call.kind.call? && call.name == "getter" && call.call_form.try(&.implicit_arguments?) == true &&
               call.children.size == 1 && call.children.first == declaration.ref && !call.name_span.nil?
          raise ArgumentError.new("GenericType getter TypeDeclaration requires an exact implicit receiver-free getter Call")
        end
        body_index = parent_index[call_index]
        unless body_index >= 0 && @nodes[body_index].kind.nominal_body? &&
               @nodes[body_index].children.includes?(call.ref)
          raise ArgumentError.new("GenericType getter Call must be a direct NominalBody member")
        end
      else
        raise ArgumentError.new("GenericType TypeDeclaration requires an instance-variable field or getter target")
      end

      validate_generic_annotation_nominal_owner!(body_index, parent_index)
    end

    private def validate_generic_annotation_nominal_owner!(body_index : Int32, parent_index : Array(Int32)) : Nil
      owner_index = parent_index[body_index]
      body = @nodes[body_index]
      unless owner_index >= 0 && @nodes[owner_index].kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) &&
             @nodes[owner_index].children.last? == body.ref
        raise ArgumentError.new("GenericType requires the final NominalBody of a ModuleDef/ClassDef owner")
      end
    end

    private def validate_generic_method_owner!(slot_index : Int32, parent_index : Array(Int32), allow_visibility_wrapper : Bool) : Nil
      signature_index = if @nodes[slot_index].kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::InstanceVariableParameter)
                          parent_index[slot_index]
                        else
                          slot_index
                        end
      unless signature_index >= 0 && @nodes[signature_index].kind.method_signature?
        raise ArgumentError.new("GenericType requires a MethodSignature owner")
      end

      method_index = parent_index[signature_index]
      unless method_index >= 0
        raise ArgumentError.new("GenericType requires a direct receiver-free nominal MethodDef")
      end
      owner_validator = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      unless owner_validator.valid?(method_index, parent_index, allow_visibility_wrapper)
        raise ArgumentError.new("GenericType requires an admitted receiver-free nominal MethodDef owner")
      end
    end

    private def validate_generic_method_parameter_owner!(
      root_index : Int32,
      parameter_index : Int32,
      parent_index : Array(Int32),
    ) : Nil
      signature_index = parent_index[parameter_index]
      method_index = signature_index >= 0 ? parent_index[signature_index] : -1
      if method_index >= 0 && method_index < @nodes.size && receiver_bearing_method?(@nodes[method_index])
        unless @validated_receiver_generic_roots.includes?(root_index)
          unless @receiver_generic_owner_validator.valid_parameter_root?(root_index, parameter_index, signature_index, method_index, parent_index)
            raise ArgumentError.new("GenericType requires the exact ordinary parameter slot of a direct self-method owner")
          end
          @validated_receiver_generic_roots << root_index
        end
        return
      end

      validate_generic_method_owner!(parameter_index, parent_index, allow_visibility_wrapper: true)
    end

    private def validate_generic_method_result_owner!(
      root_index : Int32,
      signature_index : Int32,
      parent_index : Array(Int32),
    ) : Nil
      method_index = parent_index[signature_index]
      if method_index >= 0 && method_index < @nodes.size && receiver_bearing_method?(@nodes[method_index])
        unless @validated_receiver_generic_roots.includes?(root_index)
          unless @receiver_generic_owner_validator.valid_result_root?(root_index, signature_index, method_index, parent_index)
            raise ArgumentError.new("GenericType requires the final result slot of a direct self-method owner")
          end
          @validated_receiver_generic_roots << root_index
        end
        return
      end

      validate_generic_method_owner!(signature_index, parent_index, allow_visibility_wrapper: false)
    end

    private def typed_parameter_default_slot?(children : Array(NodeRef), default_ref : NodeRef, allow_self_type : Bool) : Bool
      return false unless children.size == 2 && children[1] == default_ref

      restriction = @nodes[children.first.index.to_i32]
      allowed = if allow_self_type
                  restriction.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType, SyntaxNodeKind::SelfType, SyntaxNodeKind::GenericType)
                else
                  restriction.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType)
                end
      allowed
    end

    private def nominal_body_members(node : SyntaxNode, children : Array(SyntaxNode)) : Array(SyntaxNode)
      return [] of SyntaxNode unless node.kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef, SyntaxNodeKind::EnumDef)
      return [] of SyntaxNode unless body = children.last?
      return [] of SyntaxNode unless body.kind.in?(SyntaxNodeKind::NominalBody, SyntaxNodeKind::EnumBody)

      body.children.map { |ref| @nodes[ref.index.to_i32] }
    end

    private def nominal_body_assignment_facts(node : SyntaxNode, children : Array(SyntaxNode)) : Array(NominalBodyAssignmentFact)
      return [] of NominalBodyAssignmentFact unless node.kind.nominal_body?

      children.compact_map do |member|
        next unless member.kind.assign? || member.kind.op_assign?

        target_ref = member.children.first?
        target = target_ref ? @nodes[target_ref.index.to_i32] : nil
        NominalBodyAssignmentFact.new(member, target)
      end
    end

    private def method_parameter_facts(node : SyntaxNode, children : Array(SyntaxNode)) : Array(MethodParameterFact)
      return [] of MethodParameterFact unless node.kind.method_signature?

      children.compact_map do |parameter|
        next unless parameter.kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::InstanceVariableParameter)

        parameter_children = parameter.children.map { |ref| @nodes[ref.index.to_i32] }
        first = parameter_children.first?
        default = parameter_children.find(&.kind.parameter_default?)
        restriction = first unless first.try(&.kind.parameter_default?)
        MethodParameterFact.new(parameter, restriction, default)
      end
    end

    private def validate_class_variable_assignment_ownership!(
      parent_index : Array(Int32),
      visibility_receiver_method_owner_facts : Array(VisibilityReceiverMethodOwnerFact?),
    ) : Nil
      op_assignment_validator = ClassVariableOpAssignmentOwnershipValidator.new(
        @nodes,
        parent_index,
        visibility_receiver_method_owner_facts
      )
      @nodes.each_with_index do |node, index|
        next unless node.kind.assign? || node.kind.op_assign?
        target_ref = node.children.first?
        next unless target_ref && @nodes[target_ref.index.to_i32].kind.class_variable?

        if node.kind.op_assign?
          op_assignment_validator.validate!(node, index)
          next
        end

        parent = parent_index[index]
        unless parent >= 0 && @nodes[parent].kind.nominal_body?
          raise ArgumentError.new("ClassVariable Assign must be a direct member of a uniquely owned ModuleDef/ClassDef NominalBody")
        end

        body = @nodes[parent]
        owner = parent_index[parent]
        unless owner >= 0 && @nodes[owner].kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) &&
               @nodes[owner].children.last? == body.ref
          raise ArgumentError.new("ClassVariable Assign must be a direct member of a uniquely owned ModuleDef/ClassDef NominalBody")
        end
      end
    end

    private def validate_receiver_method_ownership!(parent_index : Array(Int32)) : Array(VisibilityReceiverMethodOwnerFact?)
      owner_facts = Array(VisibilityReceiverMethodOwnerFact?).new(@nodes.size, nil)
      visibility_owner_validator = VisibilityReceiverMethodOwnershipValidator.new(@nodes, @layout)
      receiver_free_owner_validator = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      @nodes.each_with_index do |node, index|
        if node.kind.method_self_receiver?
          method_index = parent_index[index]
          unless method_index >= 0 && @nodes[method_index].kind.method_def? &&
                 @nodes[method_index].children.first? == node.ref
            raise ArgumentError.new("MethodSelfReceiver must be the first child of its MethodDef")
          end
        elsif node.kind.self_type?
          owner_index = parent_index[index]
          owner_kind = owner_index >= 0 ? @nodes[owner_index].kind : nil
          if owner_kind.try(&.method_parameter?)
            validate_self_parameter_owner!(index, owner_index, parent_index)
          else
            signature_index = owner_index
            unless signature_index >= 0 && @nodes[signature_index].kind.method_signature? &&
                   @nodes[signature_index].children.last? == node.ref
              raise ArgumentError.new("SelfType must be a MethodParameter restriction or final MethodSignature result")
            end
            method_index = parent_index[signature_index]
            receiver_ref = method_index >= 0 ? @nodes[method_index].children.first? : nil
            unless method_index >= 0 && @nodes[method_index].kind.method_def?
              raise ArgumentError.new("SelfType result requires a nominal MethodDef owner")
            end
            method = @nodes[method_index]
            if receiver_ref && @nodes[receiver_ref.index.to_i32].kind.method_self_receiver?
              unless method.children[1]? == @nodes[signature_index].ref
                raise ArgumentError.new("SelfType result requires a receiver-bearing MethodDef signature owner")
              end
            elsif method.children.first? != @nodes[signature_index].ref ||
                  !receiver_free_owner_validator.valid?(method_index, parent_index, allow_visibility_wrapper: true)
              raise ArgumentError.new("SelfType result requires a receiver-free nominal MethodDef owner")
            end
          end
        elsif node.kind.method_def? && receiver_bearing_method?(node)
          validate_receiver_method_signature!(node)
          member_index = parent_index[index]
          unless member_index >= 0
            raise ArgumentError.new("receiver-bearing MethodDef must be a direct NominalBody member")
          end

          member = @nodes[member_index]
          if member.kind.nominal_body?
            validate_receiver_nominal_body_owner!(member_index, parent_index)
          elsif member.kind.visibility_modifier?
            owner_facts[index] = visibility_owner_validator.validate!(index, member_index, parent_index)
          else
            raise ArgumentError.new("receiver-bearing MethodDef must be a direct NominalBody member")
          end
        end
      end
      owner_facts
    end

    private def validate_receiver_nominal_body_owner!(
      body_index : Int32,
      parent_index : Array(Int32),
    ) : Nil
      body = @nodes[body_index]
      owner_index = parent_index[body_index]
      unless owner_index >= 0 && @nodes[owner_index].kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) &&
             @nodes[owner_index].children.last? == body.ref
        raise ArgumentError.new("receiver-bearing MethodDef requires the final NominalBody of a ModuleDef/ClassDef owner")
      end
    end

    private def validate_receiver_method_signature!(method : SyntaxNode) : Nil
      unless method.children.size == 3
        raise ArgumentError.new("receiver-bearing MethodDef requires one signature and one body")
      end
      signature = @nodes[method.children[1].index.to_i32]
      unless signature.kind.method_signature? && !signature.children.empty?
        raise ArgumentError.new("receiver-bearing MethodDef requires a result restriction")
      end

      result = @nodes[signature.children.last.index.to_i32]
      unless result.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType, SyntaxNodeKind::SelfType, SyntaxNodeKind::GenericType)
        raise ArgumentError.new("receiver-bearing MethodDef requires a Path, NilableType, SelfType, or GenericType result")
      end

      parameter_refs = signature.children[0...-1]
      parameter_refs.each do |parameter_ref|
        parameter = @nodes[parameter_ref.index.to_i32]
        unless parameter.kind.method_parameter? && parameter.children.size == 1
          raise ArgumentError.new("receiver-bearing MethodDef parameters must be typed ordinary identifiers without defaults")
        end
        restriction = @nodes[parameter.children.first.index.to_i32]
        unless restriction.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::NilableType, SyntaxNodeKind::GenericType)
          raise ArgumentError.new("receiver-bearing MethodDef parameters require one Path, NilableType, or GenericType restriction")
        end
      end
    end

    private def validate_self_parameter_owner!(self_index : Int32, parameter_index : Int32, parent_index : Array(Int32)) : Nil
      parameter = @nodes[parameter_index]
      has_optional_default = parameter.children.size == 2 && @nodes[parameter.children[1].index.to_i32].kind.parameter_default?
      unless parameter.kind.method_parameter? && (parameter.children.size == 1 || has_optional_default) && parameter.children.first == @nodes[self_index].ref
        raise ArgumentError.new("SelfType parameter must be the restriction child of MethodParameter, optionally followed by a default")
      end

      signature_index = parent_index[parameter_index]
      unless signature_index >= 0 && @nodes[signature_index].kind.method_signature?
        raise ArgumentError.new("SelfType parameter requires a MethodSignature owner")
      end
      method_index = parent_index[signature_index]
      unless method_index >= 0
        raise ArgumentError.new("SelfType parameter requires a receiver-free MethodDef owner")
      end
      method = @nodes[method_index]
      body_ref = method.children.last?
      unless method.kind.method_def? && method.children.size == 2 &&
             method.children.first == @nodes[signature_index].ref && body_ref &&
             @nodes[body_ref.index.to_i32].kind.method_body?
        raise ArgumentError.new("SelfType parameter requires a receiver-free MethodDef owner")
      end

      body_index = parent_index[method_index]
      unless body_index >= 0 && @nodes[body_index].kind.nominal_body?
        raise ArgumentError.new("SelfType parameter MethodDef must be a direct NominalBody member")
      end
      body = @nodes[body_index]
      owner_index = parent_index[body_index]
      unless owner_index >= 0
        raise ArgumentError.new("SelfType parameter requires the final NominalBody of a ModuleDef/ClassDef owner")
      end
      owner = @nodes[owner_index]
      unless owner.kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) && owner.children.last? == body.ref
        raise ArgumentError.new("SelfType parameter requires the final NominalBody of a ModuleDef/ClassDef owner")
      end
    end

    private def receiver_bearing_method?(node : SyntaxNode) : Bool
      first = node.children.first?
      first ? @nodes[first.index.to_i32].kind.method_self_receiver? : false
    end
  end
end
