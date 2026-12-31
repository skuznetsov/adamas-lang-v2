require "set"

module AdamasV2
  # Validates the completed immutable arena before SyntaxTree publishes it.
  # It owns cross-node topology and orders shape checks after ref/slot checks.
  private class SyntaxTreeValidator
    @shape_validator : SyntaxNodeShapeValidator?
    @if_chain_source_index : IfChainSourceIndex?
    @prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator?
    @root_callable_owner_validator : ReturnWhileOwnershipValidator?

    def initialize(
      @revision : SourceRevision,
      @arena_id : ArenaId,
      @root : NodeRef,
      @nodes : Array(SyntaxNode),
      @language_profile : SourceLanguageProfile,
    )
      @shape_validator = nil.as(SyntaxNodeShapeValidator?)
      @if_chain_source_index = nil.as(IfChainSourceIndex?)
      @prefix_loop_source_shape_validator = nil.as(PrefixLoopSourceShapeValidator?)
      @root_callable_owner_validator = nil.as(ReturnWhileOwnershipValidator?)
      @layout = SyntaxSourceLayout.new(@revision, @nodes, language_profile: @language_profile)
    end

    def validate! : Tuple(Set(NodeRef), Set(NodeRef), Set(NodeRef), Set(NodeRef), Array(SyntaxNode), Set(NodeRef), Hash(String, SourceSpan)?)
      @arena_id.validate_for!(@revision)
      @root.validate_for!(@arena_id, @nodes.size.to_i64)
      raise ArgumentError.new("syntax tree root must be the final arena node") unless @root.index == @nodes.size.to_i64 - 1

      # Validate every node and metadata span before constructing source indexes
      # or invoking any source-layout helper that reads bytes.
      @nodes.each_with_index do |node, index|
        node.ref.validate_for!(@arena_id, @nodes.size.to_i64)
        node.span.validate_for!(@revision)
        if node.kind.membership? && !@language_profile.experimental_adamas?
          raise ArgumentError.new("Membership requires the experimental Adamas source profile")
        end
        if node.kind.named_constraint? && !@language_profile.experimental_adamas?
          raise ArgumentError.new("NamedConstraint requires the experimental Adamas source profile")
        end
        unless @language_profile.experimental_adamas?
          if CallableTypeFormals.inline_binder?(node) || AdamasGenericHeader.type_binder?(node)
            raise ArgumentError.new("explicit type binders require the experimental Adamas source profile")
          end
          if AdamasGenericHeader.of_application?(node)
            raise ArgumentError.new("'of' type applications require the experimental Adamas source profile")
          end
        end
        node.name_span.try(&.validate_for!(@revision))
        node.end_span.try(&.validate_for!(@revision))
        node.header_span.try(&.validate_for!(@revision))
        node.multi_assignment_layout.try(&.assignment_span.validate_for!(@revision))
        node.external_parameter_name.try(&.span.validate_for!(@revision))
        node.block_parameters.each { |parameter| validate_block_parameter_spans!(parameter) }
        raise ArgumentError.new("syntax node ref index must match its arena slot") unless node.ref.index == index.to_i64
        if !node.kind.block? && !node.block_parameters.empty?
          raise ArgumentError.new("only Block nodes may carry block-parameter metadata")
        end
        if node.header_span && !node.kind.in?(SyntaxNodeKind::Block, SyntaxNodeKind::BeginExpression, SyntaxNodeKind::ExceptionHandler,
             SyntaxNodeKind::RescueArm, SyntaxNodeKind::ExceptionElseArm, SyntaxNodeKind::ExceptionEnsureArm,
             SyntaxNodeKind::BeginRescue, SyntaxNodeKind::BeginEnsure, SyntaxNodeKind::EnsureArm,
             SyntaxNodeKind::MethodBlockParameter, SyntaxNodeKind::ProcType, SyntaxNodeKind::StringInterpolationExpression,
             SyntaxNodeKind::Yield)
          raise ArgumentError.new("only source-owned header nodes may carry a header span")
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
        if node.kind.responds_to_predicate? && !@language_profile.experimental_adamas? &&
           children[1]?.try(&.kind.nonempty_array_literal?)
          raise ArgumentError.new("responds_to? selector lists require the experimental Adamas source profile")
        end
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

      validate_valued_enum_member_owners!(parent_index)
      validate_enum_payload_field_owners!(parent_index)

      # Authenticate MultiAssign metadata before constructing any other
      # source index. This proves its local target/value split and punctuation;
      # statement membership is checked after source-owned body routes exist.
      MultiAssignmentSourceValidator.new(@revision, @nodes).validate!

      raise ArgumentError.new("syntax tree arena belongs to another revision") unless @revision.valid_utf8?
      @if_chain_source_index = IfChainSourceIndex.new(@revision, @nodes, @layout.logical_word_starts, experimental_adamas: @layout.experimental_adamas?)
      @prefix_loop_source_shape_validator = PrefixLoopSourceShapeValidator.new(
        @revision,
        @layout,
        @nodes,
        @if_chain_source_index.not_nil!,
      )
      @root_callable_owner_validator = ReturnWhileOwnershipValidator.new(
        @revision,
        @nodes,
        @root,
        @language_profile,
        layout: @layout,
      )
      call_block_source_shape_validator = CallBlockSourceShapeValidator.new(@revision, @layout, @nodes)
      authorized_ffi_type_refs = LibSourceOwnershipValidator.new(@revision, @nodes, @layout)
        .validate_ownership!(parent_index)
      aggregate_type_refs, authorized_lib_include_refs = LibAggregateOwnershipValidator.new(@revision, @nodes, @layout)
        .validate_ownership!(parent_index)
      aggregate_type_refs.each { |ref| authorized_ffi_type_refs.add(ref) }
      @shape_validator = SyntaxNodeShapeValidator.new(
        @revision,
        @nodes,
        call_block_source_shape_validator,
        @prefix_loop_source_shape_validator.not_nil!,
        source_layout: @layout,
        authorized_ffi_type_refs: authorized_ffi_type_refs,
        parent_index: parent_index,
      )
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
      validate_block_argument_ownership!(parent_index)
      validate_call_argument_splat_ownership!(parent_index)
      validate_forall_type_parameter_ownership!(parent_index)
      validate_named_constraint_ownership!(parent_index)
      AdamasFailureSyntax.validate_ownership!(@revision, @root, @nodes, parent_index) if @language_profile.experimental_adamas?
      adamas_callback_refs = if @language_profile.experimental_adamas?
                               AdamasTypeBinderOwnership.new(@root, @nodes).validate!(parent_index)
                             else
                               Set(NodeRef).new
                             end
      validate_method_splat_ownership!(parent_index)
      validate_method_signature_body_separators!
      MacroExpressionOwnershipValidator.new(@layout, @nodes).validate_ownership!(parent_index)

      TypeAliasOwnershipValidator.new(@revision, @root, @nodes, @language_profile).validate_ownership!(parent_index)

      named_call_source_index = @layout.named_call_arguments_source_index
      nominal_body_source_owner_fact = NominalBodySourceOwnerFact.new(@revision, @nodes, named_call_source_index, @language_profile)
      if @nodes.any? { |node| node.kind.include? || node.kind.extend? }
        NominalMixinOwnershipValidator.new(
          @revision,
          @nodes,
          named_call_source_index,
          nominal_body_source_owner_fact,
          authorized_lib_include_refs
        )
          .validate_ownership!(parent_index)
      end
      if @nodes.any? { |node| node.kind.call? && node.name == "super" }
        ParenthesizedSuperOwnerFact.new(
          @revision,
          @nodes,
          named_call_source_index,
          nominal_body_source_owner_fact,
        )
          .validate_ownership!(parent_index)
      end
      exception_handler_source_index = ExceptionHandlerSourceIndex.new(@revision, named_call_source_index)
      exception_handler_owner = ExceptionHandlerOwnershipValidator.new(
        @revision,
        @nodes,
        @root,
        exception_handler_source_index
      )
      exception_handler_owner.validate_ownership!(parent_index)
      YieldOwnershipValidator.new(
        @revision,
        @nodes,
        @root,
        exception_handler_source_index
      ).validate_ownership!

      named_call_argument_members = NamedCallArgumentsOwnerValidator.new(
        @revision,
        @nodes,
        @root,
        named_call_source_index,
        exception_handler_owner
      ).validate_ownership!(parent_index)

      MethodKeywordSeparatorOwnershipValidator.new(@nodes, @layout).validate_ownership!(parent_index)
      MethodBlockParameterOwnershipValidator.new(
        @nodes,
        @layout,
        authorized_ffi_type_refs,
        aggregate_type_refs,
        adamas_callback_refs
      ).validate_ownership!(parent_index)
      call_block_owner = CallBlockOwnerValidator.new(
        @revision,
        @nodes,
        @root,
        call_block_source_shape_validator,
        prefix_loop_source_shape_validator: @prefix_loop_source_shape_validator.not_nil!,
      )
      authenticated_brace_call_block_routes = call_block_owner.validate_ownership!(parent_index)
      authenticated_common_call_block_routes = call_block_owner.common_owner_route_mask
      method_body_brace_call_block_routes = call_block_owner.method_body_route_mask

      # IsAPredicate's receiver/type shape is checked in the shared node-shape
      # pass. Its type child is constrained to slot 1 by the recursive type
      # root-slot guard below; parent expressions use ordinary expression slots.
      ShorthandBlockOwnershipValidator.new(@revision, @nodes).validate_ownership!(parent_index)
      validate_parameter_default_ownership!(parent_index)
      validate_multiline_default_and_ivar_method_owner!(parent_index)
      visibility_receiver_method_owner_facts = validate_receiver_method_ownership!(parent_index)
      PropertyMemberOwnershipValidator.new(@revision, @nodes).validate_ownership!(parent_index)
      validate_type_declaration_owners!(parent_index, nominal_body_source_owner_fact)
      ConstantAssignmentOwnershipValidator.new(@revision, @nodes).validate_ownership!(parent_index)
      NamedTypeArgumentOwnershipValidator.new(@nodes).validate_ownership!(parent_index)
      validate_recursive_type_child_ownership!(parent_index, authorized_ffi_type_refs)
      validate_call_block_parents!(parent_index)
      @shape_validator.not_nil!.validate_case_ownership!(parent_index)
      BreakNextSourceRoleValidator.new(@revision, @nodes, @layout).validate_ownership!(parent_index)
      TypedLocalDeclarationOwnershipValidator.new(@nodes).validate_ownership!(parent_index)
      validate_class_variable_op_assignment_ownership!(parent_index, visibility_receiver_method_owner_facts)
      AssignmentSourceAssociationValidator.new(@nodes, parent_index).validate!
      root_c_exports = [] of SyntaxNode
      module_exports = Set(NodeRef).new
      if @language_profile.experimental_adamas?
        root = @nodes[@root.index.to_i32]
        root_members = (root.kind.expressions? ? root.children : [@root]).map { |ref| @nodes[ref.index.to_i32] }
        async_workers = {} of String => SourceSpan
        module_imports = Set(NodeRef).new
        @nodes.each_with_index do |node, index|
          direct_root = node.ref == @root || (root.kind.expressions? && parent_index[index] == @root.index.to_i32)
          if module_export_keyword_start(node)
            callable = node.kind.function_def? || node.kind.method_def?
            if !direct_root || (callable && !@root_callable_owner_validator.not_nil!.valid_root_callable_owner?(index, parent_index))
              raise ArgumentError.new("module export requires a direct, source-owned supported root declaration")
            end
            module_exports << node.ref
          end
          if node.kind.require? && (value = node.value) && @layout.import_span?(node.span, value)
            raise ArgumentError.new("import requires a direct root statement") unless direct_root
            module_imports << node.ref
          end
          if node.kind.in?(SyntaxNodeKind::FunctionDef, SyntaxNodeKind::MethodDef)
            if @layout.detached_async_prefix?(node.span.start_byte)
              raise ArgumentError.new("async def must own its prefix")
            end
            if @layout.detached_export_prefix?(node.span.start_byte)
              raise ArgumentError.new("export def must own its prefix")
            end
            next unless @layout.async_def_keyword_start(node.span.start_byte, node.span.end_byte) ||
                        @layout.export_async_def_keyword_start(node.span.start_byte, node.span.end_byte)
            unless @root_callable_owner_validator.not_nil!.valid_root_callable_owner?(index, parent_index)
              raise ArgumentError.new("async def requires a direct, source-owned root worker")
            end
            async_workers[node.name.not_nil!] = node.span
          elsif node.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::EnumDef, SyntaxNodeKind::TypeAlias) &&
                @layout.detached_export_prefix?(node.span.start_byte)
            raise ArgumentError.new("export declaration must own its prefix")
          end
        end
        candidates = [] of SyntaxNode
        root_members.each do |node|
          next unless node.kind.function_def?
          next unless @root_callable_owner_validator.not_nil!.valid_root_c_export?(node.ref.index.to_i32, parent_index)

          candidates << node
        end
        if (!candidates.empty? || !async_workers.empty? || !module_exports.empty? || !module_imports.empty?) &&
           !root_statement_sequence_source_owned?(root_members)
          owner = if !candidates.empty?
                    "root C exports"
                  elsif !module_exports.empty?
                    "module exports"
                  elsif !module_imports.empty?
                    "module imports"
                  else
                    "async workers"
                  end
          raise ArgumentError.new("#{owner} require a source-authenticated root statement sequence")
        end
        root_c_exports = candidates
      end
      if_chain_members = IfChainOwnershipValidator.new(
        @revision,
        @nodes,
        @if_chain_source_index.not_nil!
      ).validate_ownership!

      receiver_brace_members = ReceiverBracePostfixControlOwnerValidator.new(
        @nodes,
        authenticated_common_call_block_routes,
        call_block_source_shape_validator
      ).project_members

      proc_if_consumer_members = IfProcConsumerProjection.new(
        @revision,
        @nodes,
        @root,
        @if_chain_source_index.not_nil!
      ).validate_ownership!(parent_index)
      ProcLiteralOwnershipValidator.new(
        @revision,
        @nodes,
        @root,
        exception_handler_owner,
        authenticated_brace_call_block_routes,
        call_block_source_shape_validator,
        authenticated_common_call_block_routes,
        language_profile: @language_profile,
        source_layout: @layout,
      ).validate_ownership!(parent_index)

      if @nodes.any? { |node| node.kind.multi_assign? }
        statement_membership = StatementMembershipIndex.new(
          @revision,
          @nodes,
          @root,
          parent_index,
          if_chain_members,
          @prefix_loop_source_shape_validator.not_nil!,
          exception_handler_owner,
          authenticated_common_call_block_routes,
        )
        MultiAssignmentOwnershipValidator.new(@nodes, statement_membership).validate_ownership!
      end

      NominalBodyBindingValidator.new(@revision, @nodes, @root).validate!
      ProcLiteralBodyBindingValidator.new(
        @revision,
        @nodes,
        @root,
        call_block_source_shape_validator,
        exception_handler_owner,
        call_block_owner.parameter_names_by_method,
        method_body_brace_call_block_routes,
        language_profile: @language_profile,
        prefix_loop_source_shape_validator: @prefix_loop_source_shape_validator.not_nil!,
      ).validate!

      {if_chain_members, receiver_brace_members, proc_if_consumer_members, named_call_argument_members, root_c_exports, module_exports, async_workers}
    end

    private def validate_block_argument_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.block_argument?

        parent = parent_index[index]
        next if parent >= 0 && valid_block_argument_parent?(@nodes[parent], node)

        raise ArgumentError.new("BlockArgument must be the final argument of a supported Call")
      end
    end

    private def root_statement_sequence_source_owned?(root_members : Array(SyntaxNode)) : Bool
      cursor = 0_i64
      root_members.each do |node|
        return false unless node.span.start_byte >= cursor &&
                            @layout.skip_complete_control_separators(cursor, node.span.start_byte) == node.span.start_byte
        cursor = node.span.end_byte
      end
      @layout.skip_control_separators(cursor, @revision.byte_size) == @revision.byte_size
    rescue ArgumentError
      false
    end

    private def module_export_keyword_start(node : SyntaxNode) : Int64?
      case node.kind
      when .function_def?, .method_def?
        ending_start = node.span.end_byte - "end".bytesize.to_i64
        @layout.export_def_keyword_start(node.span.start_byte, ending_start)
      when .class_def?
        node.is_struct ? @layout.export_declaration_keyword_start(node.span.start_byte, node.span.end_byte, "struct") : nil
      when .enum_def?
        @layout.export_declaration_keyword_start(node.span.start_byte, node.span.end_byte, "enum")
      when .type_alias?
        @layout.export_declaration_keyword_start(node.span.start_byte, node.span.end_byte, "alias")
      else
        nil
      end
    end

    private def validate_call_argument_splat_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.call_argument_splat?

        parent = parent_index[index]
        unless parent >= 0 && @nodes[parent].kind.call?
          raise ArgumentError.new("CallArgumentSplat must occupy a source-owned Call argument slot")
        end
      end

      @nodes.each do |parent|
        next unless parent.kind.call?

        form = parent.call_form
        children = parent.children
        children.each_with_index do |child_ref, child_index|
          next unless @nodes[child_ref.index.to_i32].kind.call_argument_splat?
          next if valid_call_argument_splat_child_slot?(children, form, child_index)

          raise ArgumentError.new("CallArgumentSplat must occupy a source-owned Call argument slot")
        end
      end
    end

    private def valid_call_argument_splat_child_slot?(
      children : Array(NodeRef),
      form : CallForm?,
      child_index : Int32,
    ) : Bool
      child_ref = children[child_index]?
      return false unless child_ref && form

      case form
      when CallForm::ParenthesizedDirect, CallForm::ImplicitArguments
        true
      when CallForm::ReceiverParenthesized, CallForm::ReceiverCommandArguments,
           CallForm::IndexRead, CallForm::IndexReadSafe
        children.first? != child_ref
      when CallForm::ParenthesizedDirectShorthand
        children.last? != child_ref
      when CallForm::ReceiverParenthesizedShorthandWithArguments
        children.first? != child_ref && children.last? != child_ref
      when CallForm::IndexWrite
        children.size == 3 && children[1]? == child_ref
      else
        false
      end
    end

    private def valid_block_argument_parent?(parent : SyntaxNode, block_argument : SyntaxNode) : Bool
      parent.kind.call? &&
        parent.children.last? == block_argument.ref &&
        parent.call_form.try(&.in?(CallForm::ParenthesizedDirect, CallForm::ReceiverParenthesized,
          CallForm::ImplicitArguments, CallForm::ReceiverCommandArguments)) == true
    end

    private def validate_method_signature_body_separators! : Nil
      @nodes.each do |method|
        next unless method.kind.method_def?

        children = method.children.map { |child| @nodes[child.index.to_i32] }
        signature = children.find(&.kind.method_signature?)
        body = children.find(&.kind.method_body?)
        unless signature && body &&
               @layout.complete_statement_separator_gap?(signature.span.end_byte, body.span.start_byte)
          raise ArgumentError.new("MethodDef requires a complete source separator between its signature and body")
        end
      end
    end

    private def validate_call_block_parents!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.block?

        parent = parent_index[index]
        unless parent >= 0 && @nodes[parent].kind.call_with_block? &&
               @nodes[parent].children.last? == node.ref
          raise ArgumentError.new("Block must be the second child of one CallWithBlock owner")
        end
      end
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
        typed_method_default = parameter.kind.method_parameter? && typed_parameter_default_slot?(children, node.ref)
        typed_instance_variable_default = parameter.kind.instance_variable_parameter? && typed_parameter_default_slot?(children, node.ref)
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
          formal = @nodes[ref.index.to_i32]
          parameter = if formal.kind.method_splat_parameter?
                        formal.children.first?.try { |child| @nodes[child.index.to_i32] }
                      else
                        formal
                      end
          !parameter.nil? && (parameter.kind.instance_variable_parameter? ||
            (parameter.kind.method_parameter? && parameter.children.any? { |child| @nodes[child.index.to_i32].kind.parameter_default? }))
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
        # The ordinary MethodSignature shape validator has already authenticated
        # multiline parameter/default layout. Receiver ownership is checked in
        # the following pass, where the exact direct or visibility-wrapped
        # NominalBody source owner is available.
        next if receiver_bearing_method?(method) && method.children[1]? == signature.ref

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

    private def validate_recursive_type_child_ownership!(
      parent_index : Array(Int32),
      authorized_ffi_type_refs : Set(NodeRef),
    ) : Nil
      @nodes.each_with_index do |node, index|
        if node.kind.wildcard_type? && !valid_wildcard_source_role?(index, parent_index)
          raise ArgumentError.new("WildcardType must occupy an authenticated common type child slot")
        end
        next if authorized_ffi_type_refs.includes?(node.ref)
        if node.kind.self_type? || node.kind.wildcard_type?
          unless valid_common_type_root_chain?(index, parent_index)
            if node.kind.self_type?
              raise ArgumentError.new("SelfType must occupy an authenticated common type child slot")
            else
              raise ArgumentError.new("WildcardType must occupy an authenticated common type child slot")
            end
          end
          next
        end
        next unless recursive_type_constructor?(node)

        owner_index = parent_index[index]
        if node.kind.union_type? && !is_a_union_type_target?(node, owner_index)
          union_children = node.children.map { |child| @nodes[child.index.to_i32] }
          unless @layout.valid_common_type_union_separator_gaps?(union_children)
            raise ArgumentError.new("common type Union separators must not cross a line terminator before the pipe")
          end
        end
        root_path_only_nilable = index == @root.index.to_i32 && node.kind.nilable_type? && path_through_nilable?(index)
        unless root_path_only_nilable || owner_index >= 0 &&
               valid_recursive_type_child_edge?(index, owner_index, parent_index)
          raise ArgumentError.new("recursive type constructors must occupy a type child slot")
        end
      end
    end

    private def valid_wildcard_source_role?(index : Int32, parent_index : Array(Int32)) : Bool
      wildcard = @nodes[index]?
      return false unless wildcard && wildcard.kind.wildcard_type?
      return true if @layout.valid_discard_target_token?(wildcard.span)

      owner_index = parent_index[index]?
      return false unless owner_index && owner_index >= 0

      owner = @nodes[owner_index]?
      return false unless owner

      owner.kind.nilable_type? && owner.children.size == 1 && owner.children.first == wildcard.ref &&
        @layout.valid_nilable_wildcard_type_layout?(wildcard.span, owner.span)
    end

    # SelfType and WildcardType are leaves of the shared recursive type
    # grammar. Authenticate each transparent type wrapper on the path to the
    # owned type slot so either leaf cannot escape into an expression child
    # or a generic path head.
    private def valid_common_type_root_chain?(type_index : Int32, parent_index : Array(Int32)) : Bool
      current_index = type_index
      loop do
        owner_index = parent_index[current_index]?
        return false unless owner_index && owner_index >= 0
        current = @nodes[current_index]?
        owner = @nodes[owner_index]?
        return false unless current && owner
        slot = owner.children.index(current.ref)
        return false unless slot

        if recursive_type_constructor?(owner) || owner.kind.named_type_argument?
          return false unless valid_recursive_type_child_edge?(current_index, owner_index, parent_index)
          current_index = owner_index
        else
          return false unless current.kind.common_type_root?
          return valid_recursive_type_root_slot?(owner, slot, owner_index, parent_index)
        end
      end
    end

    private def is_a_union_type_target?(node : SyntaxNode, owner_index : Int32) : Bool
      return false if owner_index < 0

      owner = @nodes[owner_index]
      owner.kind.is_a_predicate? && owner.children.size == 2 && owner.children[1] == node.ref
    end

    private def path_through_nilable?(index : Int32) : Bool
      cursor = @nodes[index]?
      return false unless cursor
      loop do
        return true if cursor.kind.path?
        return false unless cursor.kind.nilable_type? && cursor.children.size == 1
        child = @nodes[cursor.children.first.index.to_i32]?
        return false unless child
        cursor = child
      end
    end

    private def recursive_type_constructor?(node : SyntaxNode) : Bool
      node.kind.in?(SyntaxNodeKind::GenericType, SyntaxNodeKind::NilableType,
        SyntaxNodeKind::GroupedType, SyntaxNodeKind::UnionType, SyntaxNodeKind::TupleType,
        SyntaxNodeKind::PointerType, SyntaxNodeKind::StaticArrayType)
    end

    private def valid_recursive_type_child_edge?(
      child_index : Int32,
      owner_index : Int32,
      parent_index : Array(Int32),
    ) : Bool
      child = @nodes[child_index]
      owner = @nodes[owner_index]
      slot = owner.children.index(child.ref)
      return false unless slot

      case owner.kind
      when .nilable_type?, .grouped_type?, .pointer_type?
        owner.children.size == 1 && slot == 0
      when .union_type?
        slot >= 0
      when .tuple_type?
        common_type_root_child?(owner.children, slot)
      when .static_array_type?
        owner.children.size == 2 && slot.in?(0, 1) && common_type_root_child?(owner.children, slot)
      when .custom_collection_literal?
        owner.children.size == 2 && slot == 0 && custom_collection_type_head?(owner.children, slot)
      when .generic_type?
        slot > 0
      when .named_type_argument?
        return false unless owner.children.size == 1 && slot == 0
        generic_index = parent_index[owner_index]?
        return false unless generic_index && generic_index >= 0
        generic = @nodes[generic_index]
        generic.kind.generic_type? && generic.children.index(owner.ref).try { |generic_slot| generic_slot > 0 } == true
      else
        valid_recursive_type_root_slot?(owner, slot, owner_index, parent_index)
      end
    end

    private def valid_recursive_type_root_slot?(
      owner : SyntaxNode,
      slot : Int32,
      owner_index : Int32,
      parent_index : Array(Int32),
    ) : Bool
      children = owner.children
      case owner.kind
      when .generic_application?
        # GenericApplicationShapeValidator has already authenticated that
        # every child after the Path base is a source-owned type argument.
        slot > 0
      when .typed_hash_literal?
        children.size == 3 && slot.in?(1, 2) && common_type_root_child?(children, slot)
      when .is_a_predicate?
        children.size == 2 && slot == 1
      when .parameter?, .proc_literal_parameter?
        children.size == 1 && slot == 0 &&
          (owner.kind.parameter? ? valid_function_parameter_owner?(owner_index, parent_index) : valid_proc_literal_parameter_owner?(owner_index, parent_index))
      when .method_parameter?
        (children.size == 1 || children.size == 2 && @nodes[children[1].index.to_i32].kind.parameter_default?) && slot == 0 &&
          valid_method_parameter_owner?(owner_index, parent_index)
      when .instance_variable_parameter?
        (children.size == 1 || children.size == 2 && @nodes[children[1].index.to_i32].kind.parameter_default?) && slot == 0 &&
          valid_instance_variable_parameter_owner?(owner_index, parent_index)
      when .function_signature?
        result_index = children.size - 1
        result_index -= 1 if result_index >= 0 && @nodes[children[result_index].index.to_i32].kind.no_raise_restriction?
        result_index -= 1 if result_index >= 0 && @nodes[children[result_index].index.to_i32].kind.no_alloc_restriction?
        result_index >= 0 && slot == result_index && valid_function_signature_owner?(owner_index, parent_index)
      when .method_signature?
        slot == method_signature_result_index(owner) && valid_method_signature_owner?(owner_index, parent_index)
      when .named_constraint?
        children.size == 2 && slot.in?(0, 1) && common_type_root_child?(children, slot)
      when .failure_restriction?
        slot == 0
      when .method_block_parameter?
        children.size == 1 && slot == 0 && common_type_root_child?(children, slot) &&
          valid_method_block_common_type_owner?(owner_index, parent_index)
      when .proc_type_inputs?
        common_type_root_child?(children, slot) &&
          (valid_method_block_proc_inputs_owner?(owner_index, parent_index) ||
            valid_type_alias_proc_inputs_owner?(owner_index, parent_index) ||
            valid_lib_type_def_proc_inputs_owner?(owner_index, parent_index))
      when .proc_type?
        children.size == 2 && slot == 1 && common_type_root_child?(children, slot) &&
          (valid_method_block_proc_type_owner?(owner_index, parent_index) ||
            valid_type_alias_proc_type_owner?(owner_index, parent_index) ||
            valid_lib_type_def_proc_type_owner?(owner_index, parent_index))
      when .enum_payload_field?
        children.size == 1 && slot == 0 && common_type_root_child?(children, slot)
      when .type_declaration?
        (children.size == 2 || children.size == 3) && slot == 1
      when .typed_local_declaration?
        (children.size == 2 || children.size == 3) && slot == 1
      when .type_alias?
        children.size == 2 && slot == 1
      when .lib_type_def?
        children.size == 2 && slot == 1
      when .include?
        children.size == 1 && slot == 0
      when .extend?
        children.size == 1 && slot == 0
      when .array_literal?
        !children.empty? && slot == children.size - 1
      when .hash_literal?
        children.size == 2 && slot.in?(0, 1)
      when .nilable_cast?
        children.size == 2 && slot == 1 && path_through_nilable?(children[slot].index.to_i32)
      when .cast?
        children.size == 2 && slot == 1
      else
        false
      end
    end

    private def common_type_root_child?(children : Array(NodeRef), slot : Int32) : Bool
      return false if slot < 0
      child_ref = children[slot]?
      return false unless child_ref
      child = @nodes[child_ref.index.to_i32]?
      child ? child.kind.common_type_root? : false
    end

    private def custom_collection_type_head?(children : Array(NodeRef), slot : Int32) : Bool
      return false if slot != 0
      child_ref = children[slot]?
      return false unless child_ref
      child = @nodes[child_ref.index.to_i32]?
      child ? child.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType) : false
    end

    # MethodBlockParameterOwnershipValidator runs before this recursive-type
    # pass and authenticates the receiver-free or direct-self method route.
    # Recheck the exact ProcType slot chain here so recursive common types
    # cannot gain another type parent through this allowance.
    private def valid_method_block_proc_inputs_owner?(inputs_index : Int32, parent_index : Array(Int32)) : Bool
      proc_index = parent_index[inputs_index]?
      return false unless proc_index && proc_index >= 0
      proc_type = @nodes[proc_index]
      return false unless proc_type.kind.proc_type? && proc_type.children.first? == @nodes[inputs_index].ref

      valid_method_block_proc_type_owner?(proc_index, parent_index)
    end

    private def valid_type_alias_proc_inputs_owner?(inputs_index : Int32, parent_index : Array(Int32)) : Bool
      proc_index = parent_index[inputs_index]?
      return false unless proc_index && proc_index >= 0
      proc_type = @nodes[proc_index]
      proc_type.kind.proc_type? && proc_type.children.first? == @nodes[inputs_index].ref &&
        valid_type_alias_proc_type_owner?(proc_index, parent_index)
    end

    private def valid_lib_type_def_proc_inputs_owner?(inputs_index : Int32, parent_index : Array(Int32)) : Bool
      proc_index = parent_index[inputs_index]?
      return false unless proc_index && proc_index >= 0
      proc_type = @nodes[proc_index]
      proc_type.kind.proc_type? && proc_type.children.first? == @nodes[inputs_index].ref &&
        valid_lib_type_def_proc_type_owner?(proc_index, parent_index)
    end

    # TypeAliasOwnershipValidator has already proven that the TypeAlias is a
    # source-authenticated declaration with this exact direct RHS child.
    private def valid_type_alias_proc_type_owner?(proc_index : Int32, parent_index : Array(Int32)) : Bool
      proc_type = @nodes[proc_index]?
      return false unless proc_type && proc_type.kind.proc_type?
      alias_index = parent_index[proc_index]?
      return false unless alias_index && alias_index >= 0
      type_alias = @nodes[alias_index]?
      return false unless type_alias
      type_alias.kind.type_alias? && type_alias.children.size == 2 && type_alias.children[1]? == proc_type.ref
    end

    # LibSourceOwnershipValidator has already authenticated the source-owned
    # LibTypeDef before this direct RHS route reaches the recursive type pass.
    private def valid_lib_type_def_proc_type_owner?(proc_index : Int32, parent_index : Array(Int32)) : Bool
      proc_type = @nodes[proc_index]?
      return false unless proc_type && proc_type.kind.proc_type?
      declaration_index = parent_index[proc_index]?
      return false unless declaration_index && declaration_index >= 0
      declaration = @nodes[declaration_index]?
      declaration ? declaration.kind.lib_type_def? && declaration.children.size == 2 && declaration.children[1]? == proc_type.ref : false
    end

    private def valid_method_block_proc_type_owner?(proc_index : Int32, parent_index : Array(Int32)) : Bool
      formal_index = parent_index[proc_index]?
      return false unless formal_index && formal_index >= 0
      formal = @nodes[formal_index]
      return false unless formal.kind.method_block_parameter? && formal.children.size == 1 &&
                          formal.children.first? == @nodes[proc_index].ref

      signature_index = parent_index[formal_index]?
      return false unless signature_index && signature_index >= 0
      signature = @nodes[signature_index]
      return false unless signature.kind.method_signature? && signature.children.includes?(formal.ref)

      method_index = parent_index[signature_index]?
      return false unless method_index && method_index >= 0
      method = @nodes[method_index]
      method.kind.method_def? && method.children.includes?(signature.ref)
    end

    private def valid_method_block_common_type_owner?(formal_index : Int32, parent_index : Array(Int32)) : Bool
      formal = @nodes[formal_index]?
      return false unless formal && formal.kind.method_block_parameter? && formal.children.size == 1
      type_index = formal.children.first.index.to_i32
      type = @nodes[type_index]?
      return false unless type && type.kind.common_type_root? && parent_index[type_index]? == formal_index

      signature_index = parent_index[formal_index]?
      return false unless signature_index && signature_index >= 0
      signature = @nodes[signature_index]
      return false unless signature.kind.method_signature? && signature.children.includes?(formal.ref)

      method_index = parent_index[signature_index]?
      return false unless method_index && method_index >= 0
      method = @nodes[method_index]
      method.kind.method_def? && method.children.includes?(signature.ref)
    end

    private def valid_function_parameter_owner?(parameter_index : Int32, parent_index : Array(Int32)) : Bool
      signature_index = parent_index[parameter_index]?
      return false unless signature_index && signature_index >= 0
      signature = @nodes[signature_index]
      return false unless signature.kind.function_signature?
      slot = signature.children.index(@nodes[parameter_index].ref)
      return false unless slot && slot < signature.children.size - 1
      valid_function_signature_owner?(signature_index, parent_index)
    end

    private def valid_function_signature_owner?(signature_index : Int32, parent_index : Array(Int32)) : Bool
      function_index = parent_index[signature_index]?
      return false unless function_index && function_index >= 0
      function = @nodes[function_index]
      return false unless function.kind.function_def? && function.children.size == 2 &&
                          function.children.first == @nodes[signature_index].ref &&
                          @nodes[function.children[1].index.to_i32].kind.function_body?

      @root_callable_owner_validator.not_nil!.valid_root_callable_owner?(function_index, parent_index)
    end

    private def valid_proc_literal_parameter_owner?(parameter_index : Int32, parent_index : Array(Int32)) : Bool
      proc_index = parent_index[parameter_index]?
      return false unless proc_index && proc_index >= 0
      proc_literal = @nodes[proc_index]
      return false unless proc_literal.kind.proc_literal?
      slot = proc_literal.children.index(@nodes[parameter_index].ref)
      return false unless slot
      slot > 0 && slot < proc_literal.children.size - 1
    end

    private def valid_method_parameter_owner?(parameter_index : Int32, parent_index : Array(Int32)) : Bool
      location = method_parameter_signature_location(parameter_index, parent_index)
      return false unless location
      signature_index, slot = location.not_nil!
      signature = @nodes[signature_index]
      slot < method_signature_parameter_limit(signature) && valid_method_signature_owner?(signature_index, parent_index)
    end

    private def valid_instance_variable_parameter_owner?(parameter_index : Int32, parent_index : Array(Int32)) : Bool
      location = method_parameter_signature_location(parameter_index, parent_index)
      return false unless location
      signature_index, slot = location.not_nil!
      signature = @nodes[signature_index]
      return false unless slot < method_signature_parameter_limit(signature) && valid_method_signature_owner?(signature_index, parent_index)
      method_index = parent_index[signature_index]?
      return false unless method_index && method_index >= 0
      method = @nodes[method_index]
      if method.kind.abstract_method_def?
        return valid_abstract_method_owner?(method_index, parent_index, require_nominal: true)
      end
      return false unless method.kind.method_def?

      ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
        .valid?(method_index, parent_index, allow_visibility_wrapper: true)
    end

    private def method_parameter_signature_location(
      parameter_index : Int32,
      parent_index : Array(Int32),
    ) : Tuple(Int32, Int32)?
      parameter = @nodes[parameter_index]?
      parent = parent_index[parameter_index]?
      return nil unless parameter && parent && parent >= 0

      formal = @nodes[parent]
      if formal.kind.method_splat_parameter?
        return nil unless formal.children.size == 1 && formal.children.first == parameter.ref
        signature_index = parent_index[parent]?
        return nil unless signature_index && signature_index >= 0
        signature = @nodes[signature_index]
        return nil unless signature.kind.method_signature?
        slot = signature.children.index(formal.ref)
        return nil unless slot
        {signature_index, slot}
      elsif formal.kind.method_signature?
        slot = formal.children.index(parameter.ref)
        return nil unless slot
        {parent, slot}
      else
        nil
      end
    end

    private def validate_method_splat_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |formal, formal_index|
        next unless formal.kind.method_splat_parameter?

        signature_index = parent_index[formal_index]?
        unless signature_index && signature_index >= 0 && @nodes[signature_index].kind.method_signature? &&
               @nodes[signature_index].children.includes?(formal.ref)
          raise ArgumentError.new("MethodSplatParameter must be a direct MethodSignature child")
        end
        signature = @nodes[signature_index]
        slot = signature.children.index(formal.ref)
        unless slot && slot < method_signature_parameter_limit(signature) &&
               valid_method_signature_owner?(signature_index, parent_index)
          raise ArgumentError.new("MethodSplatParameter requires a source-owned method signature formal slot")
        end
      end
    end

    private def method_signature_parameter_limit(signature : SyntaxNode) : Int32
      result_index = method_signature_result_index(signature)
      result_index || method_signature_content_limit(signature)
    end

    private def method_signature_content_limit(signature : SyntaxNode) : Int32
      children = signature.children
      count = children.size
      if count > 0 && @nodes[children[count - 1].index.to_i32].kind.named_constraint?
        count -= 1
      end
      if count > 0 && @nodes[children[count - 1].index.to_i32].kind.no_raise_restriction?
        count -= 1
      end
      if count > 0 && @nodes[children[count - 1].index.to_i32].kind.no_alloc_restriction?
        count -= 1
      end
      if count > 0 && @nodes[children[count - 1].index.to_i32].kind.in?(SyntaxNodeKind::ForallTypeParameterList, SyntaxNodeKind::FailureRestriction)
        count -= 1
      end
      count
    end

    private def method_signature_forall_list_index(signature : SyntaxNode) : Int32?
      last = signature.children.size - 1
      return nil if last < 0
      @nodes[signature.children[last].index.to_i32].kind.forall_type_parameter_list? ? last : nil
    end

    private def method_signature_result_index(signature : SyntaxNode) : Int32?
      content_limit = method_signature_content_limit(signature)
      candidate = content_limit - 1
      return nil if candidate < 0
      kind = @nodes[signature.children[candidate].index.to_i32].kind
      kind.common_type_root? ? candidate : nil
    end

    private def validate_forall_type_parameter_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.forall_type_parameter_list?
        owner_index = parent_index[index]?
        unless owner_index && owner_index >= 0
          raise ArgumentError.new("ForallTypeParameterList requires one MethodSignature owner")
        end
        owner = @nodes[owner_index]
        slot = owner.children.index(node.ref)
        unless owner.kind.method_signature? && slot == owner.children.size - 1 &&
               valid_method_signature_owner?(owner_index, parent_index)
          raise ArgumentError.new("ForallTypeParameterList must be the final child of an owned MethodSignature")
        end
      end
    end

    private def validate_named_constraint_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |constraint, index|
        next unless constraint.kind.named_constraint?
        signature_index = parent_index[index]?
        unless signature_index && signature_index >= 0
          raise ArgumentError.new("NamedConstraint requires one MethodSignature owner")
        end
        signature = @nodes[signature_index]
        slot = signature.children.index(constraint.ref)
        unless signature.kind.method_signature? && slot == signature.children.size - 1 &&
               valid_named_constraint_root_owner?(signature_index, parent_index)
          raise ArgumentError.new("NamedConstraint must be the final child of a direct public root MethodDef signature")
        end
      end
    end

    private def valid_named_constraint_root_owner?(signature_index : Int32, parent_index : Array(Int32)) : Bool
      method_index = parent_index[signature_index]?
      return false unless method_index && method_index >= 0
      method = @nodes[method_index]
      return false unless method.kind.method_def? && !method.is_abstract && method.visibility.nil? &&
                          method.children.first? == @nodes[signature_index].ref

      root_index = @root.index.to_i32
      return true if method_index == root_index
      root = @nodes[root_index]
      root.kind.expressions? && parent_index[method_index]? == root_index
    end

    private def valid_method_signature_owner?(signature_index : Int32, parent_index : Array(Int32)) : Bool
      method_index = parent_index[signature_index]?
      return false unless method_index && method_index >= 0
      method = @nodes[method_index]
      if method.kind.abstract_method_def?
        receiver_bearing = receiver_bearing_method?(method)
        signature_slot = receiver_bearing ? 1 : 0
        return false unless method.children[signature_slot]? == @nodes[signature_index].ref
        return valid_abstract_method_owner?(method_index, parent_index)
      end
      return false unless method.kind.method_def?
      receiver_bearing = receiver_bearing_method?(method)
      signature_slot = receiver_bearing ? 1 : 0
      return false unless method.children[signature_slot]? == @nodes[signature_index].ref
      return true if receiver_bearing # Receiver-bearing ownership was authenticated above.
      ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
        .valid?(method_index, parent_index, allow_visibility_wrapper: true) ||
        @root_callable_owner_validator.not_nil!.valid_root_callable_owner?(method_index, parent_index)
    end

    # Abstract methods share MethodSignature and receiver source grammar with
    # concrete methods, but deliberately have no body or callable owner. This
    # predicate authenticates only their direct declaration placement.
    private def valid_abstract_method_owner?(
      method_index : Int32,
      parent_index : Array(Int32),
      require_nominal : Bool = false,
    ) : Bool
      method = @nodes[method_index]?
      return false unless method && method.kind.abstract_method_def? && method.is_abstract && method.end_span.nil?

      member_index = method_index
      method_parent = parent_index[method_index]?
      return false unless method_parent
      if method_parent >= 0 && @nodes[method_parent].kind.visibility_modifier?
        wrapper = @nodes[method_parent]
        visibility = wrapper.visibility
        return false unless wrapper.children.size == 1 && wrapper.children.first == method.ref &&
                            wrapper.span.end_byte == method.span.end_byte && visibility &&
                            (visibility.private? || visibility.protected?)
        keyword = visibility.private? ? "private" : "protected"
        keyword_end = wrapper.span.start_byte + keyword.bytesize
        return false unless @layout.keyword_matches_at?(wrapper.span.start_byte, keyword) &&
                            @layout.skip_horizontal_only(keyword_end, method.span.start_byte) == method.span.start_byte
        member_index = method_parent
      end

      return false if require_nominal && member_index == method_index && method_parent < 0
      return true if !require_nominal && member_index == @root.index.to_i32

      member_parent = parent_index[member_index]?
      return false unless member_parent
      if !require_nominal && member_parent == @root.index.to_i32 && @nodes[member_parent].kind.expressions?
        return true
      end

      return false if member_parent < 0
      body = @nodes[member_parent]?
      return false unless body && body.kind.nominal_body?
      owner_index = parent_index[member_parent]?
      return false unless owner_index && owner_index >= 0
      owner = @nodes[owner_index]?
      return false unless owner && owner.kind.in?(SyntaxNodeKind::ModuleDef, SyntaxNodeKind::ClassDef) &&
                          owner.children.last? == body.ref

      member = @nodes[member_index]
      member_position = body.children.index(member.ref)
      return false unless member_position
      prefix_start = if member_position > 0
                       previous_ref = body.children[member_position - 1]
                       @nodes[previous_ref.index.to_i32].span.end_byte
                     else
                       header_ref = owner.children[0...-1].last?
                       return false unless header_ref
                       @nodes[header_ref.index.to_i32].span.end_byte
                     end
      @layout.skip_complete_control_separators(prefix_start, member.span.start_byte) == member.span.start_byte
    rescue ArgumentError
      false
    end

    private def validate_type_declaration_owners!(
      parent_index : Array(Int32),
      source_owner_fact : NominalBodySourceOwnerFact,
    ) : Nil
      @nodes.each_with_index do |declaration, index|
        next unless declaration.kind.type_declaration?

        target_ref = declaration.children.first?
        target = target_ref ? @nodes[target_ref.index.to_i32] : nil
        next unless target

        if target.kind.instance_variable?
          validate_type_declaration_member_owner!(index, parent_index, source_owner_fact)
          next
        end
        next unless target.kind.var?

        call_index = parent_index[index]
        call = call_index >= 0 ? @nodes[call_index] : nil
        if call && call.kind.call? && call.call_form.try(&.nominal_property?) == true
          # PropertyMemberOwnershipValidator has already authenticated this edge.
          next
        end

        name = target.name
        unless name && @layout.valid_identifier_spelling?(name) && @layout.span_matches?(target.span, name) &&
               call && call.kind.call? && call.name == "getter" &&
               call.call_form.try(&.implicit_arguments?) == true && call.children.size == 1 &&
               call.children.first == declaration.ref && !call.name_span.nil?
          raise ArgumentError.new("typed getter declaration requires one source-owned getter Call")
        end

        call_owner_index = parent_index[call_index]?
        if call_owner_index && call_owner_index >= 0 && @nodes[call_owner_index].kind.visibility_modifier?
          visibility_wrapper = @nodes[call_owner_index]
          unless visibility_wrapper.children.size == 1 && visibility_wrapper.children.first? == call.ref
            raise ArgumentError.new("typed getter declaration requires one source-owned getter Call")
          end

          wrapper_parent_index = parent_index[call_owner_index]?
          if wrapper_parent_index && wrapper_parent_index >= 0 && @nodes[wrapper_parent_index].kind.nominal_body? &&
             @nodes[wrapper_parent_index].children.includes?(visibility_wrapper.ref)
            validate_type_declaration_member_owner!(call_owner_index, parent_index, source_owner_fact)
          end
        else
          validate_type_declaration_member_owner!(call_index, parent_index, source_owner_fact)
        end
      end
    end

    private def validate_type_declaration_member_owner!(
      member_index : Int32,
      parent_index : Array(Int32),
      source_owner_fact : NominalBodySourceOwnerFact,
    ) : Nil
      member = @nodes[member_index]
      member_owner_index = parent_index[member_index]?
      unless member_owner_index && member_owner_index >= 0
        raise ArgumentError.new("typed nominal declaration must be a direct NominalBody member")
      end

      member_owner = @nodes[member_owner_index]
      body_index = member_owner_index
      body_member_ref = member.ref
      if member_owner.kind.visibility_modifier?
        unless member_owner.children.size == 1 && member_owner.children.first? == member.ref
          raise ArgumentError.new("typed nominal declaration must be a direct NominalBody member")
        end
        body_index = parent_index[member_owner_index]?
        body_member_ref = member_owner.ref
      end

      unless body_index && body_index >= 0 && @nodes[body_index].kind.nominal_body? &&
             @nodes[body_index].children.includes?(body_member_ref)
        raise ArgumentError.new("typed nominal declaration must be a direct NominalBody member")
      end

      body = @nodes[body_index]
      owner_index = parent_index[body_index]?
      unless owner_index && owner_index >= 0 && @nodes[owner_index].kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
             @nodes[owner_index].children.last? == body.ref && source_owner_fact.valid_owner?(owner_index.to_i32)
        raise ArgumentError.new("typed nominal declaration requires the authenticated final NominalBody of a ClassDef/ModuleDef")
      end
    end

    private def typed_parameter_default_slot?(children : Array(NodeRef), default_ref : NodeRef) : Bool
      return false unless children.size == 2 && children[1] == default_ref

      restriction = @nodes[children.first.index.to_i32]
      restriction.kind.common_type_root?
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

      children.compact_map do |formal|
        splat = formal.kind.method_splat_parameter?
        parameter = if splat
                      formal.children.first?.try { |ref| @nodes[ref.index.to_i32]? }
                    elsif formal.kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::InstanceVariableParameter)
                      formal
                    else
                      nil
                    end
        next unless parameter && parameter.kind.in?(SyntaxNodeKind::MethodParameter, SyntaxNodeKind::InstanceVariableParameter)
        parameter_children = parameter.children.map { |ref| @nodes[ref.index.to_i32] }
        first = parameter_children.first?
        default = parameter_children.find(&.kind.parameter_default?)
        restriction = first unless first.try(&.kind.parameter_default?)
        MethodParameterFact.new(parameter, restriction, default, splat)
      end
    end

    private def validate_class_variable_op_assignment_ownership!(
      parent_index : Array(Int32),
      visibility_receiver_method_owner_facts : Array(VisibilityReceiverMethodOwnerFact?),
    ) : Nil
      op_assignment_validator = ClassVariableOpAssignmentOwnershipValidator.new(
        @nodes,
        parent_index,
        visibility_receiver_method_owner_facts
      )
      @nodes.each_with_index do |node, index|
        next unless node.kind.op_assign?
        target_ref = node.children.first?
        next unless target_ref && @nodes[target_ref.index.to_i32].kind.class_variable?

        op_assignment_validator.validate!(node, index)
      end
    end

    private def validate_receiver_method_ownership!(parent_index : Array(Int32)) : Array(VisibilityReceiverMethodOwnerFact?)
      owner_facts = Array(VisibilityReceiverMethodOwnerFact?).new(@nodes.size, nil)
      visibility_owner_validator = VisibilityReceiverMethodOwnershipValidator.new(@nodes, @layout)
      receiver_free_owner_validator = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      @nodes.each_with_index do |node, index|
        if node.external_parameter_name
          signature_index = parent_index[index]
          signature = signature_index >= 0 ? @nodes[signature_index] : nil
          method_index = signature_index >= 0 ? parent_index[signature_index] : -1
          method = method_index >= 0 ? @nodes[method_index] : nil
          receiver_signature = signature && method && signature.kind.method_signature? && method.kind.method_def? &&
                               receiver_bearing_method?(method) && method.children.size == 3 && method.children[1]? == signature.ref
          unless receiver_signature
            valid_owner = if signature && method && signature.kind.method_signature? && method.kind.method_def?
                            method.children.first? == signature.ref &&
                              receiver_free_owner_validator.valid?(method_index, parent_index, allow_visibility_wrapper: true) &&
                              receiver_free_owner_validator.valid_source_prefix?(method_index, parent_index, allow_visibility_wrapper: true)
                          elsif signature && method && signature.kind.method_signature? && method.kind.abstract_method_def?
                            method.children.first? == signature.ref &&
                              valid_abstract_method_owner?(method_index, parent_index, require_nominal: true)
                          else
                            false
                          end
            unless valid_owner
              raise ArgumentError.new("external method parameter names require a receiver-free nominal MethodDef owner")
            end
          end
        end
        if node.kind.method_self_receiver?
          method_index = parent_index[index]
          abstract_owner = method_index >= 0 && @nodes[method_index].kind.abstract_method_def? &&
                           @nodes[method_index].children.first? == node.ref &&
                           valid_abstract_method_owner?(method_index, parent_index)
          unless abstract_owner || (method_index >= 0 && @nodes[method_index].kind.method_def? &&
                 @nodes[method_index].children.first? == node.ref)
            raise ArgumentError.new("MethodSelfReceiver must be the first child of its MethodDef")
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
        elsif node.kind.function_def?
          unless @root_callable_owner_validator.not_nil!.valid_root_callable_owner?(index, parent_index)
            raise ArgumentError.new("FunctionDef must be a source-authenticated root callable")
          end
        elsif node.kind.method_def?
          if receiver_free_owner_validator.valid?(index, parent_index, allow_visibility_wrapper: true)
            unless receiver_free_owner_validator.valid_source_prefix?(index, parent_index, allow_visibility_wrapper: true)
              raise ArgumentError.new("receiver-free nominal MethodDef must preserve its source-authenticated member prefix")
            end
          elsif !receiver_free_root_method_owner?(index, parent_index)
            raise ArgumentError.new("receiver-free MethodDef must be a root definition or a nominal body member")
          end
        elsif node.kind.abstract_method_def?
          unless valid_abstract_method_owner?(index, parent_index)
            raise ArgumentError.new("AbstractMethodDef must be a source-authenticated root or nominal declaration")
          end
        end
      end
      owner_facts
    end

    private def receiver_free_root_method_owner?(method_index : Int32, parent_index : Array(Int32)) : Bool
      @root_callable_owner_validator.not_nil!.valid_root_callable_owner?(method_index, parent_index)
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
      unless signature.kind.method_signature?
        raise ArgumentError.new("receiver-bearing MethodDef requires a MethodSignature")
      end

      if result_index = method_signature_result_index(signature)
        result = @nodes[signature.children[result_index].index.to_i32]
        unless result.kind.common_type_root?
          raise ArgumentError.new("receiver-bearing MethodDef result must be a recursive common type")
        end
      end

      parameter_limit = method_signature_parameter_limit(signature)
      parameter_refs = signature.children[0...parameter_limit]
      parameter_refs.each_with_index do |parameter_ref, parameter_index|
        parameter = @nodes[parameter_ref.index.to_i32]
        if parameter.kind.method_block_parameter?
          typed_final_block_parameter = false
          if parameter_index == parameter_refs.size - 1 && parameter.children.size == 1
            restriction = @nodes[parameter.children.first.index.to_i32]
            typed_final_block_parameter = restriction.kind.proc_type? || restriction.kind.common_type_root?
          end
          unless typed_final_block_parameter
            raise ArgumentError.new("receiver-bearing MethodDef permits only one typed final MethodBlockParameter")
          end
          next
        end
        if parameter.kind.method_splat_parameter?
          splat_child = parameter.children.first?.try { |ref| @nodes[ref.index.to_i32]? }
          unless parameter.children.size == 1 && splat_child && splat_child.kind.method_parameter?
            raise ArgumentError.new("receiver-bearing MethodDef splats must wrap ordinary MethodParameter nodes")
          end
        elsif !parameter.kind.method_parameter?
          raise ArgumentError.new("receiver-bearing MethodDef parameters must use ordinary MethodParameter nodes")
        end
      end
    end

    private def receiver_bearing_method?(node : SyntaxNode) : Bool
      first = node.children.first?
      first ? @nodes[first.index.to_i32].kind.method_self_receiver? : false
    end

    private def validate_enum_payload_field_owners!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |field, index|
        next unless field.kind.enum_payload_field?
        owner_index = parent_index[index]
        owner = owner_index >= 0 ? @nodes[owner_index]? : nil
        unless owner && owner.kind.enum_member? && owner.value == "payload" && owner.children.includes?(field.ref)
          raise ArgumentError.new("EnumPayloadField must belong to a payload EnumMember")
        end
      end
    end

    private def validate_valued_enum_member_owners!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |member, member_index|
        next unless member.kind.enum_member? && !member.children.empty?

        body_index = parent_index[member_index]
        body = body_index >= 0 ? @nodes[body_index]? : nil
        enum_index = body_index >= 0 ? parent_index[body_index]? : nil
        enum_definition = enum_index && enum_index >= 0 ? @nodes[enum_index]? : nil
        unless body && body.kind.enum_body? && enum_definition &&
               enum_definition.kind.enum_def? && enum_definition.children.last? == body.ref
          raise ArgumentError.new("valued EnumMember requires a direct source-owned EnumBody/EnumDef owner")
        end
      end
    end

    private def validate_block_parameter_spans!(parameter : BlockParameterMetadata) : Nil
      if parameter.tuple?
        parameter.source_span.validate_for!(@revision)
        parameter.children.each { |child| validate_block_parameter_spans!(child) }
      else
        parameter.name_span.validate_for!(@revision)
      end
    end
  end
end
