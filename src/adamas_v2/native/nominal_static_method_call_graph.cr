module AdamasV2
  private class NominalStaticMethodCallGraphError < ArgumentError
    getter diagnostic : NativeDiagnostic

    def initialize(@diagnostic : NativeDiagnostic)
      super(@diagnostic.message)
    end
  end

  private struct NominalStaticMethodCallSourceBinding
    getter target : NominalStaticMethodRef
    getter target_slot : Int32
    getter method_name : String
    getter call_span : SourceSpan
    getter name_span : SourceSpan
    getter argument_refs : Array(NodeRef)

    def initialize(
      @target : NominalStaticMethodRef,
      @target_slot : Int32,
      @method_name : String,
      @call_span : SourceSpan,
      @name_span : SourceSpan,
      argument_refs : Array(NodeRef),
    )
      @argument_refs = argument_refs.dup
    end
  end

  private struct NominalStaticMethodCallGraphEdge
    getter target_slot : Int32
    getter call_span : SourceSpan

    def initialize(@target_slot : Int32, @call_span : SourceSpan)
    end
  end

  # Independently binds the source-call set to scalar-call targets and rejects
  # recursion across the entire helper unit, including unreachable methods.
  private class NominalStaticMethodCallGraph
    def self.validate!(
      tree : SyntaxTree,
      records : Array(NominalStaticMethodRecord),
      reservation : NominalStaticMethodReservation,
      budget : ScalarCompileBudget?,
    ) : NativeDiagnostic?
      root_span : SourceSpan? = nil
      unless tree.class == SyntaxTree && tree.arena_id.class == ArenaId
        return NativeDiagnostic.new(
          NativeDiagnosticCode::InvalidScalarTree,
          "helper call graph requires an exact syntax tree and arena",
        )
      end
      span = tree.resolve(tree.root).span
      root_span = span
      count = records.size
      charge_scaled!(budget, span, count.to_i64, 4_i64)
      adjacency = Array(Array(NominalStaticMethodCallGraphEdge)).new(count) { [] of NominalStaticMethodCallGraphEdge }

      records.each_with_index do |record, source_slot|
        unless record.reference.class == NominalStaticMethodRef
          return invalid("helper body record requires an exact method reference", record.body_source_span)
        end
        record.reference.validate_for!(reservation.table_owner, reservation.entry_count.to_i64)
        unless record.reference.slot == source_slot.to_i64 && record.body.class == ScalarTree &&
               record.body.arena_id.class == ArenaId && record.body.revision.same?(tree.revision)
          return invalid("helper body record is not in its reserved source slot", record.body_source_span)
        end

        bindings = {} of NodeRef => NominalStaticMethodCallSourceBinding
        charge_count!(budget, record.body_source_span, 1_i64)
        diagnostic = collect_source_edges!(tree, record.body_source_ref, reservation, bindings, adjacency[source_slot], budget)
        return diagnostic if diagnostic

        body = record.body
        scalar_count = body.root.index + 1_i64
        charge_scaled!(budget, record.body_source_span, scalar_count, 2_i64)
        scalar_nodes = body.nodes
        seen_calls = {} of NodeRef => Bool
        scalar_call_count = 0_i64
        scalar_nodes.each do |node|
          unless node.class == ScalarNode
            return invalid("helper body contains a noncanonical scalar node", record.body_source_span)
          end
          call_target = node.call_target
          if call_target && call_target.class != ScalarCallTarget
            return invalid("helper body contains a noncanonical scalar call target", node.span)
          end
          unless node.kind.function_call? || (call_target.nil? && node.call_result_type.nil? &&
                 node.function_name_span.nil? && node.function_syntax_ref.nil?)
            return invalid("non-call helper scalar node carries call metadata", node.span)
          end
          if call_target && !node.kind.function_call?
            return invalid("non-call helper scalar node carries a call target", node.span)
          end
          next unless node.kind.function_call?
          scalar_call_count += 1_i64
          unless call_target && call_target.not_nil!.nominal_static_method?
            return invalid("helper body contains a scalar call outside its reserved nominal lane", node.span)
          end
          scalar_ref = call_target.not_nil!.nominal_static_method_ref
          unless scalar_ref && scalar_ref.class == NominalStaticMethodRef
            return invalid("helper scalar call has no exact nominal method ref", node.span)
          end
          syntax_ref = node.function_syntax_ref
          unless syntax_ref
            return invalid("helper scalar call has no source call ref", node.span)
          end
          syntax_ref = syntax_ref.not_nil!
          validate_node_ref!(syntax_ref, tree.arena_id, tree.node_count)
          binding = bindings[syntax_ref]?
          return invalid("scalar helper call has no exact source call edge", node.span) unless binding
          return invalid("one source helper call produced multiple scalar calls", node.span) if seen_calls.has_key?(syntax_ref)

          target = scalar_ref.not_nil!
          target.validate_for!(reservation.table_owner, reservation.entry_count.to_i64)
          expected = binding.not_nil!
          unless target == expected.target && target.slot == expected.target_slot.to_i64 &&
                 node.name == expected.method_name && node.call_result_type == ScalarValueType::Int32 &&
                 same_span?(node.span, expected.call_span) &&
                 node.function_name_span.try { |span| same_span?(span, expected.name_span) } == true
            return invalid("scalar helper target differs from its source-resolved owner and method", expected.call_span)
          end

          target_entry = reservation.entry_for(expected.target)
          charge_count!(budget, node.span, node.child_count.to_i64 + expected.argument_refs.size.to_i64 + 1_i64)
          scalar_arguments = node.children
          unless scalar_arguments.size == expected.argument_refs.size && scalar_arguments.size == target_entry.parameter_count
            return invalid("scalar helper arguments differ from the reserved source signature", expected.call_span)
          end
          scalar_arguments.each_with_index do |scalar_argument, argument_index|
            validate_node_ref!(scalar_argument, body.arena_id, scalar_count)
            scalar_argument_node = body.resolve(scalar_argument)
            source_argument = tree.resolve(expected.argument_refs[argument_index])
            unless same_span?(scalar_argument_node.span, source_argument.span) &&
                   body.value_type(scalar_argument) == target_entry.parameter_type_at(argument_index.to_i32)
              return invalid("scalar helper argument differs from its exact source argument", expected.call_span)
            end
          end

          charge_count!(budget, node.span, 1_i64)
          seen_calls[syntax_ref] = true
        end

        unless scalar_call_count == bindings.size.to_i64 && seen_calls.size == bindings.size
          return invalid("helper source and scalar call edges are not a one-to-one mapping", record.body_source_span)
        end
      end

      reject_cycles!(adjacency, budget, span)
    rescue ex : ArgumentError | IndexError
      message = "helper call graph failed exact source or target authentication"
      if span = root_span
        invalid(message, span)
      else
        NativeDiagnostic.new(NativeDiagnosticCode::InvalidScalarTree, message)
      end
    end

    private def self.collect_source_edges!(
      tree : SyntaxTree,
      body_source_ref : NodeRef,
      reservation : NominalStaticMethodReservation,
      bindings : Hash(NodeRef, NominalStaticMethodCallSourceBinding),
      edges : Array(NominalStaticMethodCallGraphEdge),
      budget : ScalarCompileBudget?,
    ) : NativeDiagnostic?
      validate_node_ref!(body_source_ref, tree.arena_id, tree.node_count)
      body_source = tree.resolve(body_source_ref)
      charge_count!(budget, body_source.span, 1_i64)
      stack = [body_source_ref]
      visited = {} of NodeRef => Bool
      until stack.empty?
        ref = stack.pop
        validate_node_ref!(ref, tree.arena_id, tree.node_count)
        node = tree.resolve(ref)
        unless node.class == SyntaxNode
          return invalid("helper body contains a noncanonical syntax node", body_source.span)
        end
        validate_node_ref!(node.ref, tree.arena_id, tree.node_count)
        unless node.ref == ref
          return invalid("helper source node does not match its exact arena reference", node.span)
        end
        charge_count!(budget, node.span, 1_i64)
        return invalid("helper body syntax graph repeats a source node", node.span) if visited.has_key?(ref)
        visited[ref] = true

        charge_count!(budget, node.span, node.child_count.to_i64)
        children = node.children
        if node.kind.call?
          form = node.call_form
          if form.try(&.operator?) != true && form.try(&.receiver_parenthesized?) != true
            return unsupported("helper bodies support only operator and owner-qualified source calls", node.span)
          end
        end
        if node.kind.call? && node.call_form.try(&.receiver_parenthesized?) == true
          owner_ref = children.first?
          name = node.name
          name_span = node.name_span
          unless owner_ref && name && name_span && !children.empty?
            return invalid("helper source call lacks an exact receiver or method name", node.span)
          end
          if children.skip(1).any? { |argument_ref| ExpressionGrammar.call_argument_wrapper_kind?(tree.resolve(argument_ref).kind) }
            return unsupported("helper calls with splatted or out arguments are outside the native scalar slice", node.span)
          end
          argument_count = (children.size - 1).to_i32
          resolution = reservation.resolve_source_call(
            tree,
            owner_ref,
            node.ref,
            name,
            argument_count,
            node.span,
            name_span.not_nil!,
            budget,
          )
          return resolution.diagnostic unless resolution.success?
          target = resolution.reference
          unless target
            return invalid("reserved helper call has no canonical target", node.span)
          end
          target = target.not_nil!
          target_entry = reservation.entry_for(target)
          argument_refs = [] of NodeRef
          charge_scaled!(budget, node.span, argument_count.to_i64, 2_i64)
          charge_count!(budget, node.span, 1_i64)
          index = 1
          while index < children.size
            validate_node_ref!(children[index], tree.arena_id, tree.node_count)
            argument_refs << children[index]
            index += 1
          end
          if bindings.has_key?(node.ref)
            return invalid("helper source call occurs more than once in its body", node.span)
          end
          charge_count!(budget, node.span, 1_i64)
          bindings[node.ref] = NominalStaticMethodCallSourceBinding.new(
            target,
            target_entry.reference.slot.to_i32,
            name,
            node.span,
            name_span.not_nil!,
            argument_refs,
          )
          charge_count!(budget, node.span, 1_i64)
          edges << NominalStaticMethodCallGraphEdge.new(target_entry.reference.slot.to_i32, node.span)
        end

        index = children.size - 1
        while index >= 0
          charge_count!(budget, node.span, 1_i64)
          stack << children[index]
          index -= 1
        end
      end
      nil
    end

    private def self.reject_cycles!(
      adjacency : Array(Array(NominalStaticMethodCallGraphEdge)),
      budget : ScalarCompileBudget?,
      span : SourceSpan,
    ) : NativeDiagnostic?
      count = adjacency.size
      charge_scaled!(budget, span, count.to_i64, 4_i64)
      colors = Array(UInt8).new(count, 0_u8)
      stack_slots = [] of Int32
      stack_next_edge = [] of Int32
      root = 0
      while root < count
        if colors[root] == 0_u8
          colors[root] = 1_u8
          charge_count!(budget, span, 2_i64)
          stack_slots << root.to_i32
          stack_next_edge << 0_i32
          until stack_slots.empty?
            slot = stack_slots.last
            next_edge = stack_next_edge.last
            outgoing = adjacency[slot]
            if next_edge >= outgoing.size
              colors[slot] = 2_u8
              stack_slots.pop
              stack_next_edge.pop
              next
            end

            edge = outgoing[next_edge]
            stack_next_edge[stack_next_edge.size - 1] = next_edge + 1
            charge_count!(budget, edge.call_span, 1_i64)
            target = edge.target_slot
            return unsupported("recursive nominal helper calls are outside the scalar slice", edge.call_span) if colors[target] == 1_u8
            next unless colors[target] == 0_u8

            colors[target] = 1_u8
            charge_count!(budget, edge.call_span, 2_i64)
            stack_slots << target
            stack_next_edge << 0_i32
          end
        end
        root += 1
      end
      nil
    end

    private def self.same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end

    private def self.validate_node_ref!(reference : NodeRef, arena : ArenaId, node_count : Int64) : Nil
      unless reference.class == NodeRef && arena.class == ArenaId && reference.owner.class == ArenaId
        raise ArgumentError.new("helper call graph requires exact node refs and arena owners")
      end
      reference.validate_for!(arena, node_count)
    end

    private def self.invalid(message : String, range : SourceSpan) : NativeDiagnostic
      NativeDiagnostic.new(NativeDiagnosticCode::InvalidScalarTree, message, range)
    end

    private def self.unsupported(message : String, range : SourceSpan) : NativeDiagnostic
      NativeDiagnostic.new(NativeDiagnosticCode::UnsupportedSyntax, message, range)
    end

    private def self.charge_count!(budget : ScalarCompileBudget?, span : SourceSpan, count : Int64) : Nil
      return unless budget
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if count > ScalarCompileBudget::MAX_ITEMS
      budget.consume!(span, count.to_i32)
    end

    private def self.charge_scaled!(budget : ScalarCompileBudget?, span : SourceSpan, count : Int64, factor : Int64) : Nil
      return unless budget
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if factor <= 0 || count > ScalarCompileBudget::MAX_ITEMS.to_i64 / factor
      charge_count!(budget, span, count * factor)
    end
  end
end
