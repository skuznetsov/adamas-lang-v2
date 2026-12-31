require "./project_hir_local_type_keys"
require "./project_hir_contract_members"

module AdamasV2
  # Source-backed local type facts are intentionally narrower than the global
  # nominal query. They accept one isolated experimental root and only the
  # direct root declarations whose source and uncertainty are fully accounted.
  class ProjectHirLocalTypes
    MAX_TYPE_DEPTH     =  8
    MAX_ANCESTRY_DEPTH = 32

    @sources : ProjectHirSourceSnapshot
    @nominal : ProjectNominalIndexSnapshot

    def initialize(@sources : ProjectHirSourceSnapshot)
      raise ArgumentError.new("local types require an exact HIR source snapshot") unless @sources.class == ProjectHirSourceSnapshot
      @nominal = @sources.nominal_index
      @covered = @nominal.source_declaration_coverage_state.complete? && @nominal.source_declaration_unknowns.empty?
    end

    # A bare root call is itself inventoried as an unexpanded hook. Only
    # for provisional applicability may the exact candidate's direct calls
    # be accounted for here. No macro, inventory or native authority changes.
    def self.for_candidate(index : ProjectCallableIndex, candidate : ProjectDeclarationEvent) : self
      new(index.sources).tap { |types| types.account_root_calls(index, candidate) }
    end

    # A direct abstract method has no body and cannot introduce a root
    # declaration. Its signature still needs a separate contract check.
    # This exception is local to G4d. Global hook coverage stays partial.
    def self.for_contracts(sources : ProjectHirSourceSnapshot) : self
      new(sources).tap(&.account_abstract_members)
    end

    protected def account_abstract_members : Nil
      unknowns = @nominal.source_declaration_unknowns
      return if unknowns.empty?
      @covered = unknowns.all? { |item| direct_abstract_member?(item) }
      check_other_headers(nil) if @covered
    end

    private def direct_abstract_member?(item : ProjectNominalSourceDeclarationUnknown) : Bool
      return false unless item.reason.unsupported_declaration_syntax? && (owner = item.lexical_owner_ref)
      return false unless owner.unit_key == item.source_ref.unit_key
      tree = @sources.tree_for(owner.unit_key)
      node = @sources.resolve(@sources.handle(item.source_ref))
      declaration = @sources.resolve(@sources.handle(owner))
      return false unless node.kind.abstract_method_def? && declaration.kind.class_def? && declaration.is_abstract && !declaration.is_struct
      root = tree.resolve(tree.root)
      body = tree.resolve(declaration.children.last)
      (root.ref == declaration.ref || (root.kind.expressions? && root.children.includes?(declaration.ref))) &&
        body.kind.nominal_body? && body.children.includes?(node.ref)
    end

    # Only the selected contract can defer its signatures to the declaration
    # checker for a precise diagnostic. Validate every other exception before
    # exposing the provisional local type view to a caller.
    private def check_other_headers(selected : String?) : Nil
      checker = ProjectHirContractMembers.new(@sources, self)
      owners = @nominal.source_declaration_unknowns.compact_map(&.lexical_owner_ref).uniq
      @covered = owners.all? do |ref|
        owner = @sources.resolve(@sources.handle(ref))
        tree = @sources.tree_for(ref.unit_key)
        name = @sources.handle(ref.unit_key, tree, owner.children.first)
        key = resolve_root_annotation(name)
        next false unless key.is_a?(ProjectHirSourceRootTypeKey) && declaration_for(key).try(&.source_ref) == ref
        next true if key.printable_name == selected
        body = tree.resolve(owner.children.last)
        names = Set(String).new
        owner.children.size == 2 && body.children.size.in?(1..ProjectHirContractMembers::MAX_MEMBERS) &&
          body.children.all? do |child|
            member = checker.requirement(@sources.handle(ref.unit_key, tree, child))
            member && names.add?(member.name)
          end
      end
    end

    def owns?(sources : ProjectHirSourceSnapshot) : Bool
      @sources.same?(sources)
    end

    def declaration_for(type : ProjectHirSourceRootTypeKey) : ProjectHirNodeHandle?
      return nil unless valid?(type)
      slot = @nominal.root_slot_named(type.printable_name).not_nil!
      @sources.handle(slot.contributions.first.declaration_ref)
    end

    protected def account_root_calls(index : ProjectCallableIndex, candidate : ProjectDeclarationEvent) : Nil
      return if @covered
      return unless index.class == ProjectCallableIndex && index.sources.same?(@sources) &&
                    index.declaration_event(candidate.source_ref).try(&.same?(candidate))
      return unless candidate.callable_owner_category.root? && candidate.receiver_category.none? && candidate.callable_forall_list.nil?
      return unless (candidate.generic_callable? && candidate.visibility.public?) ||
                    index.private_signature(candidate).is_a?(ProjectHirPrivateGenericSignature)
      signature = candidate.signature
      tree = @sources.tree_for(candidate.source_ref.unit_key)
      clause = signature && @sources.resolve(signature).children.last?.try { |ref| tree.resolve(ref) }
      if clause && clause.kind.named_constraint?
        named = CallableTypeFormals.bare_name(tree, tree.resolve(clause.children.last))
      end
      unknowns = @nominal.source_declaration_unknowns
      @covered = !unknowns.empty? && unknowns.all? do |unknown|
        next true if named && direct_abstract_member?(unknown)
        next false unless unknown.reason.unexpanded_hook? && !unknown.lexical_owner_ref &&
                          @nominal.root_namespace?(unknown.lexical_owner_namespace_ref)
        site = index.call_site_for_call(@sources.handle(unknown.source_ref))
        !!(site && site.scope.declaration_scope? && site.invocation_kind.call? && !site.block &&
          site.call_form == CallForm::ParenthesizedDirect && site.name == candidate.name &&
          site.invocation.source_ref == unknown.source_ref && !site.lexical_owner && !site.enclosing_callable &&
          site.source_capture_event_ordinal == unknown.source_capture_event_ordinal &&
          site.project_source_capture_event_ordinal == unknown.project_source_capture_event_ordinal)
      end
      check_other_headers(named) if @covered && named
    end

    # Resolves checked root paths, bounded unary applications and fixed arrays
    # whose element type and literal count have exact source evidence.
    def resolve_root_annotation(handle : ProjectHirNodeHandle) : ProjectHirTypeKey?
      return nil unless ready_source?
      root_unit = root_unit_key
      return nil unless root_unit && handle.class == ProjectHirNodeHandle && handle.source_ref.unit_key == root_unit
      tree = @sources.tree_for(root_unit)
      node = @sources.resolve(handle)
      key = normalize_type(tree, node.ref, 0)
      key if key && valid?(key)
    rescue ArgumentError | IndexError | TypeCastError
      nil
    end

    # This answers whether an already-built key is a complete, closed type in
    # this exact source snapshot. Forall variables belong to the open matcher.
    def valid?(key : ProjectHirTypeKey) : Bool
      return false unless ready_source? && key.class.in?(
                            ProjectHirPrimitiveTypeKey,
                            ProjectHirSourceRootTypeKey,
                            ProjectHirApplicationTypeKey,
                            ProjectHirStaticArrayTypeKey
                          )
      valid_type?(key, 0)
    rescue ArgumentError | IndexError | TypeCastError
      false
    end

    def unshadowed_array? : Bool
      ready_source? && intrinsic_name_clear?("Array")
    rescue ArgumentError | IndexError | TypeCastError
      false
    end

    def unshadowed_static_array? : Bool
      ready_source? && intrinsic_name_clear?("StaticArray")
    rescue ArgumentError | IndexError | TypeCastError
      false
    end

    # A formal spelling is ambiguous if it names or may name a root type or an
    # intrinsic. Keep the binder lane disjoint from source path resolution.
    def formal_name_available?(name : String) : Bool
      return false unless ready_source? && !name.empty?
      return false if intrinsic_name?(name) || name == "Object"
      @nominal.root_slot_named(name).nil? && root_name_footprints(name).empty?
    rescue ArgumentError | IndexError | TypeCastError
      false
    end

    # Invariant equality applies to generic applications. The only non-equal
    # subtype relation admitted here is a checked source class's explicit,
    # single-segment root superclass chain.
    def assignable?(actual : ProjectHirTypeKey, expected : ProjectHirTypeKey) : Bool
      return false unless valid?(actual) && valid?(expected)
      return true if actual == expected
      return false unless actual.is_a?(ProjectHirSourceRootTypeKey) && expected.is_a?(ProjectHirSourceRootTypeKey)
      source_class_subtype?(actual, expected)
    rescue ArgumentError | IndexError | TypeCastError
      false
    end

    private def normalize_type(tree : SyntaxTree, ref : NodeRef, depth : Int32) : ProjectHirTypeKey?
      return nil if depth > MAX_TYPE_DEPTH
      node = tree.resolve(ref)
      if node.kind.path?
        name = single_path_name(tree, node)
        return nil unless name
        return resolve_root_name(name.not_nil!)
      end
      if node.kind.static_array_type?
        return nil unless node.children.size == 2
        return normalize_static_array(tree, node.children.first, node.children.last, depth)
      end
      return nil unless node.kind.generic_type?

      base = tree.resolve(node.children.first)
      name = single_path_name(tree, base)
      return nil unless name

      if name == "StaticArray"
        return nil unless node.children.size == 3
        return normalize_static_array(tree, node.children[1], node.children[2], depth)
      end
      return nil unless node.children.size == 2

      argument = normalize_type(tree, node.children.last, depth + 1)
      return nil unless argument

      if name == "Array"
        return nil unless unshadowed_array?
        ProjectHirApplicationTypeKey.new(ProjectHirBuiltinTypeConstructor::Array, argument.not_nil!)
      elsif intrinsic_name?(name.not_nil!) || name == "Object"
        nil
      else
        slot = checked_source_root_slot(name.not_nil!, true, [] of String)
        return nil unless slot && unary_source_generic?(slot.not_nil!)
        constructor = ProjectHirSourceRootTypeKey.new(@nominal, slot.not_nil!)
        ProjectHirApplicationTypeKey.new(constructor, argument.not_nil!)
      end
    end

    private def normalize_static_array(
      tree : SyntaxTree,
      element_ref : NodeRef,
      length_ref : NodeRef,
      depth : Int32,
    ) : ProjectHirStaticArrayTypeKey?
      return nil unless unshadowed_static_array?
      element = normalize_type(tree, element_ref, depth + 1)
      length = static_array_length(tree, length_ref)
      return nil unless element && length
      ProjectHirStaticArrayTypeKey.new(element.not_nil!, length.not_nil!)
    end

    # A non-type generic argument is admitted only when the checked literal
    # payload itself supplies a positive Int32 value.
    private def static_array_length(tree : SyntaxTree, ref : NodeRef) : Int32?
      node = tree.resolve(ref)
      return nil unless node.kind.number_literal? && node.children.empty?
      length = node.integer_literal.try(&.int32_value)
      length if length && length > 0
    end

    private def resolve_root_name(name : String) : ProjectHirTypeKey?
      if intrinsic_name?(name)
        return nil unless intrinsic_name_clear?(name)
        return nil if name.in?("Array", "StaticArray")
        return ProjectHirPrimitiveTypeKey.new(ProjectHirPrimitiveType.parse(name))
      end
      return nil if name == "Object"

      slot = checked_source_root_slot(name, false, [] of String)
      slot.try { |value| ProjectHirSourceRootTypeKey.new(@nominal, value) }
    end

    private def valid_type?(key : ProjectHirTypeKey, depth : Int32) : Bool
      return false if depth > MAX_TYPE_DEPTH
      case key
      when ProjectHirPrimitiveTypeKey
        return false unless key.class == ProjectHirPrimitiveTypeKey
        case key.kind
        when .int32?
          intrinsic_name_clear?("Int32")
        when .bool?
          intrinsic_name_clear?("Bool")
        when .u_int8?
          intrinsic_name_clear?("UInt8")
        else
          false
        end
      when ProjectHirSourceRootTypeKey
        return false unless key.class == ProjectHirSourceRootTypeKey && key.belongs_to?(@nominal)
        slot = checked_source_root_slot(key.printable_name, false, [] of String)
        !!slot && key.identifies?(slot.not_nil!)
      when ProjectHirApplicationTypeKey
        return false unless key.class == ProjectHirApplicationTypeKey
        constructor = key.constructor
        constructor_valid = case constructor
                            when ProjectHirBuiltinTypeConstructor
                              constructor.array? && unshadowed_array?
                            when ProjectHirSourceRootTypeKey
                              if constructor.class == ProjectHirSourceRootTypeKey && constructor.belongs_to?(@nominal)
                                slot = checked_source_root_slot(constructor.printable_name, true, [] of String)
                                !!slot && unary_source_generic?(slot.not_nil!) && constructor.identifies?(slot.not_nil!)
                              else
                                false
                              end
                            else
                              false
                            end
        constructor_valid && valid_type?(key.argument, depth + 1)
      when ProjectHirStaticArrayTypeKey
        key.class == ProjectHirStaticArrayTypeKey && key.length > 0 && unshadowed_static_array? &&
          valid_type?(key.element, depth + 1)
      else
        false
      end
    end

    private def source_class_subtype?(
      actual : ProjectHirSourceRootTypeKey,
      expected : ProjectHirSourceRootTypeKey,
    ) : Bool
      return false unless actual.belongs_to?(@nominal) && expected.belongs_to?(@nominal)
      expected_slot = checked_source_root_slot(expected.printable_name, false, [] of String)
      return false unless expected_slot && expected.identifies?(expected_slot.not_nil!)

      current_name = actual.printable_name
      visited = [] of String
      MAX_ANCESTRY_DEPTH.times do
        return true if current_name == expected.printable_name
        return false if visited.includes?(current_name)
        visited << current_name
        current = checked_source_root_slot(current_name, false, [] of String)
        return false unless current && current.not_nil!.kind.class?
        parent_name = source_superclass_name(current.not_nil!)
        return false unless parent_name
        current_name = parent_name.not_nil!
      end
      false
    end

    # Resolve a root class or struct through its exact source contribution.
    # An explicit-parent footprint is ignored only after that exact parent has
    # itself passed the same source and ancestry checks.
    private def checked_source_root_slot(
      name : String,
      allow_generic : Bool,
      ancestry : Array(String),
    ) : ProjectNominalSlotView?
      return nil unless ready_source? && !name.empty? && !intrinsic_name?(name) && name != "Object"
      return nil if ancestry.size >= MAX_ANCESTRY_DEPTH || ancestry.includes?(name)

      slot = @nominal.root_slot_named(name)
      return nil unless slot && slot.not_nil!.kind.in?(NominalKind::Class, NominalKind::Struct)
      return nil unless slot.not_nil!.contribution_count == 1
      parent = @nominal.parent_slot(slot.not_nil!)
      return nil unless parent && @nominal.root_namespace?(parent.not_nil!.namespace_ref)

      contribution = slot.not_nil!.contributions.first
      events = @nominal.source_declaration_events.select { |event| event.source_ref == contribution.declaration_ref }
      return nil unless events.size == 1
      event = events.first
      return nil unless event.lexical_owner_ref.nil? && event.name == name && event.visibility.public?
      expected_kind = slot.not_nil!.kind.struct? ? ProjectDeclarationKind::Struct : ProjectDeclarationKind::Class
      return nil unless event.declaration_kind == expected_kind && event.syntax_kind.class_def?
      same_name_nominals = @nominal.source_declaration_events.select do |candidate|
        candidate.lexical_owner_ref.nil? && candidate.name == name && candidate.declaration_kind.in?(
          ProjectDeclarationKind::Class,
          ProjectDeclarationKind::Struct,
          ProjectDeclarationKind::Module,
          ProjectDeclarationKind::Enum
        )
      end
      return nil if same_name_nominals.any? do |candidate|
                      candidate_slot = @nominal.slot_for_declaration(candidate.source_ref)
                      !candidate_slot || candidate_slot.not_nil!.id != slot.not_nil!.id
                    end

      handle = @sources.handle(event.source_ref)
      tree = @sources.tree_for(event.source_ref.unit_key)
      declaration = @sources.resolve(handle)
      return nil unless declaration.kind.class_def? && declaration.is_struct == slot.not_nil!.kind.struct? &&
                        declaration.is_abstract == slot.not_nil!.is_abstract
      return nil unless source_declaration_name?(tree, event, contribution, name)
      return nil unless source_generic_header?(tree, event, slot.not_nil!)
      generic = slot.not_nil!.generic_header
      return nil if generic && !allow_generic
      return nil if allow_generic && !generic
      if allow_generic
        return nil unless unary_source_generic?(slot.not_nil!)
      end

      explicit_parent, parent_name = source_superclass_info(declaration, tree)
      return nil if explicit_parent && !parent_name
      return nil if parent_name == name
      if parent_name
        checked_parent = checked_source_root_slot(parent_name.not_nil!, false, ancestry + [name])
        return nil unless checked_parent && checked_parent.not_nil!.kind.class?
      end
      return nil unless root_footprints_cleared?(name, event.source_ref, explicit_parent)
      slot
    rescue ArgumentError | IndexError | TypeCastError
      nil
    end

    private def source_declaration_name?(
      tree : SyntaxTree,
      event : ProjectNominalSourceDeclarationEvent,
      contribution : ProjectNominalContribution,
      expected_name : String,
    ) : Bool
      path_ref = event.name_path_ref
      return false unless path_ref && path_ref.not_nil! == contribution.name_path_ref
      path = tree.resolve(path_ref.not_nil!.node_ref)
      single_path_name(tree, path) == expected_name
    end

    private def source_generic_header?(
      tree : SyntaxTree,
      event : ProjectNominalSourceDeclarationEvent,
      slot : ProjectNominalSlotView,
    ) : Bool
      generic = slot.generic_header
      ref = event.generic_parameter_list_ref
      return generic.nil? && ref.nil? unless generic || ref
      return false unless generic && ref && generic.not_nil!.source_ref == ref.not_nil!
      header = tree.resolve(ref.not_nil!.node_ref)
      return false unless header.kind.type_parameter_list? && header.children.size == generic.not_nil!.type_parameter_names.size
      names = header.children.compact_map { |child_ref| tree.resolve(child_ref).name }
      names.size == header.children.size && names == generic.not_nil!.type_parameter_names
    end

    private def unary_source_generic?(slot : ProjectNominalSlotView) : Bool
      slot.generic_header.try(&.type_parameter_names.size) == 1
    end

    private def source_superclass_name(slot : ProjectNominalSlotView) : String?
      contribution = slot.contributions.first?
      return nil unless contribution
      event = @nominal.source_declaration_events.find { |item| item.source_ref == contribution.declaration_ref }
      return nil unless event
      tree = @sources.tree_for(event.source_ref.unit_key)
      declaration = @sources.resolve(@sources.handle(event.source_ref))
      source_superclass_info(declaration, tree)[1]
    end

    private def source_superclass_info(declaration : SyntaxNode, tree : SyntaxTree) : Tuple(Bool, String?)
      return {false, nil} unless declaration.kind.class_def?
      middle = declaration.children[1...-1]
      parent_refs = middle.select { |ref| tree.resolve(ref).kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType) }
      return {false, nil} if parent_refs.empty?
      return {true, nil} unless parent_refs.size == 1
      {true, single_path_name(tree, tree.resolve(parent_refs.first))}
    end

    private def single_path_name(tree : SyntaxTree, path : SyntaxNode) : String?
      return nil unless path.kind.path? && path.children.size == 1 && path.value.nil?
      segment = tree.resolve(path.children.first)
      return nil unless segment.kind.path_segment? && segment.children.empty?
      segment.name
    end

    private def root_footprints_cleared?(
      name : String,
      source_ref : ProjectNominalNodeRef,
      allow_own_parent_footprint : Bool,
    ) : Bool
      footprints = root_name_footprints(name)
      return true if footprints.empty?
      return false unless allow_own_parent_footprint && footprints.size == 1
      footprint = footprints.first
      footprint.reason.implicit_semantic_parent_lookup? &&
        footprint.source_ref == source_ref &&
        footprint.parent_slot_id == @nominal.root_namespace_ref.id &&
        !footprint.all_names && footprint.candidate_names == [name]
    end

    private def intrinsic_name_clear?(name : String) : Bool
      @nominal.root_slot_named(name).nil? && root_name_footprints(name).empty?
    end

    private def intrinsic_name?(name : String) : Bool
      name.in?("Array", "StaticArray", "Int32", "Bool", "UInt8")
    end

    private def root_name_footprints(name : String) : Array(ProjectNominalUncertaintyFootprint)
      root_id = @nominal.root_namespace_ref.id
      @nominal.footprints.select(&.could_affect?(root_id, name))
    end

    private def root_unit_key : SourceUnitKey?
      keys = @sources.parse_keys
      keys.size == 1 ? keys.first? : nil
    end

    def ready_source? : Bool
      return false unless @covered
      return false if @nominal.root_slot_named("Object") || !root_name_footprints("Object").empty?
      unit = root_unit_key
      unit ? @sources.tree_for(unit).language_profile.experimental_adamas? : false
    rescue ArgumentError | IndexError | TypeCastError
      false
    end
  end
end
