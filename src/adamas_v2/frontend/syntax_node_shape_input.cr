module AdamasV2
  private struct NominalBodyAssignmentFact
    getter member : SyntaxNode
    getter target : SyntaxNode?

    def initialize(@member : SyntaxNode, @target : SyntaxNode?)
    end
  end

  private class SyntaxNodeShapeInput
    getter revision : SourceRevision
    getter node : SyntaxNode

    @children : Array(SyntaxNode)
    @nominal_body_members : Array(SyntaxNode)
    @nominal_body_assignments : Array(NominalBodyAssignmentFact)

    def initialize(
      @revision : SourceRevision,
      @node : SyntaxNode,
      children : Array(SyntaxNode),
      nominal_body_members : Array(SyntaxNode),
      nominal_body_assignments : Array(NominalBodyAssignmentFact) = [] of NominalBodyAssignmentFact,
    )
      @children = children.dup
      @nominal_body_members = nominal_body_members.dup
      @nominal_body_assignments = nominal_body_assignments.dup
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
  end

  private struct SyntaxNodeShapeFacts
    getter no_payload : Bool
    getter no_declaration_metadata : Bool
    getter no_call_metadata : Bool

    def initialize(node : SyntaxNode)
      @no_payload = node.name.nil? && node.value.nil? && node.integer_literal.nil?
      @no_declaration_metadata = !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil?
      @no_call_metadata = node.call_form.nil? && node.name_span.nil? && @no_declaration_metadata
    end
  end
end
