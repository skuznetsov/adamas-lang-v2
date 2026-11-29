require "./project_hir_typed_call_types"
require "../../frontend/callable_type_formals"

module AdamasV2
  # A scalar signature uses declaration-owned formals and positional inputs.
  # The matcher consumes these positions without reading signature syntax.
  class ProjectHirFormalShape
    private def initialize(
      @forall_variables : Array(ProjectHirForallTypeVariableKey),
      @parameter_positions : Array(Int32),
    )
    end

    def forall_variables : Array(ProjectHirForallTypeVariableKey)
      @forall_variables.dup
    end

    def parameter_positions : Array(Int32)
      @parameter_positions.dup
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
      signature_handle = event.signature
      return nil unless signature_handle && event.generic_callable? && signature_handle.source_ref.unit_key == event.source_ref.unit_key

      tree = sources.tree_for(event.source_ref.unit_key)
      signature = sources.resolve(signature_handle)
      formals = owned_formals(event, sources, tree, signature)
      return nil unless formals

      names = formals.compact_map(&.name)
      return nil unless names.size == formals.size && names.none?(&.empty?) && names.uniq.size == names.size
      parameters = signature.children
      if event.callable_forall_list
        parameters.pop
        return nil if parameters.empty?
        last = tree.resolve(parameters.last)
        unless last.kind.method_parameter?
          return nil unless type_syntax_node?(last.kind)
          parameters.pop
        end
      else
        result_name = CallableTypeFormals.bare_name(tree, tree.resolve(parameters.pop))
        return nil unless result_name && names.includes?(result_name)
      end

      positions = restriction_positions(tree, parameters, names)
      return nil unless positions && !positions.empty?

      variables = names.each_index.map do |position|
        ProjectHirForallTypeVariableKey.new(event.source_ref, position.to_i32)
      end.to_a
      new(variables, positions)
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

    private def self.restriction_positions(
      tree : SyntaxTree,
      parameter_refs : Array(NodeRef),
      names : Array(String),
    ) : Array(Int32)?
      positions = [] of Int32
      parameter_refs.each do |ref|
        parameter = tree.resolve(ref)
        return nil unless parameter.kind.method_parameter? && parameter.children.size == 1 && parameter.external_parameter_name.nil?
        restriction = tree.resolve(parameter.children.first)
        name = CallableTypeFormals.bare_name(tree, restriction)
        return nil unless name
        position = names.index(name.not_nil!)
        return nil unless position
        positions << position.not_nil!.to_i32
      end
      positions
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
