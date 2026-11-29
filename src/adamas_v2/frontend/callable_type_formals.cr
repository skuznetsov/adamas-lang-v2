module AdamasV2
  # Ordered type-formal names owned by a validated method signature. Crystal
  # owns them in a trailing forall list, and Adamas owns them in input types.
  module CallableTypeFormals
    def self.inline_binder?(parameter : SyntaxNode) : Bool
      parameter.kind.method_parameter? && parameter.value == "type"
    end

    def self.refs(tree : SyntaxTree, signature : SyntaxNode) : Array(NodeRef)
      return [] of NodeRef unless signature.kind.method_signature?
      if (last = signature.children.last?) && (list = tree.resolve(last)).kind.forall_type_parameter_list?
        return list.children
      end

      refs = [] of NodeRef
      return refs unless tree.language_profile.experimental_adamas?
      signature.children.each do |ref|
        parameter = tree.resolve(ref)
        next unless parameter.kind.method_parameter? && (restriction = parameter.children.first?)
        uses = AdamasGenericHeader.input_uses(tree.resolve(restriction), inline_binder?(parameter)) do |type_ref|
          tree.resolve(type_ref)
        end
        next unless uses
        uses.each { |segment, binder| refs << segment.ref if binder }
      end
      refs
    end

    def self.bare_name(tree : SyntaxTree, type : SyntaxNode) : String?
      bare_segment(type) { |ref| tree.resolve(ref) }.try(&.name)
    end

    def self.bare_segment(type : SyntaxNode, &resolve : NodeRef -> SyntaxNode) : SyntaxNode?
      return nil unless type.kind.path? && !type.path_is_absolute && type.children.size == 1
      segment = yield(type.children.first)
      segment if segment.kind.path_segment? && segment.children.empty? && segment.name
    end
  end
end
