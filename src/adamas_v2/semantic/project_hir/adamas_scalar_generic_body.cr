require "./project_hir_type_unifier"
require "../project_callable_candidate_catalog"

module AdamasV2
  # Declaration checking is deliberately independent of the consumer's
  # primitive bindings. Only the expression's own syntax can supply a rigid
  # actual. A successful call still requires a checked executable callee.
  private class AdamasScalarGenericBody
    MAX_EXPRESSION_DEPTH = 64

    record Issue, node : ProjectHirNodeHandle, message : String, unsupported : Bool = false

    class Edge
      getter application : ProjectHirFormalApplicable

      def initialize(@application : ProjectHirFormalApplicable, @arguments : Array(ProjectHirTypeKey))
      end

      def accepts?(demand : Array(ProjectCallableScalarType), bindings : Array(ProjectCallableScalarType)) : Bool
        demand.size == @arguments.size && @arguments.each_with_index.all? do |argument, i|
          case argument
          when ProjectHirForallTypeVariableKey
            demand[i] == bindings[argument.position]?
          when ProjectHirPrimitiveTypeKey
            (argument.kind.int32? && demand[i].int32?) || (argument.kind.bool? && demand[i].bool?)
          else
            false
          end
        end
      end
    end

    class Checked
      getter formal_count : Int32

      def initialize(@formal_count : Int32, @edges : Hash(ProjectNominalNodeRef, Edge))
      end

      def edge(site : ProjectDeclarationCallSite) : Edge?
        edge = @edges[site.source_ref]?
        edge if edge && edge.application.call_site.same?(site)
      end

      def calls : Array(ProjectHirFormalApplicable)
        @edges.values.map(&.application)
      end
    end

    @catalog : ProjectCallableCandidateCatalog
    @sources : ProjectHirSourceSnapshot
    @templates : Hash(ProjectNominalNodeRef, ProjectCallableCandidateTemplate)

    def initialize(@index : ProjectCallableIndex)
      @sources = @index.sources
      @catalog = ProjectCallableCandidateCatalog.from_index(@index)
      @templates = @catalog.templates.to_h { |candidate| {candidate.event.source_ref, candidate} }
      @checked = {} of ProjectNominalNodeRef => (Checked | Issue)
    end

    def check(declaration : ProjectHirNodeHandle) : Checked | Issue
      @sources.resolve(declaration)
      @checked[declaration.source_ref] ||= check_declaration(declaration)
    end

    # Traverse symbolic declarations without requiring an instance. Use
    # an explicit stack so a long unused chain cannot overflow the host.
    def self.cycle_issue(bodies : Hash(ProjectNominalNodeRef, Checked)) : Issue?
      done = Set(ProjectNominalNodeRef).new
      active = Set(ProjectNominalNodeRef).new
      bodies.each do |root, body|
        next if done.includes?(root)
        active << root
        stack = [{root, body.calls.reverse!}]
        until stack.empty?
          owner, remaining = stack.last
          unless call = remaining.pop?
            stack.pop
            active.delete(owner)
            done << owner
            next
          end
          target = call.candidate_declaration_ref
          next if done.includes?(target)
          site = call.call_site
          unless active.add?(target)
            return Issue.new(site.call, "recursive generic call '#{site.name}' is outside the scalar profile", true)
          end
          callee = bodies[target]?
          return Issue.new(site.call, "missing checked generic declaration for '#{site.name}'", true) unless callee
          stack << {target, callee.calls.reverse!}
        end
      end
      nil
    end

    private def scalar_shape(event : ProjectDeclarationEvent) : ProjectHirFormalShape?
      proof = @index.private_signature(event).as?(ProjectHirPrivateGenericSignature)
      proof.try(&.shape) || ProjectHirFormalShape.from_callable_type_formals(event, @sources)
    end

    private def check_declaration(declaration : ProjectHirNodeHandle) : Checked | Issue
      template = @templates[declaration.source_ref]?
      return Issue.new(declaration, "unknown generic declaration", true) unless template
      event = template.event
      body = template.body
      signature = template.signature
      shape = scalar_shape(event)
      unless body && signature && shape && (result_position = shape.result_position)
        return Issue.new(signature || declaration, "'#{event.name}' requires a scalar generic signature with bare type parameters and a result formal", true)
      end
      tree = @sources.tree_for(event.source_ref.unit_key)
      variables = shape.forall_variables
      parameters = {} of String => ProjectHirForallTypeVariableKey
      parts = @sources.resolve(signature).children
      shape.parameter_positions.each_with_index do |position, i|
        name = tree.resolve(parts[i]).name
        return Issue.new(signature, "expected distinct named generic parameters") unless name && !parameters.has_key?(name)
        parameters[name] = variables[position]
      end

      expression = only_child(tree, @sources.resolve(body))
      expression = only_child(tree, expression) if expression && expression.kind.expressions?
      expression = only_child(tree, expression) if expression && expression.kind.return?
      return Issue.new(body, "explicit scalar generic body requires one result expression") unless expression
      handle = @sources.handle(event.source_ref.unit_key, tree, expression.ref)
      edges = {} of ProjectNominalNodeRef => Edge
      result = type_expression(event, shape, parameters, handle, edges, 0)
      return result if result.is_a?(Issue)
      unless result == variables[result_position]
        message = expression.kind.var? ? "returned parameter does not have the declared result type variable" : "#{event.name} result must have the declared type variable #{shape.formal_name(result_position)}"
        return Issue.new(handle, message)
      end
      Checked.new(variables.size, edges)
    end

    private def type_expression(
      owner : ProjectDeclarationEvent,
      owner_shape : ProjectHirFormalShape,
      parameters : Hash(String, ProjectHirForallTypeVariableKey),
      handle : ProjectHirNodeHandle,
      edges : Hash(ProjectNominalNodeRef, Edge),
      depth : Int32,
    ) : ProjectHirTypeKey | Issue
      return Issue.new(handle, "generic expression depth exceeds #{MAX_EXPRESSION_DEPTH}", true) if depth > MAX_EXPRESSION_DEPTH
      node = @sources.resolve(handle)
      if node.kind.var? && (name = node.name) && node.children.empty?
        return parameters[name]? || Issue.new(handle, "unknown generic parameter '#{name}'")
      end
      # Use the same checked literal payload as scalar lowering. Primitive
      # authority remains an obligation of the concrete consumer.
      if node.kind.bool_literal?
        return ProjectHirPrimitiveTypeKey.new(ProjectHirPrimitiveType::Bool)
      end
      if node.kind.number_literal?
        if node.integer_literal.try(&.int32_value)
          return ProjectHirPrimitiveTypeKey.new(ProjectHirPrimitiveType::Int32)
        end
        return Issue.new(handle, "scalar generic calls require an Int32 or Bool literal here", true)
      end

      site = @index.call_site_for_call(handle) if node.kind.call? && node.call_form.try(&.parenthesized_direct?)
      unless site && site.enclosing_callable.try(&.source_ref) == owner.source_ref && site.scope.non_declaration_scan?
        return Issue.new(handle, "generic result requires a parameter or a direct generic call", true)
      end
      query = @catalog.query(site)
      unless query.is_a?(ProjectCallableCandidateCatalogProvisional) && query.candidate_templates.size == 1
        return Issue.new(handle, "generic call '#{node.name}' requires a single candidate", true)
      end
      candidate = query.candidate_templates.first
      callee = candidate.event
      if callee.source_ref == owner.source_ref
        return Issue.new(handle, "recursive generic call '#{callee.name}' is outside the scalar profile", true)
      end
      shape = scalar_shape(callee)
      unless callee.source_ref.unit_key == owner.source_ref.unit_key && shape && (result_position = shape.result_position)
        return Issue.new(handle, "expected a scalar generic candidate for '#{callee.name}'", true)
      end
      arguments = [] of ProjectHirTypeKey
      site.call_children.each do |child|
        argument = type_expression(owner, owner_shape, parameters, child, edges, depth + 1)
        return argument if argument.is_a?(Issue)
        arguments << argument
      end

      case match = ProjectHirTypeUnifier.match_formals(@index, site, candidate, arguments, @sources)
      when ProjectHirFormalApplicable
        edges[site.source_ref] = Edge.new(match, arguments)
        match.type_bindings[result_position].argument
      when ProjectHirFormalNotApplicable
        if (conflict = match.conflicting_argument) && (i = site.call_children.index(conflict))
          positions = shape.parameter_positions
          position = positions[i]
          first = positions.index(position).not_nil!
          expected = describe(match.literal_target || arguments[first], owner, owner_shape)
          actual = describe(arguments[i], owner, owner_shape)
          return Issue.new(conflict, "#{owner.name}: #{callee.name}.#{shape.formal_name(position)} requires #{expected}, got #{actual}")
        end
        Issue.new(handle, "#{owner.name}: generic call '#{callee.name}' has incompatible arguments")
      else
        Issue.new(handle, "#{owner.name}: unresolved generic call '#{callee.name}'", true)
      end
    end

    private def describe(key : ProjectHirTypeKey, owner : ProjectDeclarationEvent, shape : ProjectHirFormalShape) : String
      if key.is_a?(ProjectHirForallTypeVariableKey)
        "#{owner.name}.#{shape.formal_name(key.position)}"
      else
        key.as(ProjectHirPrimitiveTypeKey).kind.to_s
      end
    end

    private def only_child(tree : SyntaxTree, node : SyntaxNode) : SyntaxNode?
      children = node.children
      tree.resolve(children.first) if children.size == 1
    end
  end
end
