require "./project_hir_formal_shape"

module AdamasV2
  record ProjectHirPrivateSignatureIssue,
    declaration : ProjectHirNodeHandle, source : ProjectHirNodeHandle, message : String

  # Declaration evidence is independent of the set of consumers. The index
  # owns it for one capture and the unifier creates fresh bindings per use.
  class ProjectHirPrivateGenericSignature
    alias Result = ProjectHirPrivateGenericSignature | ProjectHirPrivateSignatureIssue

    getter declaration, parameter, body, expression, shape

    private def initialize(@declaration : ProjectHirNodeHandle, @parameter : ProjectHirNodeHandle,
                           @body : ProjectHirNodeHandle, @expression : ProjectHirNodeHandle)
      @shape = ProjectHirFormalShape.private_forwarder(@declaration)
    end

    # Syntax selection only. A visibility wrapper is never itself proof of
    # a valid signature, root ownership or applicability.
    def self.candidate_definition(tree : SyntaxTree, wrapper : SyntaxNode) : SyntaxNode?
      return unless tree.language_profile.experimental_adamas? && wrapper.kind.visibility_modifier? &&
                    wrapper.visibility.try(&.private?) && wrapper.children.size == 1
      definition = tree.resolve(wrapper.children.first)
      return unless definition.kind.method_def? && definition.children.size == 2 && !definition.visibility &&
                    !definition.is_abstract && !definition.path_is_absolute
      signature = tree.resolve(definition.children.first)
      return unless signature.kind.method_signature?
      return unless signature.children.any? do |ref|
                      param = tree.resolve(ref)
                      param.kind.method_parameter? && (param.children.empty? || tree.resolve(param.children.first).kind.parameter_default?)
                    end
      definition
    end

    def self.root_candidates(tree : SyntaxTree) : Array(SyntaxNode)
      return [] of SyntaxNode unless tree.language_profile.experimental_adamas?
      root = tree.resolve(tree.root)
      statements = root.kind.expressions? ? root.children : [root.ref]
      statements.compact_map { |ref| candidate_definition(tree, tree.resolve(ref)) }
    end

    def self.capture(sources : ProjectHirSourceSnapshot, events : Hash(ProjectNominalNodeRef, ProjectDeclarationEvent))
      results = {} of ProjectNominalNodeRef => Result
      keys = sources.parse_keys
      return results unless keys.size == 1 && !sources.adamas_modules?
      key = keys.first
      tree = sources.tree_for(key)
      root_candidates(tree).each do |definition|
        declaration = sources.handle(key, tree, definition.ref)
        event = events[declaration.source_ref]?
        next unless event && event.declaration_kind.method? && event.visibility.private? && event.callable_owner_category.root? &&
                    !event.lexical_owner && event.receiver_category.none? && !event.receiver && !event.generic_callable? &&
                    !event.generic_parameter_list && event.signature.try(&.source_ref) == sources.handle(key, tree, definition.children.first).source_ref
        results[declaration.source_ref] = infer(sources, tree, definition, declaration)
      end
      results
    end

    private def self.infer(sources, tree, definition, declaration) : Result
      unit = declaration.source_ref.unit_key
      signature = tree.resolve(definition.children.first)
      parameter = tree.resolve(signature.children.first)
      name = parameter.name
      unless signature.children.size == 1 && parameter.kind.method_parameter? && parameter.children.empty? &&
             !parameter.external_parameter_name && !parameter.value && name && !name.empty? && name != "_"
        return ProjectHirPrivateSignatureIssue.new(declaration, sources.handle(unit, tree, signature.ref),
          "private signature inference requires one plain parameter. Add explicit type annotations.")
      end

      body = tree.resolve(definition.children.last)
      expression = body.children.first?.try { |ref| tree.resolve(ref) }
      if expression && expression.kind.return? && expression.children.size == 1
        expression = tree.resolve(expression.children.first)
      end
      unless body.kind.method_body? && body.children.size == 1 && expression && expression.kind.var? &&
             expression.children.empty? && expression.name == name
        return ProjectHirPrivateSignatureIssue.new(declaration, sources.handle(unit, tree, body.ref),
          "private signature inference requires returning the parameter directly. Add explicit type annotations.")
      end
      new(declaration, sources.handle(unit, tree, parameter.ref), sources.handle(unit, tree, body.ref),
        sources.handle(unit, tree, expression.ref))
    end
  end
end
