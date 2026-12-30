require "set"
require "./project_call_resolver"
require "./project_scalar_effect_check"
require "./project_scalar_export"
require "./project_nominal_static_method_inventory"
require "./scalar_lowering"

module AdamasV2
  # One reached declaration and its separately lowered body arena.
  class ProjectScalarFunctionBody
    getter candidate : ProjectFunctionCandidate
    getter origin : ProjectSourceOrigin
    getter source_body_ref : ProjectSourceRef
    getter tree : ScalarTree

    @parameters : Array(ScalarParameter)

    private def initialize(
      @candidate : ProjectFunctionCandidate,
      @origin : ProjectSourceOrigin,
      @source_body_ref : ProjectSourceRef,
      @tree : ScalarTree,
      parameters : Array(ScalarParameter),
    )
      @parameters = parameters.dup
    end

    def self.issue(
      candidate : ProjectFunctionCandidate,
      origin : ProjectSourceOrigin,
      source_body_ref : ProjectSourceRef,
      tree : ScalarTree,
      parameters : Array(ScalarParameter),
    ) : ProjectScalarFunctionBody
      new(candidate, origin, source_body_ref, tree, parameters)
    end

    def parameters : Array(ScalarParameter)
      @parameters.dup
    end

    def parameter_count : Int32
      @parameters.size
    end
  end

  # Immutable lower-only project result. The source-only class entry in
  # project_scalar_lowering.cr is the sole issuance path; callers cannot
  # publish caller-built ScalarTrees.
  class ProjectScalarProgram
    getter source_origins : ProjectSourceOrigins
    getter inventory : ProjectFunctionInventory
    getter root_origin : ProjectSourceOrigin
    getter main : ScalarTree
    getter export : ProjectScalarExport?

    @root_statement_refs : Array(ProjectSourceRef)
    @reachable_bodies : Hash(FunctionRef, ProjectScalarFunctionBody)
    @nominal_method_inventory : ProjectNominalStaticMethodInventory?
    @reachable_nominal_methods : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)

    private def initialize(
      @source_origins : ProjectSourceOrigins,
      @inventory : ProjectFunctionInventory,
      @root_origin : ProjectSourceOrigin,
      @main : ScalarTree,
      root_statement_refs : Array(ProjectSourceRef),
      reachable_bodies : Hash(FunctionRef, ProjectScalarFunctionBody),
      nominal_method_inventory : ProjectNominalStaticMethodInventory? = nil,
      reachable_nominal_methods : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry) = {} of NominalStaticMethodRef => ProjectNominalStaticMethodEntry,
      budget : ScalarCompileBudget? = nil,
      @export : ProjectScalarExport? = nil,
    )
      @root_statement_refs = root_statement_refs.dup
      @reachable_bodies = reachable_bodies.dup
      @nominal_method_inventory = nominal_method_inventory
      @reachable_nominal_methods = ProjectScalarProgram.copy_reachable_nominal_methods(
        @source_origins,
        @nominal_method_inventory,
        reachable_nominal_methods,
        budget,
      )
    end

    def root_statement_refs : Array(ProjectSourceRef)
      @root_statement_refs.dup
    end

    def reachable_bodies : Hash(FunctionRef, ProjectScalarFunctionBody)
      @reachable_bodies.dup
    end

    def nominal_method_inventory? : ProjectNominalStaticMethodInventory?
      @nominal_method_inventory
    end

    def nominal_method_inventory : ProjectNominalStaticMethodInventory
      @nominal_method_inventory || raise ArgumentError.new("project program has no nominal static-method inventory")
    end

    # A checked defensive copy keeps the method lane distinct from FunctionRef
    # and rejects hostile map/ref subclasses before dispatch or rehashing.
    def reachable_nominal_methods(
      budget : ScalarCompileBudget? = nil,
    ) : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
      ProjectScalarProgram.copy_reachable_nominal_methods(
        @source_origins,
        @nominal_method_inventory,
        @reachable_nominal_methods,
        budget,
      )
    end

    def self.copy_reachable_nominal_methods(
      source_origins : ProjectSourceOrigins,
      methods : ProjectNominalStaticMethodInventory?,
      supplied : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry),
      budget : ScalarCompileBudget? = nil,
    ) : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
      # Do not invoke size, each, dup, or a key method until exact concrete map
      # identity has been established.
      unless source_origins.class == ProjectSourceOrigins &&
             supplied.class == Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
        raise ArgumentError.new("reachable nominal methods require an exact source seal and Hash")
      end
      if methods
        unless methods.class == ProjectNominalStaticMethodInventory && methods.source_origins.same?(source_origins)
          raise ArgumentError.new("nominal method inventory belongs to another project source seal")
        end
      end

      copy = {} of NominalStaticMethodRef => ProjectNominalStaticMethodEntry
      supplied.each do |reference, entry|
        unless reference.class == NominalStaticMethodRef && entry.class == ProjectNominalStaticMethodEntry
          raise ArgumentError.new("reachable nominal-method map contains a foreign reference or entry")
        end
        inventory = methods || raise ArgumentError.new("reachable nominal methods require their inventory")
        inventory.authenticate_entry!(entry, budget)
        unless entry.method_record.reference == reference
          raise ArgumentError.new("reachable nominal-method key differs from its issued entry")
        end
        copy[reference] = entry
      end
      copy
    end

    # References retain their complete inventory slots; unreachable entries
    # have no body record and are never renumbered into this sparse map.
    def resolve(reference : FunctionRef) : ProjectScalarFunctionBody
      candidate = @inventory.resolve(reference)
      body = @reachable_bodies[reference]?
      raise ArgumentError.new("function has no lowered body in this project program") unless body
      unless body.not_nil!.candidate.reference == candidate.reference && body.not_nil!.candidate.same?(candidate)
        raise ArgumentError.new("project body does not match its inventory reference")
      end
      body.not_nil!
    end
  end

  # Kept separate from the data container so cross-unit validation does not
  # turn ProjectScalarProgram into an inventory/lowering god class.
  class ProjectScalarProgramValidator
    private class ExportIntrinsicSources
      getter kind : ScalarExportKind
      getter domain : DeclaredFailureDomain?
      getter nodes = {} of Tuple(Int64, Int64) => Tuple(ScalarNodeKind, SyntaxNode)

      getter match_context : ScalarMatchContext?
      getter stack_object_profile : ScalarStackObjectProfile?
      @stack_locals = {} of String => ScalarStackObjectProfile::Shape

      def bind_stack_local!(target : SyntaxNode, shape : ScalarStackObjectProfile::Shape) : Nil
        unless target.kind.var? && (name = target.name) && !@stack_locals.has_key?(name)
          raise ArgumentError.new("stack object must bind a fresh local")
        end
        @stack_locals[name] = shape
      end

      def stack_getter?(node : SyntaxNode) : Bool
        return false unless receiver = @stack_object_profile.try(&.getter_receiver(node))
        !@stack_locals[receiver]?.try(&.getter_field(node.name.not_nil!)).nil?
      end

      def initialize(@kind : ScalarExportKind, @domain : DeclaredFailureDomain? = nil, @match_context : ScalarMatchContext? = nil, @stack_object_profile : ScalarStackObjectProfile? = nil)
      end

      def add!(kind : ScalarNodeKind, node : SyntaxNode) : Nil
        key = {node.span.start_byte, node.span.end_byte}
        raise ArgumentError.new("export intrinsic source span must be unique") if @nodes.has_key?(key)
        @nodes[key] = {kind, node}
      end
    end

    def self.validate_source_graph!(
      origins : ProjectSourceOrigins,
      budget : ScalarCompileBudget,
    ) : Nil
      root = origins.root_origin
      root_span = root.tree.resolve(root.tree.root).span
      charge_count!(budget, root_span, origins.origin_count.to_i64)
      charge_count!(budget, root_span, origins.require_edge_count.to_i64)

      parsed = origins.parsed_snapshot
      raise ArgumentError.new("project source seal lost its parsed snapshot") unless parsed.class == ParsedSourceSnapshot
      sources = parsed.sources
      raise ArgumentError.new("project source seal root differs from its captured snapshot") unless origins.root_unit_key == sources.root
      charge_count!(budget, root_span, sources.unit_count.to_i64)
      units = sources.units
      charge_count!(budget, root_span, parsed.parse_count.to_i64)
      parses = parsed.parses
      charge_count!(budget, root_span, origins.origin_count.to_i64)
      sealed_origins = origins.origins
      raise ArgumentError.new("project origins differ from the captured unit set") unless sealed_origins.size == units.size && parses.size == units.size

      charge_count!(budget, root_span, sources.unit_count.to_i64)
      expected_origins = units.values
      expected_origins.sort_by!(&.discovery_ordinal)
      expected_origins.each_with_index do |captured, index|
        origin = sealed_origins[index]
        parse = parses[captured.key]?
        unless parse && origin.unit_key == captured.key && origin.captured.same?(captured) &&
               origin.parsed.same?(parse) && parse.class == ParseResult && parse.status.complete? &&
               parse.revision.same?(captured.revision) && parse.tree.try(&.same?(origin.tree)) == true &&
               origin.tree.revision.same?(captured.revision)
          raise ArgumentError.new("project origin differs from its exact captured parse and tree")
        end
      end

      charge_count!(budget, root_span, sources.require_edge_count.to_i64)
      captured_edges = sources.local_requires
      charge_count!(budget, root_span, origins.require_edge_count.to_i64)
      edges = origins.require_edges
      raise ArgumentError.new("project source seal edge list differs from the captured graph") unless edges.size == captured_edges.size
      edges.each_with_index do |edge, index|
        unless edge.class == LocalRequireEdge && captured_edges[index]?.try(&.same?(edge)) == true && edge.ordinal == index.to_u64
          raise ArgumentError.new("project source seal changed the validated global edge order")
        end
      end

      sealed_origins.each do |origin|
        charge_count!(budget, origin.tree.resolve(origin.tree.root).span, origin.tree.node_count)
        top_refs = top_level_refs(origin)
        top_level = top_refs.to_set
        charge_count!(budget, origin.tree.resolve(origin.tree.root).span, origin.tree.node_count)
        requires = origin.tree.nodes.select(&.kind.require?).sort_by do |node|
          {node.span.start_byte, node.span.end_byte}
        end
        charge_count!(budget, origin.tree.resolve(origin.tree.root).span, origins.require_edge_count_for(origin).to_i64)
        consumer_edges = origins.require_edges_for(origin)
        unless requires.size == consumer_edges.size
          raise ArgumentError.new("authored Require count differs from its sealed consumer edge subsequence")
        end
        requires.each_with_index do |node, index|
          edge = consumer_edges[index]
          global = edges[edge.ordinal.to_i]?
          node.span.validate_for!(origin.revision)
          edge.source_range.validate_for!(origin.revision)
          unless top_level.includes?(node.ref) && edge.class == LocalRequireEdge && global.try(&.same?(edge)) == true &&
                 edge.consumer == origin.unit_key && edge.consumer_revision.same?(origin.revision) &&
                 edge.resolution.resolved? && edge.target && units.has_key?(edge.target.not_nil!) &&
                 node.value == edge.literal && node.span.start_byte == edge.source_range.start_byte &&
                 node.span.end_byte == edge.source_range.end_byte
            raise ArgumentError.new("authored Require does not match its exact sealed edge and source owner")
          end
        end
      end
    end

    def self.validate!(
      source_origins : ProjectSourceOrigins,
      inventory : ProjectFunctionInventory,
      root_origin : ProjectSourceOrigin,
      main : ScalarTree,
      root_statement_refs : Array(ProjectSourceRef),
      reachable_bodies : Hash(FunctionRef, ProjectScalarFunctionBody),
      budget : ScalarCompileBudget,
      nominal_method_inventory : ProjectNominalStaticMethodInventory? = nil,
      export : ProjectScalarExport? = nil,
    ) : ScalarPendingPlan?
      raise ArgumentError.new("project program inventory belongs to another source seal") unless inventory.source_origins.same?(source_origins)
      raise ArgumentError.new("project program root must be the exact sealed snapshot root") unless root_origin.same?(source_origins.root_origin)
      raise ArgumentError.new("project program root is not owned by its seal") unless source_origins.owns?(root_origin)
      raise ArgumentError.new("project main tree has the wrong revision") unless main.revision.same?(root_origin.revision)
      raise ArgumentError.new("project main cannot own an export scope") unless main.export_kind.scalar?
      raise ArgumentError.new("project main cannot carry a typed failure channel") if main.failure_type
      raise ArgumentError.new("project main cannot own a private scalar union scope") if main.allows_local_union?
      if methods = nominal_method_inventory
        unless methods.class == ProjectNominalStaticMethodInventory && methods.source_origins.same?(source_origins)
          raise ArgumentError.new("project nominal method inventory belongs to another source seal")
        end
      end

      validate_source_graph!(source_origins, budget)
      validate_unit_admission!(source_origins, inventory, root_origin, main, budget, nominal_method_inventory)
      expected_export = ProjectScalarExport.capture(source_origins, inventory, budget)
      same_export = if export
                      export.class == ProjectScalarExport && expected_export.try(&.same_declaration?(export))
                    else
                      expected_export.nil?
                    end
      unless same_export
        raise ArgumentError.new("project scalar export differs from the authenticated root declaration")
      end
      export_kind = expected_export.try(&.kind) || ScalarExportKind::Scalar
      validate_inventory!(source_origins, inventory, budget, export_kind)

      stack_profile = ScalarStackObjectProfile.build(source_origins) if inventory.no_alloc_count > 0
      root_nodes = top_level_refs(root_origin)
      expected_roots = root_nodes.reject do |ref|
        node = root_origin.tree.resolve(ref)
        ProjectFunctionInventory.candidate_definition?(source_origins, root_origin, node) || inventory.failure_declaration?(root_origin, node) || node.kind.require? || stack_profile.try(&.owns?(ref))
      end
      unless same_source_ref_sequence?(source_origins, root_statement_refs, root_origin, expected_roots)
        raise ArgumentError.new("project main statement refs differ from the authenticated root source")
      end
      validate_sequence_tree!(source_origins, main, root_origin, expected_roots, budget)

      validate_body_closure!(source_origins, inventory, reachable_bodies, budget, main, expected_export, nominal_method_inventory)
    end

    # Authored contracts and fallible definitions are roots even without a scalar main.
    # Independently rediscover their edges and require the exact body set.
    def self.validate_body_closure!(
      source_origins : ProjectSourceOrigins,
      inventory : ProjectFunctionInventory,
      reachable_bodies : Hash(FunctionRef, ProjectScalarFunctionBody),
      budget : ScalarCompileBudget,
      main : ScalarTree? = nil,
      expected_export : ProjectScalarExport? = nil,
      nominal_method_inventory : ProjectNominalStaticMethodInventory? = nil,
    ) : ScalarPendingPlan?
      root_origin = source_origins.root_origin
      stack_profile = ScalarStackObjectProfile.build(source_origins) if inventory.no_alloc_count > 0
      scalar_arenas = Set(ArenaId).new
      scalar_arenas << main.arena_id if main
      pending = [] of FunctionRef
      pending << expected_export.reference if expected_export
      inventory.candidates.each do |candidate|
        pending << candidate.reference if source_origins.adamas_modules? || candidate.fallible? || candidate.no_alloc? || candidate.no_raise? || ScalarContractSyntax.requires_validation?(candidate)
      end
      enqueue_calls(source_origins, inventory, root_origin, main, pending, budget, nominal_method_inventory) if main

      checked_bodies = Set(FunctionRef).new
      index = 0
      while index < pending.size
        reference = pending[index]
        index += 1
        next unless checked_bodies.add?(reference)
        candidate = inventory.resolve(reference)
        body = reachable_bodies[reference]? || raise ArgumentError.new("reachable function has no published body record")
        validate_body!(source_origins, inventory, candidate, body, budget, expected_export, stack_profile)
        if expected_export && expected_export.reference == reference && expected_export.abi.status_map
          roots = body.tree.resolve(body.tree.root).children
          unless roots.size == 1 && body.tree.resolve(roots.first).handler.try(&.status_export?)
            raise ArgumentError.new("a mapped export requires its exact root failure handler")
          end
        end
        unless scalar_arenas.add?(body.tree.arena_id)
          raise ArgumentError.new("project scalar trees must use distinct arenas")
        end
        enqueue_calls(source_origins, inventory, body.origin, body.tree, pending, budget, nominal_method_inventory,
          candidate.failure_domain, expected_export, reference)
      end

      ScalarOwnedPlan.validate_program!(reachable_bodies, main, budget)
      continuation = ScalarDescriptorPlan.validate_program!(reachable_bodies, expected_export, budget)

      # Recheck the exact, source-authenticated bodies at publication and
      # emission. No cached verdict or caller-supplied call list is trusted.
      if inventory.no_alloc_count > 0
        allowed_stack_bodies = Set(FunctionRef).new
        refusal = ProjectScalarEffectCheck.new(inventory, budget, ScalarEffect::NoAlloc).check do |candidate|
          allowed_stack_bodies << candidate.reference
          reachable_bodies[candidate.reference].tree
        end
        raise ArgumentError.new(refusal.message) if refusal
        if stack_profile
          reachable_bodies.each do |reference, body|
            next if allowed_stack_bodies.includes?(reference)
            if body.tree.nodes.any? { |node| node.kind.stack_object_init? || node.kind.stack_object_read? }
              raise ArgumentError.new("stack object requires a no alloc contract or checked helper")
            end
          end
        end
      end

      if inventory.no_raise_count > 0
        refusal = ProjectScalarEffectCheck.new(inventory, budget, ScalarEffect::NoRaise).check do |candidate|
          reachable_bodies[candidate.reference].tree
        end
        raise ArgumentError.new(refusal.message) if refusal
      end

      charge_count!(budget, root_origin.tree.resolve(root_origin.tree.root).span, reachable_bodies.size.to_i64)
      unless reachable_bodies.size == checked_bodies.size && reachable_bodies.keys.all?(&.in?(checked_bodies))
        raise ArgumentError.new("published body map differs from the validated function closure")
      end
      reachable_bodies.each do |reference, body|
        reference.validate_for!(inventory.owner, inventory.candidate_count.to_i64)
        unless body.candidate.reference == reference && body.origin.same?(body.candidate.origin) &&
               source_origins.owns?(body.origin)
          raise ArgumentError.new("published function body source does not match its inventory declaration")
        end
      end
      continuation
    end

    private def self.validate_inventory!(
      origins : ProjectSourceOrigins,
      inventory : ProjectFunctionInventory,
      budget : ScalarCompileBudget,
      export_kind : ScalarExportKind,
    ) : Nil
      charge_count!(budget, origins.root_origin.tree.resolve(origins.root_origin.tree.root).span, inventory.candidate_count.to_i64)
      raise ArgumentError.new("project function names must be unique in each visible scope") if inventory.name_conflict
      inventory.candidates.each do |candidate|
        budget.consume!(candidate.definition_span)
        raise ArgumentError.new("project program cannot publish an unsupported signature") unless candidate.supported?
        if message = candidate.export_scope_error(export_kind)
          raise ArgumentError.new(message)
        end
        resolved = origins.resolve(candidate.definition_ref)
        unless resolved.origin.same?(candidate.origin) && ProjectFunctionInventory.candidate_definition?(origins, candidate.origin, resolved.node) &&
               resolved.node.name == candidate.name && same_span?(resolved.node.span, candidate.definition_span, candidate.origin.revision)
          raise ArgumentError.new("project function candidate differs from its exact source definition")
        end
        signature = candidate.origin.tree.resolve(resolved.node.children.first)
        suffix = signature.children
        no_raise = suffix.last?.try { |ref| candidate.origin.tree.resolve(ref).kind.no_raise_restriction? } == true
        unless no_raise == candidate.no_raise? && no_raise == !candidate.no_raise_span.nil?
          raise ArgumentError.new("no raise obligation differs from the source signature")
        end
        suffix.pop if no_raise
        marker = suffix.last?.try { |ref| candidate.origin.tree.resolve(ref).kind.no_alloc_restriction? } == true
        unless marker == candidate.no_alloc? && marker == !candidate.no_alloc_span.nil?
          raise ArgumentError.new("no alloc obligation differs from the source signature")
        end
      end
    end

    # Publication independently enforces the B2 source-unit policy. A caller
    # cannot bypass lowerer checks by pairing a forged scalar result with a
    # sealed graph that contains initializer effects or nominal declarations.
    private def self.validate_unit_admission!(
      origins : ProjectSourceOrigins,
      inventory : ProjectFunctionInventory,
      root_origin : ProjectSourceOrigin,
      main : ScalarTree,
      budget : ScalarCompileBudget,
      nominal_method_inventory : ProjectNominalStaticMethodInventory? = nil,
    ) : Nil
      root_span = root_origin.tree.resolve(root_origin.tree.root).span
      charge_count!(budget, root_span, origins.origin_count.to_i64)
      origins.origins.each do |origin|
        charge_count!(budget, origin.tree.resolve(origin.tree.root).span, origin.tree.node_count)
        top_refs = top_level_refs(origin)
        if origin.same?(root_origin)
          stack_profile = ScalarStackObjectProfile.build(origins) if inventory.no_alloc_count > 0
          sources = ExportIntrinsicSources.new(ScalarExportKind::Scalar, match_context: main.match_context, stack_object_profile: stack_profile) if inventory.match_domains || stack_profile
          top_refs.each do |ref|
            node = origin.tree.resolve(ref)
            if ProjectFunctionInventory.candidate_definition?(origins, origin, node) || inventory.failure_declaration?(origin, node) || node.kind.require? || stack_profile.try(&.owns?(ref))
              next
            end
            validate_scalar_source_node!(origin, ref, budget, nominal_method_inventory, sources)
          end
          validate_export_intrinsics!(origin, main, sources, budget) if sources
        else
          if origins.adamas_modules? && !origin.tree.root_c_exports.empty?
            raise ArgumentError.new("a dependency module cannot declare a C entry")
          end
          top_refs.each do |ref|
            node = origin.tree.resolve(ref)
            unless node.kind.function_def? || node.kind.require? ||
                   (!origins.adamas_modules? && nominal_method_inventory && nominal_method_inventory.owns_dependency_class?(origin, ref))
              raise ArgumentError.new("dependency source units may contain only free functions and validated Require declarations")
            end
          end
        end
      end
    end

    private def self.validate_scalar_source_node!(
      origin : ProjectSourceOrigin,
      ref : NodeRef,
      budget : ScalarCompileBudget,
      nominal_method_inventory : ProjectNominalStaticMethodInventory? = nil,
      export_sources : ExportIntrinsicSources? = nil,
      failure_context : Bool = false,
    ) : Nil
      node = origin.tree.resolve(ref)
      budget.consume!(node.span)
      children = node.children
      case node.kind
      when .expressions?
        children.each { |child| validate_scalar_source_node!(origin, child, budget, nominal_method_inventory, export_sources, failure_context) }
      when .expressions_paren?
        raise ArgumentError.new("parenthesized scalar source requires exactly one expression") unless children.size == 1
        validate_scalar_source_node!(origin, children.first, budget, nominal_method_inventory, export_sources, failure_context)
      when .number_literal?, .bool_literal?, .var?, .discard_target?
        raise ArgumentError.new("scalar source literal/local cannot have children") unless children.empty?
      when .case?
        unless export_sources && export_sources.match_context && node.value == "match" && children.size >= 2 && origin.tree.language_profile.experimental_adamas?
          raise ArgumentError.new("source case is outside the native match profile")
        end
        export_sources.add!(ScalarNodeKind::Match, node)
        validate_scalar_source_node!(origin, children.first, budget, nominal_method_inventory, export_sources, failure_context)
        children.skip(1).each do |arm_ref|
          arm = origin.tree.resolve(arm_ref)
          budget.consume!(arm.span)
          body = arm
          if arm.kind.when_arm? && arm.child_count == 2
            header = origin.tree.resolve(arm.children.first)
            budget.consume!(header.span)
            patterns = header.children
            if header.value == "guard"
              guard = patterns.pop
              validate_scalar_source_node!(origin, guard, budget, nominal_method_inventory, export_sources, failure_context)
            end
            patterns.each { |pattern| budget.consume!(origin.tree.resolve(pattern).span) }
            body = origin.tree.resolve(arm.children.last)
          elsif !arm.kind.else_arm?
            raise ArgumentError.new("native match requires ordered when and else arms")
          end
          body.children.each { |child| validate_scalar_source_node!(origin, child, budget, nominal_method_inventory, export_sources, failure_context) }
        end
      when .path?, .variant_application?
        if export_sources && export_sources.match_context.try(&.literal(node))
          export_sources.add!(ScalarNodeKind::EnumLiteral, node)
          if node.kind.variant_application?
            children.skip(1).each { |child| validate_scalar_source_node!(origin, child, budget, nominal_method_inventory, export_sources, failure_context) }
          end
          return
        end
        unless export_sources && export_sources.kind.hosted_frame? && ScalarExportSyntax.frame_status(origin.tree, node)
          raise ArgumentError.new("source path is outside the admitted project scalar statement profile")
        end
        export_sources.add!(ScalarNodeKind::FrameStatusLiteral, node)
      when .is_a_predicate?, .cast?
        unless export_sources && export_sources.kind.scalar? && (kind = ScalarExportSyntax.union_kind(origin.tree, node))
          raise ArgumentError.new("cast or type test source is outside the private scalar union scope")
        end
        export_sources.add!(kind, node)
        budget.consume!(origin.tree.resolve(children.last).span)
        validate_scalar_source_node!(origin, children.first, budget, nominal_method_inventory, export_sources, failure_context)
      when .assign?
        if export_sources && (profile = export_sources.stack_object_profile) && (shape = profile.assignment_constructor(node))
          unless profile.initializer?(node.ref)
            raise ArgumentError.new("stack object must be a direct function local")
          end
          export_sources.add!(ScalarNodeKind::StackObjectInit, node)
          validate_scalar_source_node!(origin, children.first, budget, nominal_method_inventory, export_sources, failure_context)
          ctor = origin.tree.resolve(children.last)
          ctor.children.skip(1).each { |child| validate_scalar_source_node!(origin, child, budget, nominal_method_inventory, export_sources, failure_context) }
          export_sources.bind_stack_local!(origin.tree.resolve(children.first), shape)
          return
        end
        unless children.size == 2
          raise ArgumentError.new("scalar assignment requires a target and one value")
        end
        target = origin.tree.resolve(children.first)
        unless target.kind.var? || target.kind.discard_target?
          raise ArgumentError.new("scalar assignment requires a local or discard target and one value")
        end
        validate_scalar_source_node!(origin, children.first, budget, nominal_method_inventory, export_sources, failure_context)
        validate_scalar_source_node!(origin, children.last, budget, nominal_method_inventory, export_sources, failure_context)
      when .multi_assign?
        take = ScalarExportSyntax.byte_take_call(origin.tree, node, export_sources.kind) if failure_context && export_sources && export_sources.domain
        raise ArgumentError.new("source node is outside the admitted project scalar statement profile") unless take && export_sources
        first, second, source = children
        [first, second, take.children.first].each do |child|
          validate_scalar_source_node!(origin, child, budget, nominal_method_inventory, export_sources, failure_context)
        end
        export_sources.add!(ScalarNodeKind::TakeU16BE, origin.tree.resolve(source))
        export_sources.add!(ScalarNodeKind::FailureVariant, origin.tree.resolve(take.children.last))
      when .op_assign?
        unless children.size == 2 && (stem = node.name) &&
               (operator = ScalarLocalOpAssignmentPlan.from_stem(stem)) && (span = node.name_span)
          raise ArgumentError.new("scalar compound assignment requires an admitted operator and two operands")
        end
        target = origin.tree.resolve(children.first)
        span.validate_for!(origin.revision)
        spelling = ScalarLocalOpAssignmentPlan.spelling(operator)
        unless target.kind.var? && target.name && target.children.empty? &&
               span.start_byte >= target.span.end_byte &&
               span.end_byte <= origin.tree.resolve(children.last).span.start_byte &&
               String.new(origin.revision.bytes[span.start_byte.to_i...span.end_byte.to_i]) == spelling
          raise ArgumentError.new("scalar compound assignment requires an exact local target and operator")
        end
        validate_scalar_source_node!(origin, children.first, budget, nominal_method_inventory, export_sources, failure_context)
        validate_scalar_source_node!(origin, children.last, budget, nominal_method_inventory, export_sources, failure_context)
      when .call?
        name = node.name
        form = node.call_form
        unless name && form
          raise ArgumentError.new("scalar call source requires its parsed name and form")
        end
        if children.any? { |child| origin.tree.resolve(child).kind.block_argument? }
          raise ArgumentError.new("scalar calls do not admit explicit block arguments")
        end
        # The closed predicate language is checked independently against
        # the exact roots and arguments in validate_sequence_tree!.
        return if ScalarContractSyntax.directive?(origin.tree, node)
        if ScalarScopeSyntax.ownership?(origin.tree, node)
          unless failure_context && children.size == 4
            raise ArgumentError.new("own is outside a typed cursor owner")
          end
          # The handle and combined variant are bound by ScalarOwnedPlan.
          [children.first, children.last].each { |ref| budget.consume!(origin.tree.resolve(ref).span) }
          children[1, 2].each { |ref| validate_scalar_source_node!(origin, ref, budget, nominal_method_inventory, export_sources, failure_context) }
        elsif export_sources && export_sources.stack_getter?(node)
          export_sources.add!(ScalarNodeKind::StackObjectRead, node)
          validate_scalar_source_node!(origin, children.first, budget, nominal_method_inventory, export_sources, failure_context)
        elsif form.implicit? && children.empty? && export_sources && export_sources.match_context
          # The parser sees an unseeded ok(name) read as an implicit call.
          # Require a validated private-slot read at exactly this source span.
          export_sources.add!(ScalarNodeKind::LocalRead, node)
        elsif origin.tree.language_profile.experimental_adamas? && form.parenthesized_direct? && name.in?("on", "status") &&
              children.size == 2 && origin.tree.resolve(children.first).kind.path? &&
              (parent = origin.tree.parent_of(node.ref)) && parent.kind.call? && parent.name == (name == "on" ? "handle" : "export_result")
          # The key is authenticated against the callee in enqueue_calls.
          budget.consume!(origin.tree.resolve(children.first).span)
          validate_scalar_source_node!(origin, children.last, budget, nominal_method_inventory, export_sources, failure_context)
        elsif export_sources && (kind = ScalarExportSyntax.call_kind(origin.tree, node, export_sources.kind))
          raise ArgumentError.new("a fallible read requires its source propagation wrapper") if kind.try_read_u16_be? || kind.take_u16_be?
          export_sources.add!(kind, node)
          operands = ScalarExportSyntax.operands(node, kind)
          operands.each { |child| validate_scalar_source_node!(origin, child, budget, nominal_method_inventory, export_sources, failure_context) }
        elsif form.not_nil!.operator?
          arithmetic = name.in?("+", "-", "*")
          comparison = name.in?("<", "<=", ">", ">=", "==", "!=")
          valid_arity = if arithmetic
                          name == "*" ? children.size == 2 : children.size.in?(1, 2)
                        else
                          comparison && children.size == 2
                        end
          unless valid_arity
            raise ArgumentError.new("scalar operator source form is outside its admitted arity")
          end
          children.each { |child| validate_scalar_source_node!(origin, child, budget, nominal_method_inventory, export_sources, failure_context) }
        elsif form.not_nil!.parenthesized_direct?
          children.each { |child| validate_scalar_source_node!(origin, child, budget, nominal_method_inventory, export_sources, failure_context) }
        elsif form.not_nil!.receiver_parenthesized? && nominal_method_inventory &&
              origin.same?(nominal_method_inventory.source_origins.root_origin)
          # The owner Path is authority syntax, not a scalar value. Recurse
          # only through positional arguments; the dedicated nominal validator
          # binds the exact receiver and method source.
          children.each_with_index do |child, index|
            validate_scalar_source_node!(origin, child, budget, nominal_method_inventory, export_sources, failure_context) if index > 0
          end
        else
          raise ArgumentError.new("scalar calls require an operator or direct parenthesized form")
        end
      when .membership?
        lhs, rhs_ref = children
        rhs = origin.tree.resolve(rhs_ref)
        constants = MembershipSyntax.constants(rhs) { |constant| origin.tree.resolve(constant) }
        raise ArgumentError.new("scalar membership source requires literal Int32 bounds or entries") unless constants

        budget.consume!(rhs.span)
        budget.consume!(origin.tree.resolve(rhs.children.first).span) if rhs.kind.expressions_paren?
        validate_scalar_source_node!(origin, lhs, budget, nominal_method_inventory, export_sources, failure_context)
        constants.each { |constant| validate_scalar_source_node!(origin, constant, budget, nominal_method_inventory, export_sources, failure_context) }
      when .and?, .or?
        unless origin.tree.language_profile.experimental_adamas?
          raise ArgumentError.new("source node is outside the admitted project scalar statement profile")
        end
        unless children.size == 2
          raise ArgumentError.new("scalar logical source requires exactly two operands")
        end
        children.each { |child| validate_scalar_source_node!(origin, child, budget, nominal_method_inventory, export_sources, failure_context) }
      when .not?
        unless origin.tree.language_profile.experimental_adamas? && children.size == 1
          raise ArgumentError.new("source node is outside the admitted project scalar statement profile")
        end
        validate_scalar_source_node!(origin, children.first, budget, nominal_method_inventory, export_sources, failure_context)
      when .if?
        unless children.size == 3
          raise ArgumentError.new("scalar If source requires condition and two value arms")
        end
        if source_omitted_else_guard?(origin, node, children, budget)
          validate_scalar_source_node!(origin, children[0], budget, nominal_method_inventory, export_sources, failure_context)
          validate_scalar_source_node!(origin, children[1], budget, nominal_method_inventory, export_sources, failure_context)
          budget.consume!(origin.tree.resolve(children[2]).span)
        else
          children.each { |child| validate_scalar_source_node!(origin, child, budget, nominal_method_inventory, export_sources, failure_context) }
        end
      when .unless?
        unless origin.tree.language_profile.experimental_adamas? && node.end_span && children.size == 3
          raise ArgumentError.new("source node is outside the admitted project scalar statement profile")
        end
        if source_omitted_else_guard?(origin, node, children, budget)
          validate_scalar_source_node!(origin, children[0], budget, nominal_method_inventory, export_sources, failure_context)
          validate_scalar_source_node!(origin, children[1], budget, nominal_method_inventory, export_sources, failure_context)
          budget.consume!(origin.tree.resolve(children[2]).span)
        else
          children.each { |child| validate_scalar_source_node!(origin, child, budget, nominal_method_inventory, export_sources, failure_context) }
        end
      when .break?
        unless failure_context && origin.tree.language_profile.experimental_adamas? && ScalarScopeSyntax.loop_break?(origin.tree, node)
          raise ArgumentError.new("break is outside an owned cursor loop")
        end
      when .return?
        unless origin.tree.language_profile.experimental_adamas? && ScalarScopeSyntax.return_value?(origin.tree, node)
          raise ArgumentError.new("return is outside a concrete function statement")
        end
        validate_scalar_source_node!(origin, children.first, budget, nominal_method_inventory, export_sources, failure_context)
      when .failure_return?
        unless failure_context && origin.tree.language_profile.experimental_adamas? && children.size == 1
          raise ArgumentError.new("FailureReturn is outside an admitted typed failure body")
        end
        if export_sources && export_sources.domain && !export_sources.match_context.try(&.candidate).try(&.failure_type).try(&.enum_value?)
          export_sources.add!(ScalarNodeKind::FailureVariant, origin.tree.resolve(children.first))
        else
          validate_scalar_source_node!(origin, children.first, budget, nominal_method_inventory, export_sources, failure_context)
        end
      when .try_propagation?
        if failure_context && export_sources && export_sources.domain
          operand = origin.tree.resolve(children.first)
          if export_sources.kind.borrowed_int32? && (kind = ScalarDescriptorPlan.kind?(origin.tree, node))
            budget.consume!(operand.span, operand.child_count)
            export_sources.add!(kind, node)
            return
          end
          while operand.kind.expressions_paren?
            operand = origin.tree.resolve(operand.children.first)
          end
          if operand.kind.call? && ScalarExportSyntax.call_kind(origin.tree, operand, export_sources.kind).try(&.try_read_u16_be?)
            export_sources.add!(ScalarNodeKind::TryReadU16BE, node)
            view, offset, error = operand.children
            export_sources.add!(ScalarNodeKind::FailureVariant, origin.tree.resolve(error))
            [view, offset].each { |ref| validate_scalar_source_node!(origin, ref, budget, nominal_method_inventory, export_sources, failure_context) }
            return
          end
        end
        unless failure_context && origin.tree.language_profile.experimental_adamas? && valid_try_call_operand?(origin, node)
          raise ArgumentError.new("TryPropagation is outside an admitted typed failure call")
        end
        validate_scalar_source_node!(origin, children.first, budget, nominal_method_inventory, export_sources, failure_context)
      when .while?
        raise ArgumentError.new("scalar While source requires condition and body") unless children.size == 2
        children.each { |child| validate_scalar_source_node!(origin, child, budget, nominal_method_inventory, export_sources, failure_context) }
      else
        raise ArgumentError.new("source node is outside the admitted project scalar statement profile")
      end
    end

    private def self.source_omitted_else_guard?(
      origin : ProjectSourceOrigin,
      node : SyntaxNode,
      children : Array(NodeRef),
      budget : ScalarCompileBudget,
    ) : Bool
      return false unless origin.tree.language_profile.experimental_adamas? && children.size == 3
      ending = node.end_span
      return false unless ending
      then_arm = origin.tree.resolve(children[1])
      else_arm = origin.tree.resolve(children[2])
      return false unless else_arm.kind.nop? && else_arm.children.empty? &&
                          else_arm.span.start_byte == ending.start_byte && else_arm.span.end_byte == ending.start_byte &&
                          source_terminates?(origin.tree, children[1], budget)

      SyntaxSourceLayout.new(origin.revision, language_profile: origin.tree.language_profile)
        .complete_statement_separator_gap?(then_arm.span.end_byte, ending.start_byte)
    end

    private def self.source_terminates?(tree : SyntaxTree, ref : NodeRef, budget : ScalarCompileBudget) : Bool
      node = tree.resolve(ref)
      budget.consume!(node.span)
      case node.kind
      when .failure_return?, .return?, .break?
        true
      when .case?
        node.value == "match" && node.child_count >= 2 && node.children.skip(1).all? do |ref|
          arm = tree.resolve(ref)
          next false unless (arm.kind.when_arm? && arm.child_count == 2) || arm.kind.else_arm?
          body = arm.kind.when_arm? ? tree.resolve(arm.children.last) : arm
          body.children.any? { |child| source_terminates?(tree, child, budget) }
        end
      when .expressions?
        node.children.any? { |child| source_terminates?(tree, child, budget) }
      when .expressions_paren?
        node.children.size == 1 && source_terminates?(tree, node.children.first, budget)
      when .if?, .unless?
        node.children.size == 3 && source_terminates?(tree, node.children[1], budget) &&
          source_terminates?(tree, node.children[2], budget)
      else
        false
      end
    end

    private def self.valid_try_call_operand?(origin : ProjectSourceOrigin, node : SyntaxNode) : Bool
      return false unless node.children.size == 1
      current = origin.tree.resolve(node.children.first)
      suffix = current.span.start_byte == node.span.start_byte && current.span.end_byte + 1 == node.span.end_byte
      return false unless suffix || current.span.end_byte == node.span.end_byte
      while current.kind.expressions_paren?
        return false unless current.children.size == 1
        current = origin.tree.resolve(current.children.first)
      end
      current.kind.call? && current.call_form.try(&.parenthesized_direct?) == true &&
        current.span.end_byte <= node.span.end_byte
    end

    private def self.validate_body!(
      origins : ProjectSourceOrigins,
      inventory : ProjectFunctionInventory,
      candidate : ProjectFunctionCandidate,
      body : ProjectScalarFunctionBody,
      budget : ScalarCompileBudget,
      export : ProjectScalarExport?,
      stack_profile : ScalarStackObjectProfile? = nil,
    ) : Nil
      origin = candidate.origin
      export_kind = export.try(&.kind) || ScalarExportKind::Scalar
      raise ArgumentError.new("function body candidate is not the exact inventory record") unless body.candidate.same?(candidate)
      raise ArgumentError.new("function body origin differs from its candidate") unless body.origin.same?(origin) && origins.owns?(origin)
      raise ArgumentError.new("function body tree has another source revision") unless body.tree.revision.same?(origin.revision)
      unless body.tree.export_kind == export_kind && body.tree.allows_local_union? == (!candidate.fallible? && export.try(&.allows_local_union?) == true)
        raise ArgumentError.new("function body export scope differs from its root export")
      end
      raise ArgumentError.new("function candidate owner or slot is invalid") unless inventory.resolve(candidate.reference).same?(candidate)

      definition_result = origins.resolve(candidate.definition_ref)
      definition = definition_result.node
      valid_definition_kind = candidate.fallible? ? ProjectFunctionInventory.failure_method_definition?(origins, origin, definition) : definition.kind.function_def?
      unless definition_result.origin.same?(origin) && valid_definition_kind && definition.children.size == 2 &&
             definition.name == candidate.name && same_span?(definition.span, candidate.definition_span, origin.revision) &&
             same_span?(definition.name_span.not_nil!, candidate.name_span, origin.revision)
        raise ArgumentError.new("function candidate source definition is not exact")
      end

      signature_fact = candidate.signature_fact || raise ArgumentError.new("supported function candidate has no signature facts")
      signature_result = origins.resolve(signature_fact.syntax_ref)
      signature = signature_result.node
      signature_ref = definition.children.first
      body_ref = definition.children.last
      expected_signature_kind = candidate.fallible? ? signature.kind.method_signature? : signature.kind.function_signature?
      expected_body_kind = candidate.fallible? ? origin.tree.resolve(body_ref).kind.method_body? : origin.tree.resolve(body_ref).kind.function_body?
      unless signature_result.origin.same?(origin) && expected_signature_kind && expected_body_kind &&
             signature.ref == signature_ref && same_span?(signature.span, signature_fact.span, origin.revision) &&
             body_ref == body.source_body_ref.node_ref &&
             body.source_body_ref.owner.same?(origins.owner) && body.source_body_ref.unit_key == origin.unit_key &&
             body.source_body_ref.source_revision.same?(origin.revision) && body.source_body_ref.arena_id.same?(origin.tree.arena_id)
        raise ArgumentError.new("function body and signature refs differ from their exact definition")
      end
      body_source = origins.resolve(body.source_body_ref).node
      unless (candidate.fallible? ? body_source.kind.method_body? : body_source.kind.function_body?) && body_source.ref == body_ref
        raise ArgumentError.new("function body source ref is not the definition's exact body child")
      end

      charge_count!(budget, signature.span, signature_fact.ordered_child_count.to_i64)
      signature_children = signature.children
      charge_count!(budget, signature.span, signature_fact.parameter_count.to_i64)
      parameter_facts = signature_fact.parameters
      expected_signature_children = parameter_facts.size + 1 + (candidate.fallible? ? 1 : 0) + (candidate.no_alloc? ? 1 : 0) + (candidate.no_raise? ? 1 : 0)
      raise ArgumentError.new("function signature facts differ from source child count") unless signature_children.size == expected_signature_children
      raise ArgumentError.new("function body parameters differ from its signature") unless body.parameter_count == parameter_facts.size
      charge_count!(budget, signature.span, body.parameter_count.to_i64)
      body_parameters = body.parameters
      raise ArgumentError.new("candidate parameter count differs from its signature facts") unless candidate.parameter_count == parameter_facts.size
      charge_count!(budget, signature.span, candidate.parameter_count.to_i64)
      candidate_parameter_types = candidate.parameter_types
      raise ArgumentError.new("candidate parameter types differ from its signature facts") unless candidate_parameter_types.size == parameter_facts.size
      raise ArgumentError.new("function result type differs from its signature fact") unless signature_fact.result_scalar_type == candidate.result_type
      raise ArgumentError.new("function failure type differs from its signature fact") unless signature_fact.failure_scalar_type == candidate.failure_type
      raise ArgumentError.new("ordinary function cannot carry a failure restriction") if !candidate.fallible? && signature_fact.failure_restriction_ref
      charge_count!(budget, signature.span, signature_fact.ordered_child_count.to_i64 * 2)
      ordered_refs = signature_fact.ordered_child_refs
      ordered_spans = signature_fact.ordered_child_spans
      unless same_ref_sequence?(signature_children, ordered_refs.map(&.node_ref)) && ordered_spans.size == signature_children.size
        raise ArgumentError.new("function signature child refs differ from retained facts")
      end
      signature_children.each_with_index do |child_ref, index|
        child = origin.tree.resolve(child_ref)
        retained = origins.resolve(ordered_refs[index])
        unless retained.origin.same?(origin) && retained.node.same?(child) &&
               ordered_refs[index].node_ref == child_ref && same_span?(child.span, ordered_spans[index], origin.revision)
          raise ArgumentError.new("function signature child source facts differ from the exact syntax")
        end
      end

      body_parameters.each_with_index do |parameter, index|
        fact = parameter_facts[index]
        budget.consume!(fact.span)
        parameter_result = origins.resolve(fact.syntax_ref)
        syntax_parameter = parameter_result.node
        expected_parameter_kind = candidate.fallible? ? syntax_parameter.kind.method_parameter? : syntax_parameter.kind.parameter?
        unless parameter_result.origin.same?(origin) && expected_parameter_kind &&
               parameter.syntax_ref == fact.syntax_ref.node_ref && syntax_parameter.ref == parameter.syntax_ref &&
               parameter.name == fact.name && parameter.name == syntax_parameter.name &&
               fact.name_span && same_span?(parameter.name_span, fact.name_span.not_nil!, origin.revision) &&
               parameter.value_type == fact.scalar_type && fact.scalar_type == candidate_parameter_types[index] &&
               fact.supported_shape && fact.child_count == 1 &&
               fact.type_ref.try(&.node_ref) == syntax_parameter.children.first &&
               ProjectFunctionInventory.scalar_type(origin.tree, syntax_parameter.children.first, inventory.match_domains) == fact.scalar_type &&
               fact.type_ref.try { |type_ref| origins.resolve(type_ref).origin.same?(origin) } == true &&
               same_span?(origins.resolve(fact.type_ref.not_nil!).node.span, fact.type_span.not_nil!, origin.revision)
          raise ArgumentError.new("scalar parameter differs from its exact source signature")
        end
        parameter.syntax_ref.validate_for!(origin.tree.arena_id, origin.tree.node_count)
      end

      result_ref = signature_fact.result_type_ref || raise ArgumentError.new("supported function has no explicit result type ref")
      result_result = origins.resolve(result_ref)
      result_span = signature_fact.result_type_span || raise ArgumentError.new("supported function has no result type span")
      result_index = parameter_facts.size
      unless result_result.origin.same?(origin) && result_result.node.ref == signature_children[result_index] &&
             signature_fact.result_scalar_type == candidate.result_type && same_span?(result_result.node.span, result_span, origin.revision) &&
             ProjectFunctionInventory.scalar_type(origin.tree, result_result.node.ref, inventory.match_domains) == candidate.result_type
        raise ArgumentError.new("function result type fact differs from its exact source syntax")
      end

      if candidate.no_alloc?
        marker_ref = signature_fact.no_alloc_restriction_ref || raise ArgumentError.new("no alloc candidate lost its source restriction ref")
        marker_span = signature_fact.no_alloc_restriction_span || raise ArgumentError.new("no alloc candidate lost its source restriction span")
        marker_result = origins.resolve(marker_ref)
        marker = marker_result.node
        unless marker_result.origin.same?(origin) && marker.ref == signature_children[candidate.no_raise? ? -2 : -1] &&
               marker.kind.no_alloc_restriction? && marker.children.empty? &&
               same_span?(marker.span, marker_span, origin.revision)
          raise ArgumentError.new("no alloc restriction differs from its exact source syntax")
        end
      elsif signature_fact.no_alloc_restriction_span
        raise ArgumentError.new("no alloc restriction span has no source ref")
      end

      if candidate.no_raise?
        marker_ref = signature_fact.no_raise_restriction_ref || raise ArgumentError.new("no raise candidate lost its source restriction ref")
        marker_span = signature_fact.no_raise_restriction_span || raise ArgumentError.new("no raise candidate lost its source restriction span")
        marker_result = origins.resolve(marker_ref)
        marker = marker_result.node
        unless marker_result.origin.same?(origin) && marker.ref == signature_children.last &&
               marker.kind.no_raise_restriction? && marker.children.empty? &&
               same_span?(marker.span, marker_span, origin.revision)
          raise ArgumentError.new("no raise restriction differs from its exact source syntax")
        end
      elsif signature_fact.no_raise_restriction_span
        raise ArgumentError.new("no raise restriction span has no source ref")
      end

      if candidate.fallible?
        restriction_ref = signature_fact.failure_restriction_ref || raise ArgumentError.new("fallible candidate lost its source restriction ref")
        restriction_span = signature_fact.failure_restriction_span || raise ArgumentError.new("fallible candidate lost its source restriction span")
        type_ref = signature_fact.failure_type_ref || raise ArgumentError.new("fallible candidate lost its source error type ref")
        type_span = signature_fact.failure_type_span || raise ArgumentError.new("fallible candidate lost its source error type span")
        restriction_result = origins.resolve(restriction_ref)
        type_result = origins.resolve(type_ref)
        restriction = restriction_result.node
        failure_type_node = type_result.node
        failure_type = candidate.failure_type || raise ArgumentError.new("supported fallible candidate has no typed error channel")
        spelling = if failure_type_node.kind.type_name?
                     failure_type_node.value
                   elsif failure_type_node.kind.path? && !failure_type_node.path_is_absolute && failure_type_node.children.size == 1
                     origin.tree.resolve(failure_type_node.children.first).name
                   else
                     nil
                   end
        exact_failure = if domain = candidate.failure_domain
                          expected = (inventory.match_domains.try(&.payload_words) || 0) > 0 ? ScalarValueType::EnumValue : ScalarValueType::Int32
                          failure_type == expected && inventory.matches_failure_domain?(type_ref.node_ref, domain)
                        else
                          spelling.try(&.in?("Int32", "Bool")) == true && ProjectFunctionInventory.scalar_type(origin.tree, type_ref.node_ref) == failure_type
                        end
        unless exact_failure && restriction_result.origin.same?(origin) && type_result.origin.same?(origin) &&
               restriction_ref.node_ref == signature_children[parameter_facts.size + 1] && restriction.kind.failure_restriction? &&
               restriction.children.size == 1 && restriction.children.first == type_ref.node_ref &&
               same_span?(restriction.span, restriction_span, origin.revision) &&
               same_span?(failure_type_node.span, type_span, origin.revision) &&
               candidate.failure_type == signature_fact.failure_scalar_type
          raise ArgumentError.new("typed failure restriction differs from its exact source type and span")
        end
      elsif body.tree.failure_type
        raise ArgumentError.new("infallible function body carries a failure channel")
      end

      body_roots = function_body_roots(origin, body_source)
      if retained = body.tree.stack_object_profile
        unless stack_profile && retained.tree.same?(origin.tree) && stack_profile.tree.same?(origin.tree)
          raise ArgumentError.new("stack object profile differs from the exact project source")
        end
      end
      export_sources = ExportIntrinsicSources.new(export_kind, candidate.failure_domain, body.tree.match_context, stack_profile) if export_kind.borrows_bytes? || export_kind.borrowed_int32? || body.tree.uses_local_union? || candidate.failure_domain || inventory.match_domains || stack_profile
      body_roots.each { |ref| validate_scalar_source_node!(origin, ref, budget, export_sources: export_sources, failure_context: candidate.fallible?) }
      validate_export_intrinsics!(origin, body.tree, export_sources, budget) if export_sources
      validate_sequence_tree!(origins, body.tree, origin, body_roots, budget, candidate)
      charge_count!(budget, body.tree.resolve(body.tree.root).span, body.tree.local_count.to_i64 * 2)
      local_names = body.tree.local_names
      local_types = body.tree.local_types
      parameters = body_parameters
      unless local_names.size == body.tree.local_count && local_types.size == body.tree.local_count &&
             local_names.size >= parameters.size && local_types.size >= parameters.size
        raise ArgumentError.new("function body scalar locals do not retain their seeded parameters")
      end
      parameters.each_with_index do |parameter, index|
        unless local_names[index] == parameter.name && local_types[index] == parameter.value_type
          raise ArgumentError.new("function body scalar parameter prefix differs from its signature")
        end
      end
      unless body.tree.failure_type == candidate.failure_type &&
             (body.tree.result_type == candidate.result_type || body.tree.terminates?(body.tree.root))
        raise ArgumentError.new("function body result type differs from its declared result")
      end
    end

    private def self.validate_export_intrinsics!(
      origin : ProjectSourceOrigin, tree : ScalarTree, sources : ExportIntrinsicSources, budget : ScalarCompileBudget,
    ) : Nil
      charge_count!(budget, tree.resolve(tree.root).span, tree.root.index + 1_i64)
      names = tree.local_names if sources.match_context
      tree.nodes.each do |node|
        if sources.match_context
          key = {node.span.start_byte, node.span.end_byte}
          if plan = node.match_plan
            match = sources.nodes.delete(key)
            unless match && match[0].match? && plan.node.same?(match[1]) && plan.tree.same?(origin.tree)
              raise ArgumentError.new("match has no exact source form")
            end
            next
          elsif node.kind.enum_literal?
            literal = sources.nodes.delete(key)
            unless literal && literal[0].enum_literal? && sources.match_context.not_nil!.literal(literal[1]) == {node.name, node.value}
              raise ArgumentError.new("enum value differs from its exact source variant")
            end
            next
          elsif node.kind.local_read? && (entry = sources.nodes[key]?) && entry[0].local_read?
            slot = node.local_slot.not_nil!
            unless names.not_nil![slot] == ScalarMatchPlan.local_name(slot) && entry[1].name == node.name
              raise ArgumentError.new("implicit read does not belong to a match success arm")
            end
            sources.nodes.delete(key)
            next
          end
        end
        if node.kind.failure_return?
          operand = tree.resolve(node.children.first)
          if (domain = sources.domain) && tree.failure_type.try(&.enum_value?)
            unless operand.kind.enum_literal? && (name = operand.name) && domain.variants[name]? == operand.value
              raise ArgumentError.new("failure constructor differs from its declared error domain")
            end
          elsif operand.kind.failure_variant? != !sources.domain.nil?
            raise ArgumentError.new("failure operand differs from its declared error domain")
          end
        end
        # Conditional arms wrap at the operand span. An explicit cast
        # covers its operand and the cast's authored target.
        explicit_wrap = node.kind.union_wrap? && node.span.end_byte > tree.resolve(node.children.first).span.end_byte
        next unless node.kind.failure_variant? || node.kind.export_call_result || node.kind.frame_status_literal? || node.kind.union_test? || explicit_wrap || node.kind.stack_object_init? || node.kind.stack_object_read?
        key = {node.span.start_byte, node.span.end_byte}
        kind, source = sources.nodes.delete(key) || raise ArgumentError.new("export intrinsic has no exact source form")
        unless node.kind == kind
          raise ArgumentError.new("export intrinsic kind differs from its source form")
        end
        if kind.stack_object_init? || kind.stack_object_read?
          operands = if kind.stack_object_init?
                       ctor = origin.tree.resolve(source.children.last)
                       ctor.children.skip(1)
                     else
                       [] of NodeRef
                     end
          children = node.children
          unless children.size == operands.size && children.each_with_index.all? { |ref, index| same_span?(tree.resolve(ref).span, origin.tree.resolve(operands[index]).span, origin.revision) }
            raise ArgumentError.new("stack object operands differ from their exact source")
          end
          next
        elsif kind.descriptor?
          unless tree.descriptor.try(&.source) == source.ref
            raise ArgumentError.new("descriptor adapter differs from its source")
          end
          next
        elsif kind.failure_variant?
          literal = sources.match_context.try(&.literal(source))
          unless node.value == sources.domain.try(&.tag(origin.tree, source)) &&
                 (!literal || sources.domain.not_nil!.fields_for(literal[0]).empty?)
            raise ArgumentError.new("error variant differs from its exact source declaration")
          end
          next
        elsif kind.try_read_u16_be? || kind.take_u16_be?
          source = origin.tree.resolve(source.children.first)
          while source.kind.expressions_paren?
            source = origin.tree.resolve(source.children.first)
          end
        elsif kind.frame_status_literal?
          unless node.value == ScalarExportSyntax.frame_status(origin.tree, source).not_nil!.value
            raise ArgumentError.new("frame status differs from its exact source constant")
          end
          next
        end
        operands = ScalarExportSyntax.operands(source, kind)
        children = node.children
        unless children.size == operands.size && children.each_with_index.all? { |ref, index|
                 same_span?(tree.resolve(ref).span, origin.tree.resolve(operands[index]).span, origin.revision)
               }
          raise ArgumentError.new("export intrinsic operands differ from its source call")
        end
      end
      raise ArgumentError.new("export intrinsic source form was lost during lowering") unless sources.nodes.empty?
    end

    private def self.enqueue_calls(
      origins : ProjectSourceOrigins,
      inventory : ProjectFunctionInventory,
      caller : ProjectSourceOrigin,
      tree : ScalarTree,
      pending : Array(FunctionRef),
      budget : ScalarCompileBudget,
      nominal_method_inventory : ProjectNominalStaticMethodInventory? = nil,
      caller_domain : DeclaredFailureDomain? = nil,
      export : ProjectScalarExport? = nil,
      caller_ref : FunctionRef? = nil,
    ) : Nil
      if context = tree.match_context
        unless context.inventory.same?(inventory) && context.candidate.try(&.reference) == caller_ref &&
               context.domains.tree.same?(caller.tree)
          raise ArgumentError.new("match context differs from its program and caller")
        end
      elsif inventory.match_domains
        raise ArgumentError.new("scalar body has no match context")
      end
      calls = [] of Tuple(Int64, Int64, FunctionRef)
      charge_count!(budget, tree.resolve(tree.root).span, tree.root.index + 1_i64)
      tree.nodes.each do |node|
        next unless node.kind.call?

        name = node.name || raise ArgumentError.new("FunctionCall has no name")
        name_span = node.function_name_span || raise ArgumentError.new("FunctionCall has no name span")
        syntax_ref = node.function_syntax_ref || raise ArgumentError.new("FunctionCall has no caller syntax ref")
        syntax_ref.validate_for!(caller.tree.arena_id, caller.tree.node_count)
        syntax_call = caller.tree.resolve(syntax_ref)
        try_wrapper = exact_try_wrapper_for_call(caller, syntax_call)
        method_reference = node.nominal_static_method_ref
        call_form_matches = syntax_call.call_form.try do |form|
          method_reference ? form.receiver_parenthesized? : form.parenthesized_direct?
        end == true
        wrapper = caller.tree.parent_of(syntax_call.ref) if node.kind.handled_call? || node.kind.match_call?
        source_call_matches = if wrapper
                                wrapper.children.first? == syntax_ref && same_span?(wrapper.span, node.span, caller.revision)
                              elsif node.kind.try_call?
                                try_wrapper && same_span?(try_wrapper.span, node.span, caller.revision) &&
                                  valid_try_call_operand?(caller, try_wrapper)
                              else
                                try_wrapper.nil? && same_span?(syntax_call.span, node.span, caller.revision)
                              end
        unless syntax_call.kind.call? && call_form_matches && source_call_matches &&
               syntax_call.name == name && syntax_call.name_span.try { |span| same_span?(span, name_span, caller.revision) } == true &&
               (node.kind.function_call? || method_reference.nil?)
          raise ArgumentError.new("FunctionCall does not match its exact caller syntax node")
        end

        if method_reference
          method_reference = method_reference.not_nil!
          methods = nominal_method_inventory || raise ArgumentError.new("project FunctionCall has no nominal method inventory")
          unless caller.same?(origins.root_origin) && method_reference.class == NominalStaticMethodRef
            raise ArgumentError.new("project nominal method calls are admitted only from the sealed root")
          end
          # Resolution authenticates the canonical parameter sources and local
          # record. Charge the exact signature count before the two parameter
          # views: the type vector and caller-source argument refs. Empty
          # signatures add no items.
          entry = methods.resolve_method!(method_reference, budget)
          record = entry.method_record
          charge_count!(budget, name_span, record.parameter_count.to_i64 * 2_i64)
          parameter_types = record.parameter_types
          arguments = node.children
          source_arguments = [] of NodeRef
          syntax_call.children.each_with_index do |child_ref, index|
            source_arguments << child_ref if index > 0
          end
          unless node.call_result_type == record.result_type &&
                 arguments.size == source_arguments.size && arguments.size == parameter_types.size
            raise ArgumentError.new("project nominal method call arguments differ from its exact target signature")
          end
          arguments.each_with_index do |argument, index|
            scalar_argument = tree.resolve(argument)
            syntax_argument = caller.tree.resolve(source_arguments[index])
            unless same_span?(scalar_argument.span, syntax_argument.span, caller.revision) &&
                   tree.value_type(argument) == parameter_types[index]
              raise ArgumentError.new("project nominal method argument differs from its source span or parameter type")
            end
          end
          next
        end

        reference = node.function_ref || raise ArgumentError.new("project FunctionCall has no FunctionRef target")
        candidate = inventory.resolve(reference)
        charge_count!(budget, name_span, candidate.parameter_count.to_i64)
        parameter_types = candidate.parameter_types
        # Re-resolving through the caller-bound resolver creates a parameter
        # array and ScalarResolvedCall retains a second copy.
        charge_count!(budget, name_span, candidate.parameter_count.to_i64 * 2_i64)
        resolved_call = ProjectCallResolver.new(origins, inventory, caller).resolve(name, syntax_call.children.size.to_i32, syntax_call.span)
        if export && export.abi.status_map && reference == export.reference
          raise ArgumentError.new("a status-mapped C entry cannot be called as a scalar helper")
        end
        valid_channel = if node.kind.try_call?
                          inner = candidate.failure_domain
                          subset = inner ? caller_domain.try(&.includes?(inner)) : caller_domain.nil?
                          candidate.fallible? && tree.failure_type == candidate.failure_type && subset
                        elsif node.kind.handled_call? || node.kind.match_call?
                          candidate.fallible? && !wrapper.nil?
                        else
                          !candidate.fallible?
                        end
        unless valid_channel && resolved_call.reference == reference && candidate.name == name && candidate.supported? &&
               candidate.result_type == node.call_result_type && resolved_call.result_type == node.call_result_type &&
               resolved_call.failure_type == candidate.failure_type && resolved_call.failure_domain == candidate.failure_domain
          raise ArgumentError.new("FunctionCall target differs from its caller-bound inventory resolution")
        end
        arguments = node.children
        syntax_arguments = syntax_call.children
        if plan = node.match_plan
          unless wrapper && plan.node.same?(wrapper) && candidate.failure_domain && plan.domain == candidate.failure_domain &&
                 arguments.size == parameter_types.size + plan.tail_count
            raise ArgumentError.new("fallible match differs from its resolved function")
          end
          arguments = arguments.first(parameter_types.size)
        elsif handler = node.handler
          map = export.abi.status_map if export && export.reference == caller_ref && tree.resolve(tree.root).children == [node.ref]
          expected = ScalarFailureHandler.capture(caller.tree, wrapper.not_nil!, candidate.failure_domain, candidate.result_type.not_nil!, map)
          unless handler.class == ScalarFailureHandler && handler.tags == expected.tags && handler.arms == expected.arms && handler.keyword == expected.keyword
            raise ArgumentError.new("failure handler differs from its caller syntax")
          end
          arms = expected.arms
          unless arguments.size == parameter_types.size + arms.size
            raise ArgumentError.new("failure handler lost an arm or argument")
          end
          arms.each_with_index do |ref, index|
            arm = arguments[parameter_types.size + index]
            unless same_span?(tree.resolve(arm).span, caller.tree.resolve(ref).span, caller.revision) && tree.value_type(arm) == candidate.result_type
              raise ArgumentError.new("failure handler arm differs from its typed source expression")
            end
          end
          arguments = arguments.first(parameter_types.size)
        end
        unless arguments.size == syntax_arguments.size && arguments.size == parameter_types.size
          raise ArgumentError.new("FunctionCall arguments differ from its exact target signature")
        end
        arguments.each_with_index do |argument, index|
          scalar_argument = tree.resolve(argument)
          syntax_argument = caller.tree.resolve(syntax_arguments[index])
          unless same_span?(scalar_argument.span, syntax_argument.span, caller.revision) && tree.value_type(argument) == parameter_types[index]
            raise ArgumentError.new("FunctionCall argument does not match its caller source and parameter type")
          end
        end
        calls << {syntax_call.span.start_byte, syntax_call.span.end_byte, reference}
      end
      calls.sort_by! { |call| {call[0], call[1]} }
      calls.each { |call| pending << call[2] }
    end

    private def self.exact_try_wrapper_for_call(origin : ProjectSourceOrigin, call : SyntaxNode) : SyntaxNode?
      tree = origin.tree
      current = call
      loop do
        parent = tree.parent_of(current.ref)
        return nil unless parent
        parent = parent.not_nil!
        unless parent.children.size == 1 && parent.children.first == current.ref
          return nil
        end
        if parent.kind.expressions_paren?
          current = parent
          next
        end
        return parent if parent.kind.try_propagation?
        return nil
      end
    end

    private def self.validate_sequence_tree!(
      origins : ProjectSourceOrigins,
      scalar_tree : ScalarTree,
      origin : ProjectSourceOrigin,
      source_refs : Array(NodeRef),
      budget : ScalarCompileBudget,
      candidate : ProjectFunctionCandidate? = nil,
    ) : Nil
      ScalarScopeSyntax.validate!(origin.tree, source_refs, scalar_tree, candidate.try(&.result_type), budget)
      if contracts = scalar_tree.contracts
        unless contracts.bound_to?(origin.tree, source_refs, candidate.try(&.parameter_count) || 0, candidate.try(&.result_type))
          raise ArgumentError.new("contract guards differ from their exact callable and source")
        end
      elsif ScalarContractSyntax.contains?(origin.tree, source_refs)
        raise ArgumentError.new("scalar sequence lost its source contracts")
      end
      raise ArgumentError.new("scalar sequence has another source revision") unless scalar_tree.revision.same?(origin.revision)
      unless scalar_tree.language_profile == origin.tree.language_profile
        raise ArgumentError.new("scalar sequence language profile differs from its exact source tree")
      end
      charge_count!(budget, origin.tree.resolve(origin.tree.root).span, scalar_tree.root.index + 1_i64)
      root = scalar_tree.resolve(scalar_tree.root)
      raise ArgumentError.new("project scalar body root is not a Sequence") unless root.kind.sequence?
      scalar_children = root.children
      prefix = ScalarContractSyntax.prefix(origin.tree, source_refs)
      raise ArgumentError.new("contract prefix must have an executable body") if prefix > 0 && prefix == source_refs.size
      raise ArgumentError.new("scalar sequence children differ from its source statement count") unless scalar_children.size == source_refs.size - prefix
      expected_span = if source_refs.empty?
                        SourceSpan.new(origin.revision, 0_i64, 0_i64)
                      else
                        SourceSpan.new(
                          origin.revision,
                          origin.tree.resolve(source_refs[prefix]).span.start_byte,
                          origin.tree.resolve(source_refs.last).span.end_byte
                        )
                      end
      raise ArgumentError.new("scalar sequence root span differs from its exact source sequence") unless same_span?(root.span, expected_span, origin.revision)
      source_refs.skip(prefix).each_with_index do |source_ref, index|
        budget.consume!(root.span)
        source = origin.tree.resolve(source_ref)
        scalar = scalar_tree.resolve(scalar_children[index])
        unless same_span?(source.span, scalar.span, origin.revision)
          raise ArgumentError.new("scalar sequence statement span differs from its exact source statement")
        end
      end
    end

    private def self.same_source_ref_sequence?(
      origins : ProjectSourceOrigins,
      refs : Array(ProjectSourceRef),
      origin : ProjectSourceOrigin,
      expected_nodes : Array(NodeRef),
    ) : Bool
      return false unless refs.size == expected_nodes.size
      refs.each_with_index do |ref, index|
        resolved = origins.resolve(ref)
        return false unless resolved.origin.same?(origin) && resolved.node.ref == expected_nodes[index]
      end
      true
    end

    private def self.same_ref_sequence?(left : Array(NodeRef), right : Array(NodeRef)) : Bool
      left.size == right.size && left.each_with_index.all? { |ref, index| ref == right[index] }
    end

    private def self.top_level_refs(origin : ProjectSourceOrigin) : Array(NodeRef)
      root = origin.tree.resolve(origin.tree.root)
      root.kind.nop? ? [] of NodeRef : root.kind.expressions? ? root.children : [origin.tree.root]
    end

    private def self.function_body_roots(origin : ProjectSourceOrigin, body : SyntaxNode) : Array(NodeRef)
      body.children.flat_map do |ref|
        node = origin.tree.resolve(ref)
        node.kind.expressions? ? node.children : [ref]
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
