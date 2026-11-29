require "./project_hir_typed_call_types"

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
      signature_handle = event.signature
      forall_handle = event.callable_forall_list
      return nil unless signature_handle && forall_handle

      signature = sources.resolve(signature_handle.not_nil!)
      forall_node = sources.resolve(forall_handle.not_nil!)
      return nil unless signature.kind.method_signature? && forall_node.kind.forall_type_parameter_list?
      return nil unless signature.children.last? == forall_handle.not_nil!.source_ref.node_ref
      return nil unless signature_handle.not_nil!.source_ref.unit_key == forall_handle.not_nil!.source_ref.unit_key

      tree = sources.tree_for(signature_handle.not_nil!.source_ref.unit_key)
      forall_children = forall_node.children
      return nil if forall_children.empty?

      names = [] of String
      forall_children.each do |ref|
        parameter = tree.resolve(ref)
        return nil unless parameter.kind.type_parameter? && parameter.name && parameter.children.empty?
        names << parameter.name.not_nil!
      end
      return nil unless names.uniq.size == names.size

      variables = names.each_with_index.map do |_name, position|
        ProjectHirForallTypeVariableKey.new(event.declaration.source_ref, position.to_i32)
      end.to_a

      signature_prefix = signature.children[0...-1]
      parameter_refs = [] of NodeRef
      saw_result = false
      signature_prefix.each_with_index do |ref, position|
        node = tree.resolve(ref)
        if node.kind.method_parameter? && !saw_result
          parameter_refs << ref
        else
          saw_result = true
          return nil unless position == signature_prefix.size - 1 && type_syntax_node?(node.kind)
        end
      end

      parameter_positions = [] of Int32
      parameter_refs.each do |ref|
        parameter = tree.resolve(ref)
        return nil unless parameter.children.size == 1 && parameter.external_parameter_name.nil?
        restriction = tree.resolve(parameter.children.first)
        return nil unless restriction.kind.path? && !restriction.path_is_absolute && restriction.children.size == 1
        segment = tree.resolve(restriction.children.first)
        return nil unless segment.kind.path_segment? && segment.children.empty? && segment.name
        position = names.index(segment.name.not_nil!)
        return nil unless position
        parameter_positions << position.not_nil!.to_i32
      end

      return nil if parameter_positions.empty?
      new(variables, parameter_positions)
    rescue ArgumentError | IndexError
      nil
    end

    private def self.type_syntax_node?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType, SyntaxNodeKind::NilableType,
        SyntaxNodeKind::GroupedType, SyntaxNodeKind::UnionType)
    end
  end
end
