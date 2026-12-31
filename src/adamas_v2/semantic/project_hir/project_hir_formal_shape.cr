require "./project_hir_local_types"

module AdamasV2
  record ProjectHirNamedBound, clause : ProjectHirNodeHandle, position : Int32

  struct ProjectHirFormalRestriction
    getter formal_position : Int32
    getter array_depth : Int32

    # A unary callback consumes formal_position and produces callback_result.
    getter callback_result : Int32?

    def initialize(@formal_position : Int32, @array_depth : Int32, @callback_result : Int32? = nil)
    end
  end

  # Each admitted positional restriction is a declaration-owned formal,
  # optionally wrapped in unary invariant Arrays in the local Adamas lane.
  class ProjectHirFormalShape
    getter named_bound : ProjectHirNamedBound?
    getter result_position : Int32?
    getter result_array_depth : Int32

    private def initialize(
      @forall_variables : Array(ProjectHirForallTypeVariableKey),
      @formal_names : Array(String),
      @restrictions : Array(ProjectHirFormalRestriction),
      @result_position : Int32?,
      @result_array_depth : Int32,
      @named_bound : ProjectHirNamedBound?,
    )
    end

    def forall_variables : Array(ProjectHirForallTypeVariableKey)
      @forall_variables.dup
    end

    def parameter_positions : Array(Int32)
      @restrictions.map(&.formal_position)
    end

    def restrictions : Array(ProjectHirFormalRestriction)
      @restrictions.dup
    end

    def formal_name(position : Int32) : String
      @formal_names[position]
    end

    # The inferred name is for diagnostics only. No lexical name lookup or
    # synthetic type syntax participates in the identity of this formal.
    def self.private_forwarder(declaration : ProjectHirNodeHandle) : self
      variable = ProjectHirForallTypeVariableKey.new(declaration.source_ref, 0)
      new([variable], ["T"], [ProjectHirFormalRestriction.new(0, 0)], 0, 0, nil)
    end

    def self.from_crystal_forall(
      event : ProjectDeclarationEvent,
      sources : ProjectHirSourceSnapshot,
    ) : self?
      from_callable_type_formals(event, sources) if event.callable_forall_list
    end

    def self.from_callable_type_formals(
      event : ProjectDeclarationEvent,
      sources : ProjectHirSourceSnapshot,
    ) : self?
      build(event, sources, nil)
    end

    def self.from_adamas_local(
      event : ProjectDeclarationEvent,
      sources : ProjectHirSourceSnapshot,
      types : ProjectHirLocalTypes,
    ) : self?
      return nil if event.callable_forall_list ||
                    !sources.tree_for(event.source_ref.unit_key).language_profile.experimental_adamas?
      build(event, sources, types)
    end

    private def self.build(
      event : ProjectDeclarationEvent,
      sources : ProjectHirSourceSnapshot,
      local_types : ProjectHirLocalTypes?,
    ) : self?
      signature_handle = event.signature
      return nil unless signature_handle && event.generic_callable? && signature_handle.source_ref.unit_key == event.source_ref.unit_key

      tree = sources.tree_for(event.source_ref.unit_key)
      signature = sources.resolve(signature_handle)
      formals = owned_formals(event, sources, tree, signature)
      return nil unless formals

      names = formals.compact_map(&.name)
      return nil unless names.size == formals.size && names.none?(&.empty?) && names.uniq.size == names.size
      return nil if local_types && !names.all? { |name| local_types.formal_name_available?(name) }

      parameters = signature.children
      if tree.resolve(parameters.last).kind.named_constraint?
        # Never project away a bound to obtain a scalar signature.
        return nil unless local_types && !event.callable_forall_list
        clause = tree.resolve(parameters.pop)
        name = CallableTypeFormals.bare_name(tree, tree.resolve(clause.children.first))
        return nil unless name && (position = names.index(name))
        bound = ProjectHirNamedBound.new(sources.handle(event.source_ref.unit_key, tree, clause.ref), position)
      end
      result_position : Int32? = nil
      result_array_depth = 0
      if event.callable_forall_list
        parameters.pop
        return nil if parameters.empty?
        last = tree.resolve(parameters.last)
        unless last.kind.method_parameter?
          return nil unless type_syntax_node?(last.kind)
          parameters.pop
        end
      else
        result = restriction_for(tree, tree.resolve(parameters.pop), names, local_types)
        return nil unless result
        result_position = result.formal_position
        result_array_depth = result.array_depth
      end

      restrictions = positional_restrictions(tree, parameters, names, local_types)
      return nil unless restrictions && !restrictions.empty?

      variables = names.each_index.map do |position|
        ProjectHirForallTypeVariableKey.new(event.source_ref, position.to_i32)
      end.to_a
      new(variables, names, restrictions, result_position, result_array_depth, bound)
    rescue ArgumentError | IndexError
      nil
    end

    # A declaration can own a formal ordinal even when its parameters are
    # outside the positional shapes the scalar matcher admits.
    def self.valid_formal_ordinal?(
      event : ProjectDeclarationEvent,
      sources : ProjectHirSourceSnapshot,
      position : Int32,
    ) : Bool
      signature_handle = event.signature
      return false unless position >= 0 && signature_handle && event.generic_callable? &&
                          signature_handle.source_ref.unit_key == event.source_ref.unit_key

      tree = sources.tree_for(event.source_ref.unit_key)
      signature = sources.resolve(signature_handle)
      formals = owned_formals(event, sources, tree, signature)
      !formals.nil? && position < formals.size
    rescue ArgumentError | IndexError
      false
    end

    private def self.positional_restrictions(
      tree : SyntaxTree,
      parameter_refs : Array(NodeRef),
      names : Array(String),
      local_types : ProjectHirLocalTypes?,
    ) : Array(ProjectHirFormalRestriction)?
      restrictions = [] of ProjectHirFormalRestriction
      parameter_refs.each do |ref|
        parameter = tree.resolve(ref)
        return nil unless parameter.kind.method_parameter? && parameter.children.size == 1 && parameter.external_parameter_name.nil?
        type = tree.resolve(parameter.children.first)
        if type.kind.proc_type? && local_types
          inputs = tree.resolve(type.children.first)
          return nil unless type.children.size == 2 && inputs.kind.proc_type_inputs? && inputs.children.size == 1
          input = restriction_for(tree, tree.resolve(inputs.children.first), names, nil)
          output = restriction_for(tree, tree.resolve(type.children.last), names, nil)
          return nil unless input && output
          restrictions << ProjectHirFormalRestriction.new(input.formal_position, 0, output.formal_position)
          next
        end
        restriction = restriction_for(tree, type, names, local_types)
        return nil unless restriction
        restrictions << restriction
      end
      restrictions
    end

    private def self.restriction_for(
      tree : SyntaxTree, type : SyntaxNode, names : Array(String), local_types : ProjectHirLocalTypes?,
    ) : ProjectHirFormalRestriction?
      depth = 0
      while type.kind.generic_type?
        return nil unless local_types.try(&.unshadowed_array?) && type.children.size == 2
        base = tree.resolve(type.children.first)
        return nil unless base.value.nil? && CallableTypeFormals.bare_name(tree, base) == "Array"
        depth += 1
        return nil if depth > ProjectHirLocalTypes::MAX_TYPE_DEPTH
        type = tree.resolve(type.children.last)
      end
      name = CallableTypeFormals.bare_name(tree, type)
      position = names.index(name) if name
      ProjectHirFormalRestriction.new(position, depth) if position
    end

    private def self.owned_formals(
      event : ProjectDeclarationEvent,
      sources : ProjectHirSourceSnapshot,
      tree : SyntaxTree,
      signature : SyntaxNode,
    ) : Array(SyntaxNode)?
      return nil unless signature.kind.method_signature?
      last = signature.children.last?
      return nil unless last
      if forall = event.callable_forall_list
        return nil unless forall.source_ref.unit_key == event.source_ref.unit_key &&
                          forall.source_ref.node_ref == last && sources.resolve(forall).kind.forall_type_parameter_list?
      elsif !tree.language_profile.experimental_adamas? || tree.resolve(last).kind.forall_type_parameter_list?
        return nil
      end

      # The sealed tree has already checked each binder marker and its
      # placement. Tie the inventory projection to those exact source refs.
      refs = CallableTypeFormals.refs(tree, signature)
      handles = event.callable_type_formal_refs
      return nil if refs.empty? || refs != handles.map(&.source_ref.node_ref)
      expected_kind = forall ? SyntaxNodeKind::TypeParameter : SyntaxNodeKind::PathSegment
      handles.map do |handle|
        return nil unless handle.source_ref.unit_key == event.source_ref.unit_key
        formal = sources.resolve(handle)
        return nil unless formal.kind == expected_kind && formal.children.empty? && formal.name
        formal
      end
    end

    private def self.type_syntax_node?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType, SyntaxNodeKind::NilableType,
        SyntaxNodeKind::GroupedType, SyntaxNodeKind::UnionType)
    end
  end
end
