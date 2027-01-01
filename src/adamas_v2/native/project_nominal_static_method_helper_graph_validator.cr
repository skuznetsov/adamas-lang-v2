require "set"
require "./project_nominal_static_method_inventory"

module AdamasV2
  private struct ProjectNominalStaticMethodCallEdge
    getter caller_ref : NominalStaticMethodRef
    getter target_ref : NominalStaticMethodRef
    getter call_ref : NodeRef
    getter call_span : SourceSpan
    getter source_call : SyntaxNode
    getter resolution : NominalStaticMethodResolution
    getter target_entry : ProjectNominalStaticMethodEntry

    def initialize(
      @caller_ref : NominalStaticMethodRef,
      @target_ref : NominalStaticMethodRef,
      @call_ref : NodeRef,
      @call_span : SourceSpan,
      @source_call : SyntaxNode,
      @resolution : NominalStaticMethodResolution,
      @target_entry : ProjectNominalStaticMethodEntry,
    )
    end
  end

  # Reconstructs helper edges independently from source and scalar bodies. The
  # inventory snapshot is authenticated once; per-edge operations use only the
  # local index's non-reentrant resolver and canonical ref lookup.
  private class ProjectNominalStaticMethodHelperGraphValidator
    @source_origins : ProjectSourceOrigins
    @entries : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
    @index : NominalStaticMethodIndex?
    @edges_by_method : Hash(NominalStaticMethodRef, Array(ProjectNominalStaticMethodCallEdge))?

    def initialize(
      @source_origins : ProjectSourceOrigins,
      methods : ProjectNominalStaticMethodInventory,
      budget : ScalarCompileBudget,
      span : SourceSpan,
    )
      count = methods.entry_count.to_i64
      charge_count!(budget, span, count)
      snapshot = methods.entries
      unless snapshot.size.to_i64 == count
        raise ArgumentError.new("nominal inventory changed while taking its canonical entry snapshot")
      end
      charge_count!(budget, span, count)
      @entries = {} of NominalStaticMethodRef => ProjectNominalStaticMethodEntry
      @index = nil
      @edges_by_method = nil

      snapshot.each do |entry|
        methods.authenticate_entry!(entry, budget)
        record = entry.method_record
        reference = record.reference
        unless reference.class == NominalStaticMethodRef
          raise ArgumentError.new("nominal inventory record has an inexact method reference")
        end
        if canonical_index = @index
          unless entry.method_index.table_owner == canonical_index.table_owner &&
                 entry.method_index.parse_result.same?(canonical_index.parse_result) &&
                 entry.method_index.syntax_tree.same?(canonical_index.syntax_tree)
            raise ArgumentError.new("nominal inventory entries do not share one helper index")
          end
        else
          @index = entry.method_index
        end
        canonical_index = @index.not_nil!
        resolved = canonical_index.resolve(reference)
        unless resolved == record
          raise ArgumentError.new("nominal inventory entry differs from its canonical helper record")
        end
        if @entries.has_key?(reference)
          raise ArgumentError.new("nominal inventory contains a duplicate method reference")
        end
        @entries[reference] = entry
      end
    end

    def entry_for!(reference : NominalStaticMethodRef) : ProjectNominalStaticMethodEntry
      unless reference.class == NominalStaticMethodRef
        raise ArgumentError.new("nominal helper target requires an exact method ref")
      end
      index = @index || raise ArgumentError.new("nominal helper target has no canonical index")
      # Owner and slot validation must precede caller-carried ref hashing.
      record = index.resolve(reference)
      entry = @entries[reference]?
      unless entry && entry.not_nil!.method_record == record
        raise ArgumentError.new("nominal helper target is outside the canonical project inventory")
      end
      entry.not_nil!
    end

    def reachable_from!(
      roots : Array(NominalStaticMethodRef),
      budget : ScalarCompileBudget,
      span : SourceSpan,
    ) : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
      edges = @edges_by_method
      unless edges
        built = validate_all_method_bodies!(budget, span)
        reject_helper_cycles!(built, budget, span)
        @edges_by_method = built
        edges = built
      end
      transitive_reachable_methods(roots, edges.not_nil!, budget, span)
    end

    private def validate_all_method_bodies!(
      budget : ScalarCompileBudget,
      span : SourceSpan,
    ) : Hash(NominalStaticMethodRef, Array(ProjectNominalStaticMethodCallEdge))
      charge_count!(budget, span, @entries.size.to_i64)
      edges_by_method = {} of NominalStaticMethodRef => Array(ProjectNominalStaticMethodCallEdge)
      @entries.each do |reference, entry|
        entry_for!(reference)
        edges = validate_method_body_edges!(reference, entry, budget)
        budget.consume!(entry.method_record.definition_span)
        edges_by_method[reference] = edges
      end
      edges_by_method
    end

    private def validate_method_body_edges!(
      caller_ref : NominalStaticMethodRef,
      entry : ProjectNominalStaticMethodEntry,
      budget : ScalarCompileBudget,
    ) : Array(ProjectNominalStaticMethodCallEdge)
      origin = entry.origin
      record = entry.method_record
      unless origin.class == ProjectSourceOrigin && @source_origins.owns?(origin) &&
             record.class == NominalStaticMethodRecord && record.result_type == ScalarValueType::Int32 &&
             record.body.class == ScalarTree && record.body.revision.same?(origin.revision)
        raise ArgumentError.new("nominal method body is not owned by its indexed source")
      end

      definition = origin.tree.resolve(record.definition_ref)
      body_source = origin.tree.resolve(record.body_source_ref)
      definition_child_count = definition.child_count.to_i64
      charge_count!(budget, definition.span, definition_child_count)
      definition_children = definition.children
      unless definition.kind.method_def? && definition_children.size == 3 &&
             definition_children[0] == record.receiver_ref && definition_children[1] == record.signature_ref &&
             definition_children[2] == record.body_source_ref && body_source.kind.method_body?
        raise ArgumentError.new("nominal method body ref differs from its exact method definition")
      end

      charge_count!(budget, definition.span, 1_i64)
      source_pending = [record.body_source_ref]
      source_edges = {} of NodeRef => ProjectNominalStaticMethodCallEdge
      method_edges = [] of ProjectNominalStaticMethodCallEdge
      until source_pending.empty?
        source_ref = source_pending.pop
        source_ref.validate_for!(origin.tree.arena_id, origin.tree.node_count)
        source_node = origin.tree.resolve(source_ref)
        budget.consume!(source_node.span)
        child_count = source_node.child_count.to_i64
        # One defensive children snapshot plus one work-queue slot per child.
        charge_count!(budget, source_node.span, child_count * 2_i64)
        children = source_node.children
        if source_node.kind.call?
          form = source_node.call_form
          unless form && form.operator?
            unless form.try(&.receiver_parenthesized?) == true
              raise ArgumentError.new("nominal helper calls require a direct owner-qualified receiver")
            end
            owner_ref = children.first? || raise ArgumentError.new("nominal helper call has no source owner")
            name = source_node.name || raise ArgumentError.new("nominal helper call has no source name")
            name_span = source_node.name_span || raise ArgumentError.new("nominal helper call has no source name span")
            if children.skip(1).any? { |argument_ref| ExpressionGrammar.call_argument_wrapper_kind?(origin.tree.resolve(argument_ref).kind) }
              raise ArgumentError.new("nominal helper calls with splatted or out arguments are outside the scalar profile")
            end
            argument_count = children.size - 1
            charge_count!(budget, source_node.span, argument_count.to_i64)
            resolution = entry.method_index.resolve_source_call(
              origin.parsed,
              owner_ref,
              source_node.ref,
              name,
              argument_count.to_i32,
              source_node.span,
              name_span,
              budget,
            )
            unless resolution.success?
              raise ArgumentError.new(resolution.diagnostic.try(&.message) || "nominal helper call does not resolve in its source unit")
            end
            target_ref = resolution.reference || raise ArgumentError.new("resolved helper call has no canonical target")
            target_entry = entry_for!(target_ref)
            target_record = target_entry.method_record
            parameter_count = target_record.parameter_count.to_i64
            # Both getters return defensive arrays; charge before materializing.
            charge_count!(budget, source_node.span, parameter_count * 2_i64)
            parameter_types = resolution.parameter_types
            canonical_parameter_types = target_record.parameter_types
            unless target_record.definition_name == name &&
                   resolution.result_type == target_record.result_type &&
                   parameter_types == canonical_parameter_types &&
                   argument_count == target_record.parameter_count
              raise ArgumentError.new("nominal helper call differs from its reserved target signature")
            end
            edge = ProjectNominalStaticMethodCallEdge.new(
              caller_ref,
              target_ref,
              source_node.ref,
              source_node.span,
              source_node,
              resolution,
              target_entry,
            )
            if source_edges.has_key?(source_node.ref)
              raise ArgumentError.new("nominal helper source call is duplicated in its method body")
            end
            budget.consume!(source_node.span, 2)
            source_edges[source_node.ref] = edge
            method_edges << edge
          end
        end
        children.each { |child| source_pending << child }
      end

      body = record.body
      charge_count!(budget, body.resolve(body.root).span, body.root.index + 1_i64)
      scalar_calls = {} of NodeRef => ScalarNode
      body.nodes.each do |node|
        unless node.class == ScalarNode
          raise ArgumentError.new("nominal method body contains an inexact scalar node")
        end
        budget.consume!(node.span)
        next unless node.kind.function_call?

        target = node.call_target
        unless target && target.class == ScalarCallTarget && target.function_ref.nil?
          raise ArgumentError.new("nominal helper scalar call has an inexact or free-function target")
        end
        target_ref = target.not_nil!.nominal_static_method_ref
        raise ArgumentError.new("nominal helper scalar call has no method target") unless target_ref
        target_entry = entry_for!(target_ref.not_nil!)
        source_ref = node.function_syntax_ref || raise ArgumentError.new("nominal helper scalar call has no source ref")
        source_ref.validate_for!(origin.tree.arena_id, origin.tree.node_count)
        edge = source_edges[source_ref]?
        raise ArgumentError.new("nominal helper scalar call has no matching source call") unless edge
        resolution = edge.not_nil!.resolution
        result_type = resolution.result_type || raise ArgumentError.new("nominal helper resolution has no result type")
        name = edge.not_nil!.source_call.name || raise ArgumentError.new("nominal helper source call has no name")
        name_span = edge.not_nil!.source_call.name_span || raise ArgumentError.new("nominal helper source call has no name span")
        parameter_count = edge.not_nil!.target_entry.method_record.parameter_count.to_i64
        charge_count!(budget, node.span, parameter_count)
        parameter_types = resolution.parameter_types
        validate_scalar_call!(body, origin, node, edge.not_nil!.source_call, target_ref.not_nil!, result_type, name, name_span, parameter_types, budget)
        unless target_entry.same_binding?(edge.not_nil!.target_entry, budget)
          raise ArgumentError.new("nominal scalar call target differs from the source-resolved helper")
        end
        if scalar_calls.has_key?(source_ref)
          raise ArgumentError.new("multiple nominal scalar calls bind one helper source call")
        end
        budget.consume!(node.span)
        scalar_calls[source_ref] = node
      end

      unless scalar_calls.size == source_edges.size
        raise ArgumentError.new("nominal helper source and scalar call edges are not bijective")
      end
      method_edges
    end

    private def validate_scalar_call!(
      tree : ScalarTree,
      origin : ProjectSourceOrigin,
      scalar : ScalarNode,
      source_call : SyntaxNode,
      reference : NominalStaticMethodRef,
      result_type : ScalarValueType,
      name : String,
      name_span : SourceSpan,
      parameter_types : Array(ScalarValueType),
      budget : ScalarCompileBudget,
    ) : Nil
      unless scalar.class == ScalarNode
        raise ArgumentError.new("nominal helper call is not an exact scalar node")
      end
      parameter_count = parameter_types.size.to_i64
      child_snapshot_cost = source_call.child_count.to_i64 + scalar.child_count.to_i64
      charge_count!(budget, source_call.span, child_snapshot_cost)
      source_children = source_call.children
      scalar_children = scalar.children
      target = scalar.call_target
      unless scalar.kind.function_call? &&
             target && target.class == ScalarCallTarget && target.nominal_static_method_ref == reference &&
             target.function_ref.nil? && scalar.name == name &&
             scalar.call_result_type == result_type && tree.value_type(scalar.ref) == result_type &&
             scalar.function_syntax_ref == source_call.ref && scalar.function_name_span &&
             source_call.kind.call? && source_children.size == parameter_count + 1 &&
             scalar_children.size == parameter_count &&
             same_span?(scalar.span, source_call.span, origin.revision) &&
             same_span?(scalar.function_name_span.not_nil!, name_span, origin.revision)
        raise ArgumentError.new("scalar helper call differs from its source-resolved target")
      end
      scalar_children.each_with_index do |argument_ref, index|
        source_argument = origin.tree.resolve(source_children[index + 1])
        scalar_argument = tree.resolve(argument_ref)
        unless same_span?(scalar_argument.span, source_argument.span, origin.revision) &&
               tree.value_type(argument_ref) == parameter_types[index]
          raise ArgumentError.new("scalar helper argument differs from its exact source span or parameter type")
        end
      end
    end

    private def reject_helper_cycles!(
      edges_by_method : Hash(NominalStaticMethodRef, Array(ProjectNominalStaticMethodCallEdge)),
      budget : ScalarCompileBudget,
      span : SourceSpan,
    ) : Nil
      count = @entries.size.to_i64
      charge_count!(budget, span, count)
      indegrees = {} of NominalStaticMethodRef => Int32
      @entries.each_key do |reference|
        entry_for!(reference)
        indegrees[reference] = 0
      end
      edges_by_method.each do |caller_ref, edges|
        entry_for!(caller_ref)
        edges.each do |edge|
          target = entry_for!(edge.target_ref)
          unless target.method_record.reference == edge.target_ref
            raise ArgumentError.new("nominal helper graph contains a foreign target")
          end
          budget.consume!(edge.call_span)
          degree = indegrees[edge.target_ref]? || raise ArgumentError.new("nominal helper graph lost an indegree")
          indegrees[edge.target_ref] = degree + 1
        end
      end

      charge_count!(budget, span, count)
      ready = [] of NominalStaticMethodRef
      indegrees.each do |reference, degree|
        if degree == 0
          budget.consume!(span)
          ready << reference
        end
      end
      visited = 0_i64
      cursor = 0
      while cursor < ready.size
        reference = ready[cursor]
        cursor += 1
        visited += 1_i64
        edges = edges_by_method[reference]?
        next unless edges
        edges.not_nil!.each do |edge|
          budget.consume!(edge.call_span)
          degree = indegrees[edge.target_ref]? || raise ArgumentError.new("nominal helper graph lost an indegree")
          degree -= 1
          indegrees[edge.target_ref] = degree
          if degree == 0
            budget.consume!(edge.call_span)
            ready << edge.target_ref
          end
        end
      end
      return if visited == count

      residual = {} of NominalStaticMethodRef => Bool
      charge_count!(budget, span, count)
      indegrees.each do |reference, degree|
        residual[reference] = true if degree > 0
      end
      charge_count!(budget, span, count)
      colors = {} of NominalStaticMethodRef => UInt8
      charge_count!(budget, span, count)
      stack = [] of NominalStaticMethodRef
      charge_count!(budget, span, count)
      offsets = [] of Int32
      charge_count!(budget, span, count)
      @entries.each_key do |start|
        next unless residual.has_key?(start) && !colors.has_key?(start)
        entry_for!(start)
        budget.consume!(span, 2)
        colors[start] = 1_u8
        stack << start
        offsets << 0
        while !stack.empty?
          current = stack.last
          edges = edges_by_method[current]?
          offset = offsets.last
          if !edges || offset >= edges.not_nil!.size
            colors[current] = 2_u8
            stack.pop
            offsets.pop
            next
          end
          edge = edges.not_nil![offset]
          offsets[offsets.size - 1] = offset + 1
          budget.consume!(edge.call_span)
          target = edge.target_ref
          next unless residual.has_key?(target)
          entry_for!(target)
          color = colors[target]?
          if color == 1_u8
            raise ArgumentError.new("nominal helper call graph contains a cycle at source span #{edge.call_span.start_byte}..#{edge.call_span.end_byte}")
          elsif color.nil?
            budget.consume!(edge.call_span, 2)
            colors[target] = 1_u8
            stack << target
            offsets << 0
          end
        end
      end
      raise ArgumentError.new("nominal helper call graph has unresolved cyclic work")
    end

    private def transitive_reachable_methods(
      roots : Array(NominalStaticMethodRef),
      edges_by_method : Hash(NominalStaticMethodRef, Array(ProjectNominalStaticMethodCallEdge)),
      budget : ScalarCompileBudget,
      span : SourceSpan,
    ) : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
      charge_count!(budget, span, roots.size.to_i64)
      pending = [] of NominalStaticMethodRef
      reached = {} of NominalStaticMethodRef => ProjectNominalStaticMethodEntry
      roots.each do |reference|
        enqueue_reachable_method!(reference, reached, pending, budget, span)
      end
      cursor = 0
      while cursor < pending.size
        reference = pending[cursor]
        cursor += 1
        entry_for!(reference)
        edges = edges_by_method[reference]?
        next unless edges
        edges.not_nil!.each do |edge|
          enqueue_reachable_method!(edge.target_ref, reached, pending, budget, edge.call_span)
        end
      end
      reached
    end

    private def enqueue_reachable_method!(
      reference : NominalStaticMethodRef,
      reached : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry),
      pending : Array(NominalStaticMethodRef),
      budget : ScalarCompileBudget,
      span : SourceSpan,
    ) : Nil
      entry = entry_for!(reference)
      return if reached.has_key?(reference)
      budget.consume!(span, 2)
      reached[reference] = entry
      pending << reference
    end

    private def same_span?(left : SourceSpan, right : SourceSpan, revision : SourceRevision) : Bool
      left.validate_for!(revision)
      right.validate_for!(revision)
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    rescue ArgumentError
      false
    end

    private def charge_count!(budget : ScalarCompileBudget, span : SourceSpan, count : Int64) : Nil
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if count > ScalarCompileBudget::MAX_ITEMS
      budget.consume!(span, count.to_i32)
    end
  end
end
