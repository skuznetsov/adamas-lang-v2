module AdamasV2
  private struct NominalBodyAssignmentFact
    getter member : SyntaxNode
    getter target : SyntaxNode?

    def initialize(@member : SyntaxNode, @target : SyntaxNode?)
    end
  end

  private struct MethodParameterFact
    getter node : SyntaxNode
    getter restriction : SyntaxNode?
    getter default : SyntaxNode?
    getter splat : Bool

    def initialize(@node : SyntaxNode, @restriction : SyntaxNode?, @default : SyntaxNode?, @splat : Bool = false)
    end

    def has_default? : Bool
      !@default.nil?
    end

    def untyped? : Bool
      @node.kind.method_parameter? && @restriction.nil?
    end

    def splat? : Bool
      @splat
    end
  end

  private class SyntaxNodeShapeInput
    getter revision : SourceRevision
    getter node : SyntaxNode

    @children : Array(SyntaxNode)
    @nominal_body_members : Array(SyntaxNode)
    @nominal_body_assignments : Array(NominalBodyAssignmentFact)
    @method_parameters : Array(MethodParameterFact)
    getter if_chain_source_member : IfChainSourceMember?

    def initialize(
      @revision : SourceRevision,
      @node : SyntaxNode,
      children : Array(SyntaxNode),
      nominal_body_members : Array(SyntaxNode),
      nominal_body_assignments : Array(NominalBodyAssignmentFact) = [] of NominalBodyAssignmentFact,
      method_parameters : Array(MethodParameterFact) = [] of MethodParameterFact,
      @if_chain_source_member : IfChainSourceMember? = nil,
    )
      @children = children.dup
      @nominal_body_members = nominal_body_members.dup
      @nominal_body_assignments = nominal_body_assignments.dup
      @method_parameters = method_parameters.dup
    end

    # These defensive copies can be mutated without changing the stored inputs.
    def children : Array(SyntaxNode)
      @children.dup
    end

    def nominal_body_members : Array(SyntaxNode)
      @nominal_body_members.dup
    end

    def nominal_body_assignments : Array(NominalBodyAssignmentFact)
      @nominal_body_assignments.dup
    end

    def method_parameters : Array(MethodParameterFact)
      @method_parameters.dup
    end
  end

  private struct SyntaxNodeShapeFacts
    getter no_payload : Bool
    getter no_declaration_metadata : Bool
    getter no_call_metadata : Bool

    def initialize(node : SyntaxNode)
      @no_payload = node.name.nil? && node.value.nil? && node.integer_literal.nil? && node.float_literal.nil?
      @no_declaration_metadata = !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil?
      @no_call_metadata = node.call_form.nil? && node.name_span.nil? && @no_declaration_metadata
    end
  end
end
