require "./scalar_source_call_resolver"
require "./scalar_export_syntax"
require "./scalar_match_lowering"

module AdamasV2
  # Forward declaration for the one build-only resolver accepted below. The
  # implementation is private and is loaded with nominal_static_method_index.
  private class NominalStaticMethodReservation
  end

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
    @node_types : Array(ScalarValueType)
    @terminating_nodes : Array(Bool)
    @local_slots : Hash(String, Int32)
    @local_types : Array(ScalarValueType)
    @local_names : Array(String)
    @arena_id : ArenaId
    @control_depth : Int32
    @owns_cursor = false
    @taken_views : Set(Int32)
    @loop_statements : Set(NodeRef)
    @call_resolver : ScalarCallResolver?
    @source_call_resolver : ScalarSourceCallResolver?
    @budget : ScalarCompileBudget?
    @nominal_method_index : NominalStaticMethodIndex?
    @project_nominal_method_resolver : ProjectNominalStaticMethodCallResolver?
    @nominal_method_reservation : NominalStaticMethodReservation?
    @macro_call_admission : ProjectNativeMacroCallAdmission?
    @stack_objects = {} of String => Tuple(ScalarStackObjectProfile::Shape, Int32)
    @stack_bytes = 0
    @mapped_export_statement : NodeRef?
    @stack_object_profile : ScalarStackObjectProfile?

    def initialize(
      @revision : SourceRevision,
      @macro_call_admission : ProjectNativeMacroCallAdmission? = nil,
      *,
      @export_kind : ScalarExportKind = ScalarExportKind::Scalar,
      @allow_typed_failure : Bool = false,
      @failure_type : ScalarValueType? = nil,
      @failure_domain : DeclaredFailureDomain? = nil,
      @status_map : ScalarStatusMap? = nil,
      @scope_result : ScalarValueType? = nil,
      @allows_local_union : Bool = false,
      @match_context : ScalarMatchContext? = nil,
    )
      @nodes = [] of ScalarNode
      @node_types = [] of ScalarValueType
      @terminating_nodes = [] of Bool
      @local_slots = {} of String => Int32
      @local_types = [] of ScalarValueType
      @local_names = [] of String
      @arena_id = ArenaId.create(@revision, "scalar")
      @control_depth = 0
      @taken_views = Set(Int32).new
      @loop_statements = Set(NodeRef).new
      @call_resolver = nil
      @source_call_resolver = nil
      @budget = nil
      @nominal_method_index = nil
      @project_nominal_method_resolver = nil
      @nominal_method_reservation = nil
    end

    def lower(syntax_tree : SyntaxTree) : ScalarLoweringResult
      unless syntax_tree.revision.id == @revision.id
        return failure(NativeDiagnosticCode::InvalidScalarTree, "syntax tree belongs to another source revision")
      end

      syntax_root = syntax_tree.resolve(syntax_tree.root)
      statement_refs = if syntax_root.kind.nop?
                         [] of NodeRef
                       elsif syntax_root.kind.expressions?
                         syntax_root.children
                       else
                         [syntax_tree.root]
                       end

      lower_roots(syntax_tree, statement_refs, syntax_root.span)
    end

    def lower_roots(
      syntax_tree : SyntaxTree,
      roots : Array(NodeRef),
      sequence_span : SourceSpan,
      parameters : Array(ScalarParameter) = [] of ScalarParameter,
      call_resolver : ScalarCallResolver? = nil,
      budget : ScalarCompileBudget? = nil,
      nominal_method_index : NominalStaticMethodIndex? = nil,
      project_nominal_method_resolver : ProjectNominalStaticMethodCallResolver? = nil,
      nominal_method_reservation : NominalStaticMethodReservation? = nil,
      source_call_resolver : ScalarSourceCallResolver? = nil,
      stack_object_profile : ScalarStackObjectProfile? = nil,
      contract_result : ScalarValueType? = nil,
    ) : ScalarLoweringResult
      unless syntax_tree.revision.id == @revision.id
        return failure(NativeDiagnosticCode::InvalidScalarTree, "syntax tree belongs to another source revision")
      end

      @owns_cursor = false
      @stack_objects.clear
      @stack_bytes = 0
      @match_bindings.clear
      @match_depth = 0
      @match_flow = @match_context.try { |context| ScalarMatchFlow.new(context) }
      @nodes.clear
      @node_types.clear
      @terminating_nodes.clear
      @local_slots.clear
      @local_types.clear
      @local_names.clear
      @control_depth = 0
      @taken_views.clear
      @loop_statements.clear
      @call_resolver = call_resolver
      @source_call_resolver = source_call_resolver
      @stack_object_profile = stack_object_profile
      if profile = stack_object_profile
        unless profile.class == ScalarStackObjectProfile && profile.tree.same?(syntax_tree)
          return failure(NativeDiagnosticCode::InvalidScalarTree, "stack object profile belongs to another parse tree")
        end
      end
      @budget = budget
      @nominal_method_index = nominal_method_index
      @project_nominal_method_resolver = project_nominal_method_resolver
      @nominal_method_reservation = nominal_method_reservation
      @arena_id = ArenaId.create(@revision, "scalar")

      if nominal_method_reservation && (call_resolver || nominal_method_index || project_nominal_method_resolver)
        return failure(NativeDiagnosticCode::InvalidScalarTree, "nominal source-call resolvers cannot be combined")
      end

      if source_call_resolver && (call_resolver || nominal_method_index || project_nominal_method_resolver || nominal_method_reservation)
        return failure(NativeDiagnosticCode::InvalidScalarTree, "checked source-call resolver cannot be combined with legacy call resolvers")
      end

      if reservation = nominal_method_reservation
        unless reservation.class == NominalStaticMethodReservation && reservation.bound_to?(syntax_tree, @revision)
          return failure(NativeDiagnosticCode::InvalidScalarTree, "nominal source-call reservation is bound to another parse tree")
        end
      end

      if index = nominal_method_index
        unless index.revision.same?(@revision) && index.syntax_tree.same?(syntax_tree) &&
               index.parse_result.status.complete? && index.parse_result.tree.try(&.same?(syntax_tree)) == true
          return failure(NativeDiagnosticCode::InvalidScalarTree, "nominal method index is bound to another parse tree")
        end
      end

      roots.each do |ref|
        selected = syntax_tree.resolve(ref)
        if syntax_tree.receiver_brace_postfix_control_member?(ref)
          fail_lowering(
            NativeDiagnosticCode::UnsupportedSyntax,
            "postfix receiver brace conditions are outside the native scalar slice",
            selected.span
          )
        end
      end

      parameters.each do |parameter|
        parameter.name_span.validate_for!(@revision)
        if @local_slots.has_key?(parameter.name)
          return failure(NativeDiagnosticCode::InvalidScalarTree, "duplicate seeded scalar parameter")
        end
        slot = @local_names.size.to_i32
        @local_slots[parameter.name] = slot
        @local_names << parameter.name
        @local_types << parameter.value_type
      end

      prefix = ScalarContractSyntax.prefix(syntax_tree, roots)
      if prefix > 0 && (!contract_result || prefix == roots.size)
        fail_lowering(NativeDiagnosticCode::InvalidContract, "requires and ensures need a typed callable with a body", syntax_tree.resolve(roots.first).span)
      end
      executable = prefix > 0 ? roots.skip(prefix) : roots
      @mapped_export_statement = @status_map && executable.size == 1 ? executable.first : nil
      registered = false
      lowered_statements = executable.map_with_index do |ref, index|
        statement = syntax_tree.resolve(ref)
        if ScalarScopeSyntax.obligation?(syntax_tree, statement)
          if registered
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "only one defer or owned cursor is supported per function", statement.span)
          end
          registered = true
          ScalarScopeSyntax.ownership?(syntax_tree, statement) ? lower_owned(syntax_tree, statement) : lower_defer(syntax_tree, statement)
        elsif call = ScalarExportSyntax.byte_take_call(syntax_tree, statement, @export_kind)
          lower_byte_take(syntax_tree, statement, call, result: index == executable.size - 1)
        else
          lower_node(syntax_tree, ref)
        end
      end
      if prefix > 0
        sequence_span = SourceSpan.new(@revision, syntax_tree.resolve(executable.first).span.start_byte, sequence_span.end_byte)
      end
      root = append(ScalarNodeKind::Sequence, sequence_span, nil, nil, nil, lowered_statements)
      @match_flow.try(&.validate_result!(@nodes.last))
      if prefix > 0 || ScalarContractSyntax.contains?(syntax_tree, roots) || @stack_object_profile.try(&.invariants?)
        contracts = ScalarContractSource.new(syntax_tree, roots, parameters.size, contract_result, budget)
      end
      tree = ScalarTree.new(
        @revision,
        @arena_id,
        root,
        @local_slots.size.to_i32,
        @nodes,
        @local_types,
        @local_names,
        language_profile: syntax_tree.language_profile,
        export_kind: @export_kind,
        failure_type: @failure_type,
        allows_local_union: @allows_local_union,
        match_context: @match_context,
        stack_object_profile: @stack_object_profile,
        contract_source: contracts,
      )
      ScalarLoweringResult.new(tree, nil)
    rescue error : ScalarContractError
      ScalarLoweringResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::InvalidContract, error.message.not_nil!, error.span))
    rescue abort : ScalarLoweringAbort
      ScalarLoweringResult.new(nil, abort.diagnostic)
    rescue abort : ScalarCallResolutionError
      ScalarLoweringResult.new(nil, abort.diagnostic)
    rescue abort : ScalarBudgetExceeded
      ScalarLoweringResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::BudgetExceeded, abort.message.not_nil!, abort.range))
    rescue error : ScalarMatchError
      ScalarLoweringResult.new(nil, NativeDiagnostic.new(NativeDiagnosticCode::InvalidType, error.message.not_nil!, error.span))
    rescue error : ArgumentError
      failure(NativeDiagnosticCode::InvalidScalarTree, "scalar IR validation failed: #{error.message}")
    end

    private def lower_node(syntax_tree : SyntaxTree, ref : NodeRef) : NodeRef
      syntax_node = syntax_tree.resolve(ref)
      budget = @budget
      budget.enter_lower_node!(syntax_node.span) if budget
      begin
        if @match_depth > 0 && (name = syntax_node.name) && (slot = @match_bindings[name]?) &&
           (syntax_node.kind.var? || (syntax_node.kind.call? && syntax_node.call_form.try(&.implicit?)))
          return append(ScalarNodeKind::LocalRead, syntax_node.span, nil, slot, name, [] of NodeRef)
        end
        case syntax_node.kind
        when .nop?
          owner = syntax_tree.parent_of(ref)
          message = if owner && owner.kind.while?
                      "empty while bodies are outside the native scalar slice"
                    else
                      "an empty expression is outside the native scalar slice"
                    end
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, message, owner.try(&.span) || syntax_node.span)
        when .expressions?
          children = syntax_node.children.map { |child| lower_node(syntax_tree, child) }
          append(ScalarNodeKind::Sequence, syntax_node.span, nil, nil, nil, children)
        when .expressions_paren?
          child = lower_node(syntax_tree, syntax_node.children.first)
          append(ScalarNodeKind::Group, syntax_node.span, nil, nil, nil, [child])
        when .number_literal?
          if syntax_node.float_literal
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "floating-point literals are outside the scalar slice", syntax_node.span)
          end
          integer_literal = syntax_node.integer_literal ||
                            fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "number literal has no typed integer payload", syntax_node.span)
          adamas = syntax_tree.language_profile.experimental_adamas?
          if adamas && integer_literal.kind.in?(IntegerLiteralKind::DecimalUInt64, IntegerLiteralKind::HexUInt64)
            unsigned = integer_literal.value
            unless unsigned.is_a?(UInt64)
              fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "UInt64 literal has an invalid typed payload", syntax_node.span)
            end
            return append(ScalarNodeKind::UInt64Literal, syntax_node.span, unsigned, nil, nil, [] of NodeRef)
          end
          if (@export_kind.borrows_bytes? || (adamas && @stack_object_profile)) && integer_literal.kind.in?(IntegerLiteralKind::DecimalUInt32, IntegerLiteralKind::HexUInt32)
            unsigned = integer_literal.value
            unless unsigned.is_a?(UInt64) && unsigned <= UInt32::MAX
              fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "UInt32 literal has an invalid typed payload", syntax_node.span)
            end
            return append(ScalarNodeKind::UInt32Literal, syntax_node.span, unsigned, nil, nil, [] of NodeRef)
          end
          if integer_literal.kind.decimal? && integer_literal.raw_spelling.ends_with?("_i64")
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "explicit Int64 literals are outside the scalar slice", syntax_node.span)
          end
          unless value = integer_literal.int32_value
            message = adamas ? "only Int32 and UInt64 literals are admitted" : "only signed Int32 literals are admitted"
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, message, syntax_node.span)
          end
          append(ScalarNodeKind::Int32Literal, syntax_node.span, value, nil, nil, [] of NodeRef)
        when .bool_literal?
          spelling = syntax_node.value || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "Bool literal has no spelling", syntax_node.span)
          bool_value = case spelling
                       when "true"
                         true
                       when "false"
                         false
                       else
                         fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "Bool literal payload must be true or false", syntax_node.span)
                       end
          append(ScalarNodeKind::Bool, syntax_node.span, nil, nil, nil, [] of NodeRef, bool_value)
        when .instance_variable?
          name = "@#{syntax_node.name.try(&.lchop("@"))}"
          if @stack_object_profile.try(&.mixed?) && (slot = @local_slots[name]?)
            return append(ScalarNodeKind::LocalRead, syntax_node.span, nil, slot, name, [] of NodeRef)
          end
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "instance variable requires a declared stack receiver field", syntax_node.span)
        when .var?
          name = syntax_node.name || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "variable node has no name", syntax_node.span)
          if @stack_objects.has_key?(name)
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "stack object cannot escape or be used as a scalar", syntax_node.span)
          end
          if name == "self"
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "self receiver values are outside native scalar lowering", syntax_node.span)
          end
          slot = @local_slots[name]?
          unless slot
            fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "parser published an unbound variable as a local", syntax_node.span)
          end
          refuse_taken_view!(slot, syntax_node)
          if @local_types[slot].byte_remainder?
            fail_lowering(NativeDiagnosticCode::InvalidType, "'#{name}' is a byte remainder. It supports only size and take_u16_be", syntax_node.span)
          end
          append(ScalarNodeKind::LocalRead, syntax_node.span, nil, slot, name, [] of NodeRef)
        when .path?, .variant_application?
          if literal = @match_context.try(&.literal(syntax_node))
            return lower_enum_literal(syntax_tree, syntax_node, literal)
          elsif syntax_node.kind.variant_application?
            raise ScalarMatchError.new(syntax_node.span, "expected a declared enum constructor")
          end
          unless @export_kind.hosted_frame? && (status = ScalarExportSyntax.frame_status(syntax_tree, syntax_node))
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "syntax node is outside the scalar slice", syntax_node.span)
          end
          append(ScalarNodeKind::FrameStatusLiteral, syntax_node.span, status.value, nil, nil, [] of NodeRef)
        when .assign?
          lower_assignment(syntax_tree, syntax_node)
        when .multi_assign?
          take_call = ScalarExportSyntax.byte_take_call(syntax_tree, syntax_node, @export_kind)
          if take_call && @match_depth == 0 && @loop_statements.includes?(syntax_node.ref)
            return lower_byte_take(syntax_tree, syntax_node, take_call, result: false)
          end
          message = if take_call && @match_depth > 0
                      "take_u16_be is not allowed inside a match arm"
                    elsif take_call
                      "take_u16_be must be a statement of the function body or of a loop body"
                    elsif @export_kind.borrows_bytes?
                      "a multiple assignment here must be written 'value, rest = try view.take_u16_be(Error::Variant)'"
                    else
                      "syntax node is outside the scalar slice"
                    end
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, message, syntax_node.span)
        when .op_assign?
          lower_local_op_assignment(syntax_tree, syntax_node)
        when .call?
          lower_call(syntax_tree, syntax_node)
        when .membership?
          lower_membership(syntax_tree, syntax_node)
        when .cast?
          lower_union_cast(syntax_tree, syntax_node)
        when .is_a_predicate?
          lower_union_test(syntax_tree, syntax_node)
        when .and?, .or?
          lower_logical(syntax_tree, syntax_node)
        when .not?
          lower_boolean_not(syntax_tree, syntax_node)
        when .try_propagation?
          lower_try(syntax_tree, syntax_node)
        when .return?
          unless syntax_tree.language_profile.experimental_adamas?
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "syntax node is outside the scalar slice", syntax_node.span)
          end
          unless @scope_result && ScalarScopeSyntax.return_value?(syntax_tree, syntax_node)
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "return requires a separate same-line value in a concrete Adamas function statement", syntax_node.span)
          end
          value = lower_node(syntax_tree, syntax_node.children.first)
          unless type_of(value) == @scope_result
            fail_lowering(NativeDiagnosticCode::InvalidType, "return value differs from the declared result type", syntax_node.span)
          end
          append(ScalarNodeKind::SuccessReturn, syntax_node.span, nil, nil, nil, [value])
        when .failure_return?
          lower_failure_return(syntax_tree, syntax_node)
        when .if?
          lower_if(syntax_tree, syntax_node)
        when .unless?
          lower_unless(syntax_tree, syntax_node)
        when .while?
          lower_while(syntax_tree, syntax_node)
        when .until?
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "until loops are outside the native scalar slice", syntax_node.span)
        when .break?, .next?
          if @owns_cursor && ScalarScopeSyntax.loop_break?(syntax_tree, syntax_node)
            return append(ScalarNodeKind::CursorBreak, syntax_node.span, nil, nil, nil, [] of NodeRef)
          end
          keyword = syntax_node.kind.break? ? "Break" : "Next"
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "#{keyword} control transfer is outside the scalar lowering slice", syntax_node.span)
        else
          if syntax_node.kind.case? && syntax_node.value == "match" && (flow = @match_flow)
            return lower_match(syntax_tree, syntax_node, flow)
          end
          if @failure_type && syntax_node.kind.case?
            start_byte = syntax_node.span.start_byte
            keyword_span = SourceSpan.new(syntax_tree.revision, start_byte, start_byte + "case".bytesize)
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "case expressions are outside the native scalar slice", keyword_span)
          end
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "syntax node is outside the scalar slice", syntax_node.span)
        end
      ensure
        budget.try(&.leave_lower_node!)
      end
    end

    private def lower_membership(syntax_tree : SyntaxTree, node : SyntaxNode) : NodeRef
      left_ref, right_ref = node.children
      left = lower_node(syntax_tree, left_ref)
      unless type_of(left).int32?
        fail_lowering(NativeDiagnosticCode::InvalidType, "membership requires an Int32 left operand", syntax_tree.resolve(left_ref).span)
      end

      rhs = syntax_tree.resolve(right_ref)
      constants = MembershipSyntax.constants(rhs) { |ref| syntax_tree.resolve(ref) }
      unless constants
        fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "membership has no supported literal bounds or list", rhs.span)
      end
      negated = case node.value
                when nil
                  false
                when MembershipSyntax::NEGATED
                  true
                else
                  fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "membership has an unsupported polarity payload", node.span)
                end
      operands = [left]
      constants.each { |ref| operands << lower_node(syntax_tree, ref) }
      kind = if rhs.kind.expressions_paren?
               negated ? ScalarNodeKind::NotInHalfOpenRange : ScalarNodeKind::InHalfOpenRange
             else
               negated ? ScalarNodeKind::NotInInt32List : ScalarNodeKind::InInt32List
             end
      append(kind, node.span, nil, nil, nil, operands)
    end

    private def lower_logical(syntax_tree : SyntaxTree, node : SyntaxNode) : NodeRef
      unless syntax_tree.language_profile.experimental_adamas?
        fail_lowering(
          NativeDiagnosticCode::UnsupportedSyntax,
          "syntax node is outside the scalar slice",
          node.span,
        )
      end

      left_ref, right_ref = node.children
      left = lower_node(syntax_tree, left_ref)
      @control_depth += 1
      begin
        right = lower_node(syntax_tree, right_ref)
      ensure
        @control_depth -= 1
      end
      unless type_of(left).bool?
        fail_lowering(NativeDiagnosticCode::InvalidType, "logical operators require Bool operands", syntax_tree.resolve(left_ref).span)
      end
      unless type_of(right).bool?
        fail_lowering(NativeDiagnosticCode::InvalidType, "logical operators require Bool operands", syntax_tree.resolve(right_ref).span)
      end

      kind = node.kind.and? ? ScalarNodeKind::And : ScalarNodeKind::Or
      append(kind, node.span, nil, nil, nil, [left, right])
    end

    private def lower_boolean_not(syntax_tree : SyntaxTree, node : SyntaxNode) : NodeRef
      unless syntax_tree.language_profile.experimental_adamas?
        fail_lowering(
          NativeDiagnosticCode::UnsupportedSyntax,
          "syntax node is outside the scalar slice",
          node.span,
        )
      end

      operand_ref = node.children.first?
      unless operand_ref && node.children.size == 1
        fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "Not requires exactly one operand", node.span)
      end
      operand = lower_node(syntax_tree, operand_ref.not_nil!)
      unless type_of(operand).bool?
        fail_lowering(
          NativeDiagnosticCode::InvalidType,
          "Boolean negation requires a Bool operand",
          syntax_tree.resolve(operand_ref.not_nil!).span,
        )
      end
      append(ScalarNodeKind::BooleanNot, node.span, nil, nil, nil, [operand])
    end

    private def lower_assignment(syntax_tree : SyntaxTree, syntax_node : SyntaxNode) : NodeRef
      syntax_children = syntax_node.children
      unless syntax_children.size == 2
        fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "Assign requires target and value children", syntax_node.span)
      end
      target = syntax_tree.resolve(syntax_children.first)
      if target.kind.discard_target?
        value = lower_node(syntax_tree, syntax_children.last)
        if type_of(value).no_value?
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "assigning a NoValue expression is outside this slice", syntax_node.span)
        end
        return append(ScalarNodeKind::DiscardAssign, syntax_node.span, nil, nil, nil, [value])
      end
      unless target.kind.var?
        if target.kind.instance_variable? || target.kind.class_variable? || target.kind.path?
          fail_lowering(
            NativeDiagnosticCode::UnsupportedSyntax,
            "nonlocal assignment targets are outside the scalar lowering slice",
            syntax_node.span
          )
        end
        fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "assignment target is not a local", syntax_node.span)
      end
      name = target.name || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "assignment target has no name", target.span)
      reject_match_write!(name, target.span)
      if @stack_objects.has_key?(name)
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "stack object cannot be reassigned", syntax_node.span)
      end
      if (profile = @stack_object_profile) && (shape = profile.assignment_constructor(syntax_node))
        unless profile.initializer?(syntax_node.ref) && @control_depth == 0 && !@local_slots.has_key?(name)
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "stack object requires a fresh direct function local", syntax_node.span)
        end
        ctor = syntax_tree.resolve(syntax_children.last)
        args = ctor.children.skip(1)
        if args.size != shape.fields.size
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "stack object arguments differ from the initializer", syntax_node.span)
        end
        if @stack_bytes + shape.storage_bytes > ScalarStackObjectProfile::MAX_BYTES
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "object storage exceeds #{ScalarStackObjectProfile::MAX_BYTES} bytes in one invocation", syntax_node.span)
        end
        values = args.map { |ref| lower_node(syntax_tree, ref) }
        if @local_slots.has_key?(name) || @stack_objects.has_key?(name)
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "stack object target is bound by its constructor arguments", syntax_node.span)
        end
        unless values.each_with_index.all? { |value, index| type_of(value) == shape.field_type(index) }
          fail_lowering(NativeDiagnosticCode::InvalidType, "stack object field values must match their declared types", syntax_node.span)
        end
        first = @local_names.size.to_i32
        shape.fields.each_with_index { |field, index| bind_local(ScalarStackObjectProfile.slot_name(name, field), shape.field_type(index)) }
        @stack_objects[name] = {shape, first}
        @stack_bytes += shape.storage_bytes
        return append(ScalarNodeKind::StackObjectInit, syntax_node.span, nil, first, name, values)
      end

      # Lower the RHS before introducing a fresh binding. Reassignments keep
      # their old slot available while the RHS is evaluated.
      value = lower_node(syntax_tree, syntax_children.last)
      value_type = type_of(value)
      if value_type.borrowed_int32?
        fail_lowering(NativeDiagnosticCode::InvalidType, "BorrowedInt32 cannot be assigned or aliased", syntax_node.span)
      end
      if value_type.no_value?
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "assigning a NoValue expression is outside this slice", syntax_node.span)
      end

      slot = @local_slots[name]?
      if slot
        unless @local_types[slot] == value_type
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "local reassignment must preserve its established type", syntax_node.span)
        end
      else
        if @control_depth > 0
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "fresh locals inside a control expression are outside this slice", syntax_node.span)
        end
        slot = bind_local(name, value_type)
      end
      append(ScalarNodeKind::Assign, syntax_node.span, nil, slot, name, [value])
    end

    # Lowers `value, rest = try view.take_u16_be(Error::Variant)`. `rest` holds
    # the bytes after the value. Every borrowed view of a hosted call names the
    # whole C input, so taking one of them ends all of them. A take that assigns
    # the remainder back to its own name keeps that name, so it can run in a loop.
    private def lower_byte_take(tree : SyntaxTree, node : SyntaxNode, call : SyntaxNode, *, result : Bool) : NodeRef
      @budget.try(&.consume!(node.span))
      first, second, source = node.children.map { |ref| tree.resolve(ref) }
      receiver_ref, variant_ref = call.children
      receiver = tree.resolve(receiver_ref)
      name = receiver.name if receiver.kind.var?
      slot = name && @local_slots[name]?
      unless slot && @local_types[slot].byte_view?
        fail_lowering(NativeDiagnosticCode::InvalidType, "take_u16_be requires the name of a byte view or its remainder", receiver.span)
      end
      if result
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "take_u16_be cannot be the last statement of a function", node.span)
      end

      rebinds = @local_types[slot].byte_remainder? && second.name == name
      if @control_depth > 0 && !rebinds
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "a take in a loop must assign the remainder back to the name it is taken from", second.span)
      end

      view = lower_byte_receiver(tree, receiver_ref)
      variant = lower_variant(tree, variant_ref)
      if rebinds
        remainder_slot = slot
      elsif @local_types[slot].borrowed_bytes?
        @local_types.each_with_index { |type, index| @taken_views << index if type.borrowed_bytes? }
      else
        @taken_views << slot
      end

      if remainder = second.name
        if remainder == first.name || (!rebinds && @local_slots.has_key?(remainder))
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "the remainder of take_u16_be requires a new local name", second.span)
        end
        remainder_slot ||= bind_local(remainder, ScalarValueType::ByteRemainder)
      end
      take = append(ScalarNodeKind::TakeU16BE, source.span, nil, remainder_slot, remainder, [view, variant])
      return append(ScalarNodeKind::DiscardAssign, node.span, nil, nil, nil, [take]) if first.kind.discard_target?

      value_name = first.name || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "assignment target has no name", first.span)
      value_slot = @local_slots[value_name]?
      if value_slot && !@local_types[value_slot].u_int32?
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "local reassignment must preserve its established type", first.span)
      elsif !value_slot && @control_depth > 0
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "fresh locals inside a control expression are outside this slice", first.span)
      end
      append(ScalarNodeKind::Assign, node.span, nil, value_slot || bind_local(value_name, ScalarValueType::UInt32), value_name, [take])
    end

    # Reads the receiver of `size` or `take_u16_be`, the two uses of a remainder.
    private def lower_byte_receiver(tree : SyntaxTree, ref : NodeRef) : NodeRef
      node = tree.resolve(ref)
      name = node.name if node.kind.var?
      return lower_node(tree, ref) if name && @match_bindings.has_key?(name)
      slot = name && @local_slots[name]?
      return lower_node(tree, ref) unless slot && @local_types[slot].byte_remainder?

      @budget.try(&.consume!(node.span))
      refuse_taken_view!(slot, node)
      append(ScalarNodeKind::LocalRead, node.span, nil, slot, name, [] of NodeRef)
    end

    private def refuse_taken_view!(slot : Int32, node : SyntaxNode) : Nil
      return unless @taken_views.includes?(slot)
      fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "'#{node.name}' cannot be used after take_u16_be. Use the remainder", node.span)
    end

    private def bind_local(name : String, type : ScalarValueType) : Int32
      slot = @local_slots.size.to_i32
      @local_slots[name] = slot
      @local_types << type
      @local_names << name
      slot
    end

    private def lower_local_op_assignment(syntax_tree : SyntaxTree, syntax_node : SyntaxNode) : NodeRef
      syntax_children = syntax_node.children
      unless syntax_children.size == 2
        fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "OpAssign requires target and value children", syntax_node.span)
      end

      target = syntax_tree.resolve(syntax_children.first)
      # Retain the existing ClassVariable and nonlocal-target refusal. Parser
      # admission does not make these targets scalar locals.
      unless target.kind.var?
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "syntax node is outside the scalar slice", syntax_node.span)
      end
      name = target.name || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "OpAssign local target has no name", target.span)
      reject_match_write!(name, target.span)
      stem = syntax_node.name || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "OpAssign has no operator stem", syntax_node.span)
      operator = ScalarLocalOpAssignmentPlan.from_stem(stem) ||
                 fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "compound operator is outside the scalar slice", syntax_node.span)
      operator_span = syntax_node.name_span ||
                      fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "OpAssign has no operator source span", syntax_node.span)
      operator_span.validate_for!(@revision)

      # Resolve and type-check the old target before visiting the RHS. A Var
      # node alone does not prove this lowering invocation seeded its slot.
      slot = @local_slots[name]?
      unless slot
        fail_lowering(
          NativeDiagnosticCode::UnsupportedSyntax,
          "compound assignment requires an initialized scalar local",
          target.span
        )
      end
      unless @local_types[slot].int32?
        fail_lowering(NativeDiagnosticCode::InvalidType, "compound assignment requires an Int32 local", target.span)
      end

      old_value = append(ScalarNodeKind::LocalRead, target.span, nil, slot, name, [] of NodeRef)
      right_value = lower_node(syntax_tree, syntax_children.last)
      unless type_of(right_value).int32?
        fail_lowering(NativeDiagnosticCode::InvalidType, "compound assignment requires an Int32 value", syntax_tree.resolve(syntax_children.last).span)
      end

      append(
        ScalarNodeKind::LocalOpAssignChecked,
        syntax_node.span,
        nil,
        slot,
        name,
        [old_value, right_value],
        local_op_assignment_operator: operator,
        operator_span: operator_span
      )
    end

    private def lower_try(syntax_tree : SyntaxTree, node : SyntaxNode) : NodeRef
      if ScalarExportSyntax.propagated_byte_take(syntax_tree, node, @export_kind)
        fail_lowering(NativeDiagnosticCode::InvalidType, "take_u16_be returns a value and a remainder. Write 'value, rest = try ...'", node.span)
      end
      operand = syntax_tree.resolve(node.children.first)
      if @export_kind.borrowed_int32? && (kind = ScalarDescriptorPlan.kind?(syntax_tree, node))
        @budget.try(&.consume!(operand.span, operand.child_count))
        receiver = lower_node(syntax_tree, operand.children.first)
        unless @match_context && @failure_domain && kind.export_operand?(0, type_of(receiver))
          fail_lowering(NativeDiagnosticCode::InvalidType, "a descriptor adapter requires a typed failure and the exact slot or Int32 receiver", operand.span)
        end
        return append(kind, node.span, nil, nil, nil, [receiver])
      end
      while operand.kind.expressions_paren?
        @budget.try(&.consume!(operand.span))
        unless operand.child_count == 1
          fail_lowering(NativeDiagnosticCode::InvalidType, "'try' requires a single call", operand.span)
        end
        operand = syntax_tree.resolve(operand.children.first)
      end
      if operand.kind.call? && ScalarExportSyntax.call_kind(syntax_tree, operand, @export_kind).try(&.try_read_u16_be?)
        view, offset, error = operand.children
        children = [lower_node(syntax_tree, view), lower_node(syntax_tree, offset), lower_variant(syntax_tree, error)]
        unless type_of(children[0]).borrowed_bytes? && type_of(children[1]).byte_offset?
          fail_lowering(NativeDiagnosticCode::InvalidType, "fallible read requires BorrowedBytes and a ByteOffset", operand.span)
        end
        return append(ScalarNodeKind::TryReadU16BE, node.span, nil, nil, nil, children)
      end
      unless operand.kind.call? && operand.call_form.try(&.parenthesized_direct?)
        fail_lowering(NativeDiagnosticCode::InvalidType, "'try' requires a direct parenthesized call with a typed error channel", node.span)
      end

      # Only the concrete scalar resolver can supply a typed error channel.
      unless @call_resolver
        fail_lowering(NativeDiagnosticCode::InvalidType, "'try' requires an enclosing function with a typed error channel", node.span)
      end
      lower_call(syntax_tree, operand, propagation_span: node.span)
    end

    private def lower_variant(tree : SyntaxTree, ref : NodeRef) : NodeRef
      node = tree.resolve(ref)
      domain = @failure_domain || fail_lowering(NativeDiagnosticCode::InvalidType, "a fallible read requires an enclosing declared error type", node.span)
      tag = domain.tag(tree, node) || fail_lowering(NativeDiagnosticCode::InvalidType, "expected a declared error variant of #{domain.describe}", node.span)
      if (literal = @match_context.try(&.literal(node))) && !domain.fields_for(literal[0]).empty?
        raise ScalarMatchError.new(node.span, "a fallible byte operation requires a unit error variant")
      end
      append(ScalarNodeKind::FailureVariant, node.span, tag, nil, nil, [] of NodeRef)
    end

    private def lower_failure_return(syntax_tree : SyntaxTree, node : SyntaxNode) : NodeRef
      failure_type = @failure_type
      unless @allow_typed_failure && failure_type && syntax_tree.language_profile.experimental_adamas?
        fail_lowering(NativeDiagnosticCode::InvalidType, "'fail =>' requires a function with a typed error channel", node.span)
      end
      operand = node.children.first
      if (domain = @failure_domain) && failure_type.enum_value?
        source = syntax_tree.resolve(operand)
        literal = @match_context.try(&.literal(source))
        unless literal && domain.variants[literal[0]]? == literal[1]
          raise ScalarMatchError.new(source.span, "expected a declared error variant of #{domain.describe}")
        end
        value = lower_enum_literal(syntax_tree, source, literal)
      else
        value = @failure_domain ? lower_variant(syntax_tree, operand) : lower_node(syntax_tree, operand)
      end
      unless type_of(value) == failure_type
        span = @nodes[value.index.to_i32].span
        fail_lowering(NativeDiagnosticCode::InvalidType, "'fail =>' requires an error value of type #{failure_type}", span)
      end
      append(ScalarNodeKind::FailureReturn, node.span, nil, nil, nil, [value])
    end

    private def lower_owned(tree : SyntaxTree, statement : SyntaxNode) : NodeRef
      parts = statement.children
      unless @scope_result && @failure_type.try(&.enum_value?) && @match_context &&
             statement.call_form == CallForm::ParenthesizedDirect && parts.size == 4 &&
             tree.resolve(parts.first).kind.var? && tree.resolve(parts.last).kind.path? &&
             parts[1, 2].all? { |ref| tree.resolve(ref).kind.try_propagation? }
        raise ScalarMatchError.new(statement.span, "own expects a fresh handle, two try calls and a combined failure variant")
      end
      calls = parts[1, 2].map { |ref| lower_node(tree, ref) }
      unless calls.all? { |ref| @nodes[ref.index.to_i32].kind.try_call? }
        raise ScalarMatchError.new(statement.span, "own requires direct fallible read and close functions")
      end
      @owns_cursor = true
      append(ScalarNodeKind::OwnCursor, statement.span, nil, nil, nil, calls)
    end

    private def lower_defer(tree : SyntaxTree, statement : SyntaxNode) : NodeRef
      target = tree.resolve(statement.children.first) if statement.child_count == 1
      unless @scope_result && statement.call_form == CallForm::ParenthesizedDirect && target &&
             target.kind.call? && target.call_form == CallForm::ParenthesizedDirect
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "defer requires one direct cleanup call in a concrete function", statement.span)
      end
      call = lower_node(tree, target.ref)
      node = @nodes[call.index.to_i32]
      unless node.kind.function_call? && node.function_ref &&
             node.children.all? { |ref| @nodes[ref.index.to_i32].kind.cleanup_capture?(type_of(ref)) }
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "defer captures only locals and literal values for a concrete function", target.span)
      end
      append(ScalarNodeKind::DeferCall, statement.span, nil, nil, nil, [call])
    end

    private def lower_call(syntax_tree : SyntaxTree, syntax_node : SyntaxNode, *, propagation_span : SourceSpan? = nil, wrapper : SyntaxNode? = nil) : NodeRef
      if ScalarScopeSyntax.obligation?(syntax_tree, syntax_node)
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "#{syntax_node.name} belongs directly in the function body", syntax_node.span)
      end
      if ScalarContractSyntax.directive?(syntax_tree, syntax_node)
        fail_lowering(NativeDiagnosticCode::InvalidContract, ScalarContractSyntax.misplaced(syntax_node), syntax_node.span)
      end
      if profile = @stack_object_profile
        if profile.constructor(syntax_node)
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "stack object construction requires a fresh direct function local", syntax_node.span)
        end
        if (stack_receiver = profile.method_receiver(syntax_node)) && (binding = @stack_objects[stack_receiver]?)
          if wrapper || propagation_span || (@match_depth > 0 && @match_bindings.has_key?(stack_receiver))
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "stack method requires an unshadowed receiver and a direct call", syntax_node.span)
          end
          resolver = @call_resolver || fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "missing stack call resolver", syntax_node.span)
          name = syntax_node.name.not_nil!
          args = syntax_node.children.skip(1)
          target = resolver.resolve("#{binding[0].owner}##{name}", args.size, syntax_node.span)
          types = target.parameter_types
          arguments = args.map { |ref| lower_node(syntax_tree, ref) }
          unless arguments.size == types.size && arguments.each_with_index.all? { |argument, i| type_of(argument) == types[i] }
            fail_lowering(NativeDiagnosticCode::InvalidType, "method arguments differ from their declared types", syntax_node.span)
          end
          return append(ScalarNodeKind::StackMethodCall, syntax_node.span, nil, binding[1], name, arguments,
            function_ref: target.reference, call_result_type: target.result_type,
            function_name_span: syntax_node.name_span, function_syntax_ref: syntax_node.ref)
        end
        if (stack_name = profile.getter_receiver(syntax_node)) && (binding = @stack_objects[stack_name]?)
          if @match_depth > 0 && @match_bindings.has_key?(stack_name)
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "match binding shadows the stack object", syntax_node.span)
          end
          field = binding[0].getter_field(syntax_node.name.not_nil!)
          unless field
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "stack object getter is not declared", syntax_node.span)
          end
          return append(ScalarNodeKind::StackObjectRead, syntax_node.span, nil, binding[1] + field, stack_name, [] of NodeRef)
        end
      end
      if syntax_node.children.any? { |child| syntax_tree.resolve(child).kind.call_argument_splat? }
        fail_lowering(
          NativeDiagnosticCode::UnsupportedSyntax,
          "call argument splats are outside the native scalar lowering slice",
          syntax_node.span
        )
      end
      if syntax_node.children.any? { |child| syntax_tree.resolve(child).kind.out_argument? }
        fail_lowering(
          NativeDiagnosticCode::UnsupportedSyntax,
          "out arguments are outside the native scalar lowering slice",
          syntax_node.span
        )
      end

      if syntax_node.name == "super" && syntax_node.receiver_argument_children.nil?
        fail_lowering(
          NativeDiagnosticCode::UnsupportedSyntax,
          "direct super calls are outside the native scalar lowering slice",
          syntax_node.span
        )
      end

      if syntax_node.children.any? { |child| syntax_tree.resolve(child).kind.block_argument? }
        fail_lowering(
          NativeDiagnosticCode::UnsupportedSyntax,
          "explicit block arguments are outside the native scalar lowering slice",
          syntax_node.span
        )
      end

      if syntax_tree.language_profile.experimental_adamas? &&
         syntax_node.call_form.try(&.in?(CallForm::Receiver, CallForm::ReceiverParenthesized))
        receiver = syntax_tree.resolve(syntax_node.children.first)
        if receiver.kind.call? && receiver.call_form.try(&.implicit?) && (predicate = receiver.name) &&
           predicate.ends_with?("?") && (resolver = @call_resolver) && !resolver.declared_function?(predicate)
          base = predicate.rchop
          if resolver.fallible_zero_argument_function?(base)
            fail_lowering(NativeDiagnosticCode::UnresolvedImplicitCall,
              "unresolved implicit call #{predicate}. Write '#{base}()?.#{syntax_node.name}' to propagate before member access", receiver.span)
          end
        end
      end

      # The export scope reserves these exact source calls.
      if kind = ScalarExportSyntax.call_kind(syntax_tree, syntax_node, @export_kind)
        if kind.take_u16_be?
          fail_lowering(NativeDiagnosticCode::InvalidType, "take_u16_be requires 'try' and a declared error variant", syntax_node.span)
        end
        if kind.try_read_u16_be?
          fail_lowering(NativeDiagnosticCode::InvalidType, "read_u16_be requires 'try' and a declared error variant", syntax_node.span)
        end
        return lower_export_call(syntax_tree, syntax_node, kind)
      end

      # Check the receiver's channel even if the member itself is not
      # available in this scalar profile. Supported members returned above.
      if receiver && receiver.kind.try_propagation?
        lower_node(syntax_tree, receiver.ref)
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "member access is outside the scalar slice", syntax_node.span)
      end

      if admission = @macro_call_admission
        if reason = admission.refusal_for_revision_call(@revision, syntax_tree, syntax_node)
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, reason, syntax_node.span)
        end
      end

      if @nominal_method_reservation
        if budget = @budget
          child_count = syntax_node.child_count
          if child_count > 0
            budget.consume!(syntax_node.span, child_count)
            budget.consume!(syntax_node.span, child_count)
          end
        end
      end
      if syntax_node.children.any? { |child| syntax_tree.resolve(child).kind.named_argument? }
        fail_lowering(
          NativeDiagnosticCode::UnsupportedSyntax,
          "named call arguments are outside the native scalar lowering slice",
          syntax_node.span
        )
      end
      name = syntax_node.name || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "call node has no name", syntax_node.span)
      form = syntax_node.call_form || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "call node has no call form", syntax_node.span)
      if @allow_typed_failure && form.parenthesized_direct? && name.in?("handle", "export_result") &&
         !wrapper && !propagation_span && !@call_resolver.try(&.declared_function?(name))
        if name == "export_result" && syntax_node.ref != @mapped_export_statement
          fail_lowering(NativeDiagnosticCode::InvalidType, "export_result must be the complete body of a mapped C export", syntax_node.span)
        end
        call = syntax_node.children.first?.try { |ref| syntax_tree.resolve(ref) }
        unless call && call.kind.call? && call.call_form.try(&.parenthesized_direct?)
          fail_lowering(NativeDiagnosticCode::InvalidType, "#{name} requires a direct fallible call", syntax_node.span)
        end
        return lower_call(syntax_tree, call, wrapper: syntax_node)
      end
      if form.operator? && name == "&-"
        if @source_call_resolver
          fail_lowering(
            NativeDiagnosticCode::UnsupportedSyntax,
            "graph primitives do not yet authorize wrapping Int32 subtraction",
            syntax_node.span,
          )
        end
        syntax_children = syntax_node.children
        unless syntax_children.size == 2
          fail_lowering(
            NativeDiagnosticCode::UnsupportedSyntax,
            "wrapping Int32 subtraction requires exactly two operands",
            syntax_node.span,
          )
        end
        children = syntax_children.map { |child| lower_node(syntax_tree, child) }
        unless children.all? { |child| type_of(child).int32? }
          fail_lowering(NativeDiagnosticCode::InvalidType, "wrapping subtraction requires Int32 operands", syntax_node.span)
        end
        operator_span = syntax_node.name_span ||
                        fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "wrapping subtraction has no operator source span", syntax_node.span)
        return append(ScalarNodeKind::SubtractWrapping, syntax_node.span, nil, nil, nil, children, operator_span: operator_span)
      end
      if form.operator? && name.in?("+", "-", "*")
        syntax_children = syntax_node.children
        valid_arity = case name
                      when "+", "-"
                        syntax_children.size == 1 || syntax_children.size == 2
                      when "*"
                        syntax_children.size == 2
                      else
                        false
                      end
        unless valid_arity
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "arithmetic operator arity is outside the scalar slice", syntax_node.span)
        end

        children = syntax_children.map { |child| lower_node(syntax_tree, child) }
        kind = checked_arithmetic_kind(name, children, syntax_node.span, syntax_tree.language_profile)
        if resolver = @source_call_resolver
          unless name.in?("+", "*") && syntax_children.size == 2
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "graph primitives admit only binary + and *", syntax_node.span)
          end
          operand_types = children.map { |child| type_of(child) }
          resolver.record_primitive(
            syntax_tree,
            syntax_node.ref,
            syntax_children,
            operand_types,
            ScalarValueType::Int32,
            @budget,
          )
        end
        return append(kind, syntax_node.span, nil, nil, nil, children)
      end

      if ScalarComparisonSyntax.comparison?(syntax_node)
        spine = ScalarComparisonSyntax.spine(syntax_tree, syntax_node)
        unless spine
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "comparison operators require two operands", syntax_node.span)
        end
        operand_syntax_refs, operators = spine
        if @source_call_resolver && !(name == ">" && operators.size == 1 && operand_syntax_refs.size == 2)
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "graph primitives admit only a single direct > comparison", syntax_node.span)
        end

        children = [] of NodeRef
        operand_syntax_refs.each_with_index do |child, index|
          if index >= 2
            @control_depth += 1
            begin
              children << lower_node(syntax_tree, child)
            ensure
              @control_depth -= 1
            end
          else
            children << lower_node(syntax_tree, child)
          end
        end
        validate_comparison_edges!(operators, children, syntax_node.span, syntax_tree.language_profile)
        if resolver = @source_call_resolver
          operand_types = children.map { |child| type_of(child) }
          resolver.record_primitive(
            syntax_tree,
            syntax_node.ref,
            operand_syntax_refs,
            operand_types,
            ScalarValueType::Bool,
            @budget,
          )
        end
        if operators.size == 1
          return append(ScalarNodeKind::Compare, syntax_node.span, nil, nil, operators.first, children)
        end

        policies = [] of CompareMiddlePolicy
        index = 1
        while index < operand_syntax_refs.size - 1
          # Match bindings may be parsed as implicit Calls and lowered to
          # LocalRead. The policy must describe the actual scalar operand.
          operand_kind = @nodes[children[index].index.to_i32].kind
          policy = case operand_kind
                   when .integer_literal?
                     CompareMiddlePolicy::ReuseNumber
                   when .local_read?
                     CompareMiddlePolicy::ReadLocalAgain
                   else
                     CompareMiddlePolicy::MaterializeOnce
                   end
          policies << policy
          index += 1
        end
        return append(
          ScalarNodeKind::CompareChain,
          syntax_node.span,
          nil,
          nil,
          nil,
          children,
          comparison_operators: operators,
          comparison_middle_policies: policies
        )
      end

      if form.parenthesized_direct?
        if @source_call_resolver
          syntax_name_span = syntax_node.name_span || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "direct call has no source name span", syntax_node.span)
          return lower_source_call(syntax_tree, syntax_node, syntax_node.children, name, syntax_name_span)
        end
        resolver = @call_resolver || fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "direct function calls are outside the scalar slice", syntax_node.span)
        resolution = resolver.resolve(name, syntax_node.children.size.to_i32, syntax_node.span)
        if wrapper && wrapper.kind.case?
          unless resolution.failure_type && resolution.failure_domain
            raise ScalarMatchError.new(wrapper.span, "native fallible match requires a declared error domain")
          end
        elsif wrapper
          unless resolution.failure_type
            fail_lowering(NativeDiagnosticCode::InvalidType, "#{wrapper.name} requires a fallible call", syntax_node.span)
          end
          handler = begin
            ScalarFailureHandler.capture(syntax_tree, wrapper, resolution.failure_domain, resolution.result_type, @status_map)
          rescue ex : ArgumentError
            fail_lowering(NativeDiagnosticCode::InvalidType, ex.message.not_nil!, wrapper.span)
          end
        else
          validate_call_failure!(resolution, name, syntax_node.span, propagation_span)
        end
        syntax_name_span = syntax_node.name_span || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "direct call has no source name span", syntax_node.span)
        parameter_types = resolution.parameter_types
        arguments = syntax_node.children.map { |child| lower_node(syntax_tree, child) }
        unless arguments.size == parameter_types.size
          fail_lowering(NativeDiagnosticCode::InvalidType, "function call argument count differs from its signature", syntax_node.span)
        end
        arguments.each_with_index do |argument, index|
          unless type_of(argument) == parameter_types[index]
            fail_lowering(NativeDiagnosticCode::InvalidType, "function call argument type differs from its signature", syntax_node.span)
          end
        end
        if wrapper && wrapper.kind.case?
          success = @match_context.not_nil!.result_domain(resolution.reference) if resolution.result_type.enum_value?
          plan = ScalarMatchPlan.capture(syntax_tree, wrapper, resolution.result_type, resolution.failure_domain,
            fallible: true, binding_slot: @local_names.size, success_domain: success)
          arguments.concat(lower_match_arms(syntax_tree, plan))
        elsif handler
          @control_depth += 1
          begin
            handler.arms.each do |arm|
              lowered = lower_node(syntax_tree, arm)
              unless type_of(lowered) == resolution.result_type
                fail_lowering(NativeDiagnosticCode::InvalidType, "handler must return #{resolution.result_type}", syntax_tree.resolve(arm).span)
              end
              arguments << lowered
            end
          ensure
            @control_depth -= 1
          end
        end
        call_kind = propagation_span ? ScalarNodeKind::TryCall : ScalarNodeKind::FunctionCall
        return append(
          plan ? ScalarNodeKind::MatchCall : (handler ? ScalarNodeKind::HandledCall : call_kind),
          wrapper.try(&.span) || propagation_span || syntax_node.span,
          nil,
          nil,
          name,
          arguments,
          function_ref: resolution.reference,
          call_result_type: resolution.result_type,
          function_name_span: syntax_name_span,
          function_syntax_ref: syntax_node.ref,
          handler: handler,
          match_plan: plan,
        )
      end

      if form.receiver_parenthesized?
        children = syntax_node.children
        owner_ref = children.first? || fail_lowering(
          NativeDiagnosticCode::InvalidScalarTree,
          "explicit receiver call has no owner expression",
          syntax_node.span
        )
        syntax_name_span = syntax_node.name_span || fail_lowering(
          NativeDiagnosticCode::InvalidScalarTree,
          "explicit receiver call has no source name span",
          syntax_node.span
        )
        if @source_call_resolver
          argument_refs = children[1..]
          return lower_source_call(syntax_tree, syntax_node, argument_refs, name, syntax_name_span)
        end
        argument_count = (children.size - 1).to_i32
        resolution = if resolver = @project_nominal_method_resolver
                       resolver.resolve_source_call(
                         syntax_tree,
                         owner_ref,
                         syntax_node.ref,
                         name,
                         argument_count,
                         syntax_node.span,
                         syntax_name_span,
                         @budget,
                       )
                     elsif index = @nominal_method_index
                       index.resolve_source_call(
                         index.parse_result,
                         owner_ref,
                         syntax_node.ref,
                         name,
                         argument_count,
                         syntax_node.span,
                         syntax_name_span,
                         @budget,
                       )
                     elsif reservation = @nominal_method_reservation
                       reservation.resolve_source_call(
                         syntax_tree,
                         owner_ref,
                         syntax_node.ref,
                         name,
                         argument_count,
                         syntax_node.span,
                         syntax_name_span,
                         @budget,
                       )
                     else
                       fail_lowering(
                         NativeDiagnosticCode::UnsupportedSyntax,
                         "explicit receiver calls are outside the scalar slice",
                         syntax_node.span,
                       )
                     end
        unless resolution.success?
          raise ScalarCallResolutionError.new(resolution.diagnostic || NativeDiagnostic.new(
            NativeDiagnosticCode::UnsupportedSyntax,
            "explicit receiver call is unavailable in the nominal method slice",
            syntax_node.span
          ))
        end
        reference = resolution.reference || fail_lowering(
          NativeDiagnosticCode::InvalidScalarTree,
          "resolved explicit receiver call has no method reference",
          syntax_node.span
        )
        result_type = resolution.result_type || fail_lowering(
          NativeDiagnosticCode::InvalidScalarTree,
          "resolved explicit receiver call has no result type",
          syntax_node.span
        )
        @budget.try(&.consume!(syntax_node.span, argument_count)) if argument_count > 0
        @budget.try(&.consume!(syntax_node.span)) if @nominal_method_reservation
        parameter_types = resolution.parameter_types
        argument_refs = [] of NodeRef
        children.each_with_index do |child, index|
          argument_refs << child if index > 0
        end
        arguments = argument_refs.map { |argument_ref| lower_node(syntax_tree, argument_ref) }
        unless arguments.size == parameter_types.size
          fail_lowering(NativeDiagnosticCode::InvalidType, "nominal method argument count differs from its signature", syntax_node.span)
        end
        arguments.each_with_index do |argument, index|
          unless type_of(argument) == parameter_types[index]
            fail_lowering(NativeDiagnosticCode::InvalidType, "nominal method argument type differs from its signature", syntax_node.span)
          end
        end
        return append(
          ScalarNodeKind::FunctionCall,
          syntax_node.span,
          nil,
          nil,
          name,
          arguments,
          call_result_type: result_type,
          function_name_span: syntax_name_span,
          function_syntax_ref: syntax_node.ref,
          call_target: ScalarCallTarget.new(reference)
        )
      end

      if form.implicit?
        suggest_parentheses = false
        if syntax_tree.language_profile.experimental_adamas?
          suggest_parentheses = @call_resolver.try(&.zero_argument_function?(name)) == true
          if @source_call_resolver && (admission = @macro_call_admission)
            suggest_parentheses ||= admission.zero_argument_graph_function?(syntax_tree, syntax_node)
          end
        end
        raise ScalarLoweringAbort.new(
          NativeDiagnostic.unresolved_implicit_call(name, syntax_node.span, suggest_parentheses: suggest_parentheses)
        )
      end
      fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "call form is outside the scalar slice", syntax_node.span)
    end

    private def validate_call_failure!(
      resolution : ScalarResolvedCall,
      name : String,
      call_span : SourceSpan,
      propagation_span : SourceSpan?,
    ) : Nil
      callee_failure = resolution.failure_type
      if propagation_span
        operator = propagation_span.start_byte == call_span.start_byte ? "?." : "try"
        unless callee_failure
          fail_lowering(NativeDiagnosticCode::InvalidType, "'#{operator}' requires a typed error channel on '#{name}'", propagation_span)
        end
        enclosing_failure = @failure_type
        unless @allow_typed_failure && enclosing_failure
          fail_lowering(NativeDiagnosticCode::InvalidType, "'#{operator}' requires an enclosing function with a typed error channel", propagation_span)
        end
        inner = resolution.failure_domain
        outer = @failure_domain
        compatible = inner ? outer.try(&.includes?(inner)) : outer.nil?
        unless enclosing_failure == callee_failure && compatible
          fail_lowering(NativeDiagnosticCode::InvalidType, "'#{operator}' cannot propagate #{inner.try(&.describe) || callee_failure} into the enclosing #{outer.try(&.describe) || enclosing_failure} error channel", propagation_span)
        end
      elsif callee_failure
        fail_lowering(NativeDiagnosticCode::InvalidType, "fallible call '#{name}' requires 'try' or 'handle'", call_span)
      end
    end

    private def lower_source_call(
      syntax_tree : SyntaxTree,
      syntax_node : SyntaxNode,
      argument_refs : Array(NodeRef),
      name : String,
      name_span : SourceSpan,
    ) : NodeRef
      resolver = @source_call_resolver || fail_lowering(
        NativeDiagnosticCode::InvalidScalarTree,
        "checked source-call resolver is unavailable",
        syntax_node.span,
      )
      arguments = argument_refs.map { |argument_ref| lower_node(syntax_tree, argument_ref) }
      argument_types = arguments.map { |argument| type_of(argument) }
      resolution = resolver.resolve_source_call(
        syntax_tree,
        syntax_node.ref,
        argument_refs,
        argument_types,
        @budget,
      )
      parameter_types = resolution.parameter_types
      unless arguments.size == parameter_types.size
        fail_lowering(NativeDiagnosticCode::InvalidType, "source call argument count differs from its signature", syntax_node.span)
      end
      arguments.each_with_index do |argument, index|
        unless type_of(argument) == parameter_types[index]
          fail_lowering(NativeDiagnosticCode::InvalidType, "source call argument type differs from its signature", syntax_node.span)
        end
      end
      append(
        ScalarNodeKind::FunctionCall,
        syntax_node.span,
        nil,
        nil,
        name,
        arguments,
        call_result_type: resolution.result_type,
        function_name_span: name_span,
        function_syntax_ref: syntax_node.ref,
        call_target: resolution.call_target,
      )
    end

    private def validate_comparison_edges!(
      operators : Array(String), children : Array(NodeRef), span : SourceSpan, profile : SourceLanguageProfile,
    ) : Nil
      operators.each_with_index do |operator, index|
        left_type = type_of(children[index])
        right_type = type_of(children[index + 1])
        if operator.in?("<", "<=", ">", ">=")
          unless left_type == right_type && left_type.ordered?
            message = profile.experimental_adamas? ? "ordered comparisons require operands of the same supported integer type" : "ordered comparisons require Int32 operands"
            fail_lowering(NativeDiagnosticCode::InvalidType, message, span)
          end
        elsif left_type != right_type || !(left_type.ordered? || left_type.bool?)
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "equality operands must have the same supported type", span)
        end
      end
    end

    private def checked_arithmetic_kind(
      operator : String, children : Array(NodeRef), span : SourceSpan, profile : SourceLanguageProfile,
    ) : ScalarNodeKind
      left = type_of(children.first)
      if children.size == 1
        return operator == "+" ? ScalarNodeKind::Positive : ScalarNodeKind::NegateChecked if left.int32?
      else
        right = type_of(children.last)
        kind = case operator
               when "+" then ScalarNodeKind::AddChecked
               when "-" then ScalarNodeKind::SubtractChecked
               else          ScalarNodeKind::MultiplyChecked
               end
        return kind if kind.checked_binary_result(left, right)
      end

      message = if children.any? { |child| type_of(child).byte_unit? }
                  "unsupported byte arithmetic. Use offset + count, offset - offset, or count - count"
                elsif profile.experimental_adamas?
                  "checked arithmetic requires Int32 operands or two UInt64 operands for + and -"
                else
                  "checked arithmetic requires Int32 operands"
                end
      fail_lowering(NativeDiagnosticCode::InvalidType, message, span)
    end

    private def lower_export_call(tree : SyntaxTree, node : SyntaxNode, kind : ScalarNodeKind) : NodeRef
      children = ScalarExportSyntax.operands(node, kind).map do |child|
        kind.reads_byte_remainder? ? lower_byte_receiver(tree, child) : lower_node(tree, child)
      end
      unless children.each_with_index.all? { |child, index| kind.export_operand?(index, type_of(child)) }
        message = case kind
                  when .byte_count_from_u_int64?                     then "ByteCount.new requires UInt64"
                  when .u_int32_to_u_int64?                          then "to_u64 requires a UInt32 receiver in a borrowed export"
                  when .borrowed_int32_load?, .borrowed_int32_store? then "#{node.name} requires BorrowedInt32 and store requires Int32"
                  when .frame_stage_output?                          then "stage requires a FrameOutput receiver and two UInt32 fields"
                  else                                                    "#{node.name} requires a BorrowedBytes receiver"
                  end
        fail_lowering(NativeDiagnosticCode::InvalidType, message, node.span)
      end
      append(kind, node.span, nil, nil, nil, children)
    end

    private def lower_if(syntax_tree : SyntaxTree, syntax_node : SyntaxNode) : NodeRef
      if syntax_tree.receiver_brace_postfix_control_member?(syntax_node.ref)
        fail_lowering(
          NativeDiagnosticCode::UnsupportedSyntax,
          "postfix receiver brace conditions are outside the native scalar slice",
          syntax_node.span
        )
      end
      if syntax_tree.if_chain_member?(syntax_node.ref)
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "if/elsif chains are outside the native scalar slice", syntax_node.span)
      end

      lower_conditional(syntax_tree, syntax_node, ScalarNodeKind::If, bool_condition: false)
    end

    private def lower_unless(syntax_tree : SyntaxTree, syntax_node : SyntaxNode) : NodeRef
      unless syntax_tree.language_profile.experimental_adamas?
        fail_lowering(
          NativeDiagnosticCode::UnsupportedSyntax,
          "syntax node is outside the scalar slice",
          syntax_node.span,
        )
      end
      unless syntax_node.end_span && syntax_node.children.size == 3
        fail_lowering(
          NativeDiagnosticCode::UnsupportedSyntax,
          "unless modifiers are outside the native scalar slice",
          syntax_node.span,
        )
      end

      lower_conditional(syntax_tree, syntax_node, ScalarNodeKind::Unless, bool_condition: true)
    end

    private def lower_union_cast(syntax_tree : SyntaxTree, node : SyntaxNode) : NodeRef
      unless @allows_local_union
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "syntax node is outside the scalar slice", node.span)
      end
      kind = ScalarExportSyntax.union_kind(syntax_tree, node) ||
             fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "native union cast target must be Int32 | Bool", syntax_tree.resolve(node.children.last).span)
      operand = lower_node(syntax_tree, node.children.first)
      unless type_of(operand).in?(ScalarValueType::Int32, ScalarValueType::Bool)
        fail_lowering(NativeDiagnosticCode::InvalidType, "native union cast operand must be Int32 or Bool", @nodes[operand.index.to_i32].span)
      end
      append(kind, node.span, nil, nil, nil, [operand])
    end

    private def lower_union_test(syntax_tree : SyntaxTree, node : SyntaxNode) : NodeRef
      unless @allows_local_union
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "syntax node is outside the scalar slice", node.span)
      end
      kind = ScalarExportSyntax.union_kind(syntax_tree, node) ||
             fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "native union tests admit Int32 or Bool", syntax_tree.resolve(node.children.last).span)
      receiver = lower_node(syntax_tree, node.children.first)
      unless type_of(receiver).int32_or_bool?
        fail_lowering(NativeDiagnosticCode::InvalidType, "native union test receiver must have type Int32 | Bool", @nodes[receiver.index.to_i32].span)
      end
      append(kind, node.span, nil, nil, nil, [receiver])
    end

    private def wrap_union_arm(arm : NodeRef) : NodeRef
      append(ScalarNodeKind::UnionWrap, @nodes[arm.index.to_i32].span, nil, nil, nil, [arm])
    end

    private def lower_conditional(
      syntax_tree : SyntaxTree,
      syntax_node : SyntaxNode,
      kind : ScalarNodeKind,
      bool_condition : Bool,
    ) : NodeRef
      children = syntax_node.children
      unless children.size == 3
        fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "conditional requires a condition and two value arms", syntax_node.span)
      end
      form = bool_condition ? "unless" : "if"

      @control_depth += 1
      begin
        condition = lower_node(syntax_tree, children[0])
        condition_type = type_of(condition)
        if bool_condition
          unless condition_type.bool?
            fail_lowering(
              NativeDiagnosticCode::InvalidType,
              "unless conditions must be Bool",
              syntax_tree.resolve(children[0]).span,
            )
          end
        else
          if condition_type.no_value?
            fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "NoValue conditions are outside this slice", syntax_node.span)
          end
          unless condition_type.int32? || condition_type.bool?
            fail_lowering(NativeDiagnosticCode::InvalidType, "if conditions must be Bool or Int32", syntax_node.span)
          end
        end
        # Visit source arms in their original order to preserve local binding
        # and refusal behavior. The backend owns Unless branch polarity.
        if syntax_tree.resolve(children[1]).kind.nop?
          fail_lowering(
            NativeDiagnosticCode::UnsupportedSyntax,
            "#{form} requires a then arm with a value in the native scalar slice",
            syntax_node.span,
          )
        end
        then_value = lower_node(syntax_tree, children[1])
        if syntax_tree.resolve(children[2]).kind.nop?
          if (ending = syntax_node.end_span) && terminates?(then_value)
            then_span = @nodes[then_value.index.to_i32].span
            layout = SyntaxSourceLayout.new(@revision)
            if layout.skip_complete_control_separators(then_span.end_byte, ending.start_byte) == ending.start_byte
              return append(kind, syntax_node.span, nil, nil, nil, [condition, then_value])
            end
          end
          message = if syntax_node.end_span.nil? && SyntaxNodeExpressionValidator.postfix_control_node?(
                         syntax_node, children.map { |child| syntax_tree.resolve(child) }
                       )
                      "#{form} modifiers are outside the native scalar slice"
                    else
                      "#{form} requires an else arm with a value in the native scalar slice"
                    end
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, message, syntax_node.span)
        end
        else_value = lower_node(syntax_tree, children[2])
      ensure
        @control_depth -= 1
      end

      then_type = type_of(then_value)
      else_type = type_of(else_value)
      if @allows_local_union && ((then_type.int32? && else_type.bool?) || (then_type.bool? && else_type.int32?))
        then_value = wrap_union_arm(then_value)
        else_value = wrap_union_arm(else_value)
      end
      result_type = ScalarFailureFlow.arm_type(type_of(then_value), type_of(else_value), terminates?(then_value), terminates?(else_value))
      unless result_type && (result_type.scoped_to?(@export_kind) || (result_type.u_int32? && @stack_object_profile))
        fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "#{form} arms must produce the same supported value type", syntax_node.span)
      end
      append(kind, syntax_node.span, nil, nil, nil, [condition, then_value, else_value])
    end

    private def lower_while(syntax_tree : SyntaxTree, syntax_node : SyntaxNode) : NodeRef
      children = syntax_node.children
      @control_depth += 1
      begin
        condition = lower_node(syntax_tree, children[0])
        condition_type = type_of(condition)
        if condition_type.no_value?
          fail_lowering(NativeDiagnosticCode::UnsupportedSyntax, "NoValue conditions are outside this slice", syntax_node.span)
        end
        unless condition_type.int32? || condition_type.bool?
          fail_lowering(NativeDiagnosticCode::InvalidType, "while conditions must be Bool or Int32", syntax_node.span)
        end
        loop_body = syntax_tree.resolve(children[1])
        statements = loop_body.kind.expressions? ? loop_body.children : [children[1]]
        prefix = ScalarContractSyntax.prefix(syntax_tree, statements, invariant: true)
        @loop_statements.concat(statements)
        if prefix == 0
          body = lower_node(syntax_tree, children[1])
        else
          if prefix == statements.size
            fail_lowering(NativeDiagnosticCode::InvalidContract, "a loop invariant requires an executable loop body", loop_body.span)
          end
          lowered = statements.skip(prefix).map { |ref| lower_node(syntax_tree, ref) }
          span = SourceSpan.new(@revision, syntax_tree.resolve(statements[prefix]).span.start_byte, loop_body.span.end_byte)
          body = append(ScalarNodeKind::Sequence, span, nil, nil, nil, lowered)
        end
      ensure
        @control_depth -= 1
      end
      append(ScalarNodeKind::While, syntax_node.span, nil, nil, nil, [condition, body])
    end

    private def append(
      kind : ScalarNodeKind,
      span : SourceSpan,
      value : Int32 | UInt64 | Nil,
      local_slot : Int32?,
      name : String?,
      children : Array(NodeRef),
      bool_value : Bool? = nil,
      comparison_operators : Array(String)? = nil,
      comparison_middle_policies : Array(CompareMiddlePolicy)? = nil,
      function_ref : FunctionRef? = nil,
      call_result_type : ScalarValueType? = nil,
      function_name_span : SourceSpan? = nil,
      function_syntax_ref : NodeRef? = nil,
      call_target : ScalarCallTarget? = nil,
      local_op_assignment_operator : ScalarLocalOpAssignmentOperator? = nil,
      operator_span : SourceSpan? = nil,
      handler : ScalarFailureHandler? = nil,
      match_plan : ScalarMatchPlan? = nil,
    ) : NodeRef
      if budget = @budget
        budget.consume!(span)
      end
      span.validate_for!(@revision)
      ref = NodeRef.new(@arena_id, @nodes.size.to_i64)
      @nodes << ScalarNode.new(ref, kind, span, value, local_slot, name, children, bool_value,
        comparison_operators, comparison_middle_policies, function_ref, call_result_type,
        function_name_span, function_syntax_ref, call_target, local_op_assignment_operator, operator_span, handler, match_plan)
      if @failure_type || @scope_result
        @terminating_nodes << ScalarFailureFlow.terminates?(kind, children, match_plan) { |child| terminates?(child) }
        if terminates?(ref)
          @node_types << ScalarValueType::NoValue
          @match_flow.try(&.record(@nodes.last, ScalarValueType::NoValue))
          return ref
        end
      end
      node_type = kind.export_call_result || case kind
      when .sequence?
        children.empty? ? ScalarValueType::NoValue : type_of(children.last)
      when .group?
        type_of(children.first)
      when .int32_literal?, .failure_variant?, .multiply_checked?, .subtract_wrapping?, .local_op_assign_checked?, .positive?, .negate_checked?
        ScalarValueType::Int32
      when .u_int64_literal?
        ScalarValueType::UInt64
      when .u_int32_literal?
        ScalarValueType::UInt32
      when .frame_status_literal?
        ScalarValueType::FrameStatus
      when .add_checked?, .subtract_checked?
        left, right = children
        kind.checked_binary_result(type_of(left), type_of(right)).not_nil!
      when .union_wrap?
        ScalarValueType::Int32OrBool
      when .bool?, .boolean_not?, .compare?, .compare_chain?, .membership?, .and?, .or?, .union_test?
        ScalarValueType::Bool
      when .enum_literal?
        ScalarValueType::EnumValue
      when .match?, .match_call?
        match_plan.not_nil!.result_type(children) { |child| terminates?(child) ? nil : type_of(child) }
      when .call?
        call_result_type || fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "FunctionCall has no result type", span)
      when .stack_object_init?
        ScalarValueType::NoValue
      when .stack_object_read?
        @local_types[local_slot.not_nil!]
      when .local_read?
        @local_types[local_slot.not_nil!]
      when .assign?
        type_of(children.first)
      when .discard_assign?
        type_of(children.first)
      when .if?, .unless?
        if else_arm = children[2]?
          then_arm = children[1]
          ScalarFailureFlow.arm_type(type_of(then_arm), type_of(else_arm), terminates?(then_arm), terminates?(else_arm)).not_nil!
        else
          ScalarValueType::NoValue
        end
      when .while?, .failure_return?, .success_return?, .defer_call?, .own_cursor?, .cursor_break?
        ScalarValueType::NoValue
      else
        fail_lowering(NativeDiagnosticCode::InvalidScalarTree, "unknown scalar node kind", span)
      end
      @node_types << node_type
      @match_flow.try(&.record(@nodes.last, node_type))
      ref
    end

    private def type_of(ref : NodeRef) : ScalarValueType
      @node_types[ref.index.to_i32]
    end

    private def terminates?(ref : NodeRef) : Bool
      (@failure_type || @scope_result) ? @terminating_nodes[ref.index.to_i32] : false
    end

    private def fail_lowering(code : NativeDiagnosticCode, message : String, range : SourceSpan | RawByteRange) : NoReturn
      raise ScalarLoweringAbort.new(NativeDiagnostic.new(code, message, range))
    end

    private def failure(code : NativeDiagnosticCode, message : String) : ScalarLoweringResult
      ScalarLoweringResult.new(nil, NativeDiagnostic.new(code, message))
    end
  end
end
