require "set"
require "./project_scalar_program"
require "./project_nominal_static_method_call_resolver"

module AdamasV2
  # Independently checks the root's nominal-method call lane. FunctionRef
  # closure remains the responsibility of ProjectScalarProgramValidator.
  class ProjectNominalStaticMethodProgramValidator
    # Shared by direct nominal validation and the emission-plan ingress before
    # the older scalar validator can dispatch through caller-supplied refs.
    # This deliberately covers only the root main tree, not function bodies.
    def self.preflight_main_references!(
      root_origin : ProjectSourceOrigin,
      main : ScalarTree,
      budget : ScalarCompileBudget,
    ) : Nil
      unless root_origin.class == ProjectSourceOrigin && main.class == ScalarTree &&
             budget.class == ScalarCompileBudget
        raise ArgumentError.new("main ref preflight requires exact project inputs")
      end

      root_ref = main.root
      unless root_ref.class == NodeRef
        raise ArgumentError.new("project main root must be an exact node reference")
      end

      main_arena = main.arena_id
      syntax_tree = root_origin.tree
      unless main_arena.class == ArenaId && syntax_tree.class == SyntaxTree &&
             syntax_tree.arena_id.class == ArenaId
        raise ArgumentError.new("project main and source require exact arena owners")
      end

      root_owner = root_ref.owner
      unless root_owner.class == ArenaId
        raise ArgumentError.new("project main root has an inexact arena owner")
      end

      root_span = syntax_tree.resolve(syntax_tree.root).span
      root_index = root_ref.index
      if root_index < 0_i64 || root_index >= ScalarCompileBudget::MAX_ITEMS.to_i64
        raise ScalarBudgetExceeded.new(root_span)
      end
      # ScalarTree's validated construction contract requires the root to be
      # the final arena node. Bound the copied node list before scanning refs.
      charge_count!(budget, root_span, root_index + 1_i64)
      nodes = main.nodes
      unless nodes.size.to_i64 == root_index + 1_i64
        raise ArgumentError.new("project main root must be its final scalar node")
      end

      node_refs = [] of NodeRef
      child_refs = [] of Tuple(NodeRef, Int64)
      syntax_refs = [] of NodeRef
      nodes.each_with_index do |node, slot|
        unless node.class == ScalarNode
          raise ArgumentError.new("project main contains an inexact scalar node")
        end

        node_ref = node.ref
        unless node_ref.class == NodeRef
          raise ArgumentError.new("project main contains an inexact node slot ref")
        end
        node_refs << node_ref

        node.children.each do |child_ref|
          unless child_ref.class == NodeRef
            raise ArgumentError.new("project main contains an inexact child ref")
          end
          budget.consume!(node.span)
          child_refs << {child_ref, slot.to_i64}
        end

        if syntax_ref = node.function_syntax_ref
          unless syntax_ref.class == NodeRef
            raise ArgumentError.new("project main contains an inexact source syntax ref")
          end
          budget.consume!(node.span)
          syntax_refs << syntax_ref
        end
      end

      # All nested references are exact before reading their owners or calling
      # validate_for!, index, equality, or hashing on them.
      node_refs.each do |ref|
        owner = ref.owner
        unless owner.class == ArenaId
          raise ArgumentError.new("project main node ref has an inexact arena owner")
        end
      end
      child_refs.each do |item|
        ref = item[0]
        owner = ref.owner
        unless owner.class == ArenaId
          raise ArgumentError.new("project main child ref has an inexact arena owner")
        end
      end
      syntax_refs.each do |ref|
        owner = ref.owner
        unless owner.class == ArenaId
          raise ArgumentError.new("project main syntax ref has an inexact arena owner")
        end
      end

      root_ref.validate_for!(main_arena, nodes.size.to_i64)
      node_refs.each_with_index do |ref, slot|
        ref.validate_for!(main_arena, nodes.size.to_i64)
        unless ref.index == slot.to_i64
          raise ArgumentError.new("project main node refs must match their arena slots")
        end
      end
      child_refs.each do |item|
        item[0].validate_for!(main_arena, item[1])
      end
      syntax_refs.each do |ref|
        ref.validate_for!(syntax_tree.arena_id, syntax_tree.node_count)
      end
    end

    def self.validate!(
      source_origins : ProjectSourceOrigins,
      functions : ProjectFunctionInventory,
      methods : ProjectNominalStaticMethodInventory,
      root_origin : ProjectSourceOrigin,
      main : ScalarTree,
      supplied : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry),
      budget : ScalarCompileBudget,
    ) : Nil
      unless source_origins.class == ProjectSourceOrigins &&
             functions.class == ProjectFunctionInventory &&
             methods.class == ProjectNominalStaticMethodInventory &&
             root_origin.class == ProjectSourceOrigin &&
             main.class == ScalarTree &&
             budget.class == ScalarCompileBudget
        raise ArgumentError.new("nominal program validation requires exact sealed inputs")
      end

      # The caller's map is untrusted. This helper checks its exact class
      # before iteration, then authenticates every entry and key before
      # inserting either into a fresh standard Hash.
      unless supplied.class == Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
        raise ArgumentError.new("reachable nominal methods require an exact Hash")
      end
      reachable = ProjectScalarProgram.copy_reachable_nominal_methods(source_origins, methods, supplied, budget)

      unless functions.source_origins.same?(source_origins) && methods.source_origins.same?(source_origins) &&
             root_origin.same?(source_origins.root_origin) && source_origins.owns?(root_origin) &&
             main.revision.same?(root_origin.revision)
        raise ArgumentError.new("nominal program inputs belong to another sealed source graph")
      end

      preflight_main_references!(root_origin, main, budget)
      ProjectScalarProgramValidator.validate_source_graph!(source_origins, budget)
      root_span = root_origin.tree.resolve(root_origin.tree.root).span
      validate_main_sequence!(root_origin, main, budget)

      resolver = ProjectNominalStaticMethodCallResolver.new(source_origins, methods, root_origin)
      expected_calls = [] of NodeRef
      root_main_refs(root_origin).each do |ref|
        collect_receiver_calls!(root_origin, ref, expected_calls, budget)
      end

      scalar_method_calls = {} of NodeRef => ScalarNode
      charge_count!(budget, root_span, main.root.index + 1_i64)
      main.nodes.each do |node|
        unless node.class == ScalarNode
          raise ArgumentError.new("project main contains an inexact scalar node")
        end
        next unless node.kind.function_call?

        target = node.call_target
        next unless target
        unless target.class == ScalarCallTarget
          raise ArgumentError.new("project main contains an inexact scalar call target")
        end
        reference = target.nominal_static_method_ref
        next unless reference

        # Authenticate the method owner/slot before any method-ref Hash use.
        canonical = methods.resolve_method!(reference, budget)
        unless reference.class == NominalStaticMethodRef && canonical.method_record.reference == reference
          raise ArgumentError.new("project main method target is not owned by this inventory")
        end

        syntax_ref = node.function_syntax_ref || raise ArgumentError.new("nominal method call has no source syntax ref")
        syntax_ref.validate_for!(root_origin.tree.arena_id, root_origin.tree.node_count)
        if scalar_method_calls.has_key?(syntax_ref)
          raise ArgumentError.new("project main contains duplicate scalar bindings for one method call")
        end
        scalar_method_calls[syntax_ref] = node
      end

      reached = {} of NominalStaticMethodRef => ProjectNominalStaticMethodEntry
      expected_calls.each do |call_ref|
        source_call = root_origin.tree.resolve(call_ref)
        budget.consume!(source_call.span)
        name = source_call.name || raise ArgumentError.new("root method call has no source name")
        name_span = source_call.name_span || raise ArgumentError.new("root method call has no source name span")
        owner_ref = source_call.children.first? || raise ArgumentError.new("root method call has no receiver path")
        resolution = resolver.resolve_source_call(
          root_origin.tree,
          owner_ref,
          call_ref,
          name,
          (source_call.children.size - 1).to_i32,
          source_call.span,
          name_span,
          budget,
        )
        unless resolution.success?
          raise ArgumentError.new(resolution.diagnostic.try(&.message) || "root method call could not be source-resolved")
        end

        reference = resolution.reference || raise ArgumentError.new("resolved root method call has no method reference")
        result_type = resolution.result_type || raise ArgumentError.new("resolved root method call has no result type")
        entry = methods.resolve_method!(reference, budget)
        record = entry.method_record
        unless record.class == NominalStaticMethodRecord && record.reference == reference &&
               record.result_type == result_type && record.body.result_type == result_type
          raise ArgumentError.new("root method call differs from its indexed source result")
        end
        charge_count!(budget, source_call.span, record.parameter_count.to_i64)
        parameter_types = resolution.parameter_types

        scalar = scalar_method_calls[call_ref]?
        raise ArgumentError.new("root source method call is missing from the scalar main tree") unless scalar
        validate_scalar_call!(
          main,
          root_origin,
          scalar.not_nil!,
          source_call,
          reference,
          result_type,
          name,
          name_span,
          parameter_types,
        )

        supplied_entry = reachable[record.reference]?
        unless supplied_entry && supplied_entry.same_binding?(entry, budget)
          raise ArgumentError.new("reachable method map differs from the source-resolved root call")
        end

        unless reached.has_key?(record.reference)
          reached[record.reference] = entry
          validate_method_body!(source_origins, methods, entry, budget)
        end
      end

      unless scalar_method_calls.size == expected_calls.size
        raise ArgumentError.new("scalar method-call nodes differ from root source receiver calls")
      end
      unless reachable.size == reached.size
        raise ArgumentError.new("reachable method map contains missing or unreachable entries")
      end

      reachable.each do |reference, entry|
        unless reference.class == NominalStaticMethodRef && entry.class == ProjectNominalStaticMethodEntry
          raise ArgumentError.new("reachable method map contains an inexact entry")
        end
        canonical = methods.resolve_method!(reference, budget)
        expected = reached[canonical.method_record.reference]?
        unless expected && entry.same_binding?(canonical, budget) && entry.same_binding?(expected.not_nil!, budget)
          raise ArgumentError.new("reachable method map contains a copied or unreachable entry")
        end
      end
    end

    private def self.validate_main_sequence!(
      origin : ProjectSourceOrigin,
      main : ScalarTree,
      budget : ScalarCompileBudget,
    ) : Nil
      root_refs = root_main_refs(origin)
      source_root = origin.tree.resolve(origin.tree.root)
      root_span = source_root.span
      charge_count!(budget, root_span, main.root.index + 1_i64)
      sequence = main.resolve(main.root)
      unless sequence.class == ScalarNode && sequence.kind.sequence?
        raise ArgumentError.new("project main scalar root must be an exact Sequence")
      end

      scalar_children = sequence.children
      unless scalar_children.size == root_refs.size
        raise ArgumentError.new("project main statement count differs from its root source")
      end
      expected_span = if root_refs.empty?
                        SourceSpan.new(origin.revision, 0_i64, 0_i64)
                      else
                        SourceSpan.new(
                          origin.revision,
                          origin.tree.resolve(root_refs.first).span.start_byte,
                          origin.tree.resolve(root_refs.last).span.end_byte,
                        )
                      end
      unless same_span?(sequence.span, expected_span, origin.revision)
        raise ArgumentError.new("project main sequence span differs from its exact root source")
      end

      scalar_children.each_with_index do |child_ref, index|
        budget.consume!(sequence.span)
        source = origin.tree.resolve(root_refs[index])
        scalar = main.resolve(child_ref)
        unless scalar.class == ScalarNode && same_span?(source.span, scalar.span, origin.revision)
          raise ArgumentError.new("project main statement differs from its exact root source span")
        end
      end
    end

    private def self.validate_scalar_call!(
      main : ScalarTree,
      origin : ProjectSourceOrigin,
      scalar : ScalarNode,
      source_call : SyntaxNode,
      reference : NominalStaticMethodRef,
      result_type : ScalarValueType,
      name : String,
      name_span : SourceSpan,
      parameter_types : Array(ScalarValueType),
    ) : Nil
      target = scalar.call_target
      unless scalar.class == ScalarNode && scalar.kind.function_call? &&
             target && target.class == ScalarCallTarget && target.nominal_static_method_ref == reference &&
             target.function_ref.nil? && scalar.name == name &&
             scalar.call_result_type == result_type && main.value_type(scalar.ref) == result_type &&
             scalar.function_syntax_ref == source_call.ref && scalar.function_name_span &&
             source_call.kind.call? && source_call.children.size == parameter_types.size + 1 &&
             scalar.children.size == parameter_types.size &&
             same_span?(scalar.span, source_call.span, origin.revision) &&
             same_span?(scalar.function_name_span.not_nil!, name_span, origin.revision)
        raise ArgumentError.new("scalar method call differs from its source-resolved target")
      end
      scalar.children.each_with_index do |argument_ref, index|
        source_argument = origin.tree.resolve(source_call.children[index + 1])
        scalar_argument = main.resolve(argument_ref)
        unless same_span?(scalar_argument.span, source_argument.span, origin.revision) &&
               main.value_type(argument_ref) == parameter_types[index]
          raise ArgumentError.new("scalar method argument differs from its exact source span or parameter type")
        end
      end
    end

    private def self.validate_method_body!(
      source_origins : ProjectSourceOrigins,
      methods : ProjectNominalStaticMethodInventory,
      entry : ProjectNominalStaticMethodEntry,
      budget : ScalarCompileBudget,
    ) : Nil
      methods.authenticate_entry!(entry, budget)
      origin = entry.origin
      record = entry.method_record
      unless origin.class == ProjectSourceOrigin && source_origins.owns?(origin) &&
             record.class == NominalStaticMethodRecord && record.result_type == ScalarValueType::Int32 &&
             record.body.class == ScalarTree && record.body.revision.same?(origin.revision)
        raise ArgumentError.new("nominal method body is not owned by its indexed source")
      end

      definition = origin.tree.resolve(record.definition_ref)
      body_source = origin.tree.resolve(record.body_source_ref)
      unless definition.kind.method_def? && definition.children.size == 3 &&
             definition.children[0] == record.receiver_ref && definition.children[1] == record.signature_ref &&
             definition.children[2] == record.body_source_ref && body_source.kind.method_body?
        raise ArgumentError.new("nominal method body ref differs from its exact method definition")
      end

      source_pending = [record.body_source_ref]
      until source_pending.empty?
        source_ref = source_pending.pop
        source_node = origin.tree.resolve(source_ref)
        budget.consume!(source_node.span)
        if source_node.kind.call?
          form = source_node.call_form
          unless form && form.operator?
            raise ArgumentError.new("nominal method body cannot contain project or transitive calls")
          end
        end
        source_node.children.each { |child| source_pending << child }
      end

      body = record.body
      charge_count!(budget, body.resolve(body.root).span, body.root.index + 1_i64)
      body.nodes.each do |node|
        unless node.class == ScalarNode
          raise ArgumentError.new("nominal method body contains an inexact scalar node")
        end
        budget.consume!(node.span)
        if node.kind.function_call?
          raise ArgumentError.new("nominal method body cannot contain project or transitive calls")
        end
      end
    end

    private def self.collect_receiver_calls!(
      origin : ProjectSourceOrigin,
      ref : NodeRef,
      calls : Array(NodeRef),
      budget : ScalarCompileBudget,
    ) : Nil
      node = origin.tree.resolve(ref)
      budget.consume!(node.span)
      if node.kind.call? && node.call_form.try(&.receiver_parenthesized?) == true
        calls << ref
      end
      return if node.kind.function_def? || node.kind.class_def? || node.kind.require?
      node.children.each { |child| collect_receiver_calls!(origin, child, calls, budget) }
    end

    private def self.root_main_refs(origin : ProjectSourceOrigin) : Array(NodeRef)
      root = origin.tree.resolve(origin.tree.root)
      top_level = root.kind.nop? ? [] of NodeRef : root.kind.expressions? ? root.children : [origin.tree.root]
      top_level.reject do |ref|
        node = origin.tree.resolve(ref)
        node.kind.function_def? || node.kind.require?
      end
    end

    private def self.same_span?(left : SourceSpan, right : SourceSpan, revision : SourceRevision) : Bool
      left.validate_for!(revision)
      right.validate_for!(revision)
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    rescue ArgumentError
      false
    end

    private def self.charge_count!(budget : ScalarCompileBudget, span : SourceSpan, count : Int64) : Nil
      return if count <= 0
      raise ScalarBudgetExceeded.new(span) if count > ScalarCompileBudget::MAX_ITEMS
      budget.consume!(span, count.to_i32)
    end
  end
end
