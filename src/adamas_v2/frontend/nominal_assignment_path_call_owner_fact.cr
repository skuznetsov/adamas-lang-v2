module AdamasV2
  # Per-pass structural fact from the current parser tree and source layout:
  # one relative Path receiver call is the exact RHS of a local assignment
  # directly owned by a final nominal body. This checks assignment geometry
  # and ancestry, not call spelling, named-argument occurrence, or whole-tree
  # validity; callers retain those checks and use this only for the bounded
  # Path-call ownership route.
  private struct NominalAssignmentPathCallOwnerFact
    getter call_index : Int32
    getter assignment_index : Int32
    getter target_index : Int32
    getter receiver_index : Int32
    getter nominal_body_index : Int32
    getter nominal_owner_index : Int32

    private def initialize(
      @call_index : Int32,
      @assignment_index : Int32,
      @target_index : Int32,
      @receiver_index : Int32,
      @nominal_body_index : Int32,
      @nominal_owner_index : Int32,
    )
    end

    def self.authenticate(
      nodes : Array(SyntaxNode),
      layout : SyntaxSourceLayout,
      call_index : Int32,
      parents : Array(Int32),
    ) : NominalAssignmentPathCallOwnerFact?
      return nil unless parents.size == nodes.size && valid_index?(call_index, nodes.size)

      call = nodes[call_index]?
      return nil unless call && call.ref.index == call_index.to_i64 && call.kind.call? &&
                        call.call_form.try(&.receiver_parenthesized?) == true && call.children.size >= 1

      receiver_ref = call.children.first?
      return nil unless receiver_ref
      receiver = resolve(nodes, receiver_ref)
      return nil unless receiver && receiver.kind.path? && !receiver.path_is_absolute

      path_children = [] of SyntaxNode
      receiver.children.each do |ref|
        child = resolve(nodes, ref)
        return nil unless child
        path_children << child
      end
      return nil unless layout.valid_constant_path_layout?(receiver, path_children)

      assignment_index = parents[call_index]?
      return nil unless assignment_index && valid_index?(assignment_index, nodes.size)
      assignment = nodes[assignment_index]?
      return nil unless assignment && assignment.ref.index == assignment_index.to_i64 &&
                        assignment.kind.assign? && assignment.children.size == 2 &&
                        assignment.children[1]? == call.ref && parents[call_index]? == assignment_index

      target_ref = assignment.children.first?
      return nil unless target_ref
      target_index = index_for(target_ref, nodes.size)
      return nil unless target_index
      target = nodes[target_index]?
      return nil unless target && target.ref == target_ref && target.kind.var? && target.children.empty?
      target_name = target.name
      return nil unless target_name && target_name != "_" && ContextualNameGrammar.local_binding_name?(target_name) &&
                        layout.valid_identifier_spelling?(target_name, allow_suffix: false) &&
                        layout.span_matches?(target.span, target_name) &&
                        parents[target_index]? == assignment_index &&
                        layout.valid_horizontal_assignment_layout?(assignment.span, target.span, call.span)

      nominal_body_index = parents[assignment_index]?
      return nil unless nominal_body_index && valid_index?(nominal_body_index, nodes.size)
      nominal_body = nodes[nominal_body_index]?
      return nil unless nominal_body && nominal_body.ref.index == nominal_body_index.to_i64 &&
                        nominal_body.kind.nominal_body? &&
                        nominal_body.children.includes?(assignment.ref) &&
                        parents[assignment_index]? == nominal_body_index

      nominal_owner_index = parents[nominal_body_index]?
      return nil unless nominal_owner_index && valid_index?(nominal_owner_index, nodes.size)
      nominal_owner = nodes[nominal_owner_index]?
      return nil unless nominal_owner && nominal_owner.ref.index == nominal_owner_index.to_i64 &&
                        nominal_owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
                        nominal_owner.children.last? == nominal_body.ref &&
                        parents[nominal_body_index]? == nominal_owner_index

      new(call_index, assignment_index, target_index, receiver_ref.index.to_i32,
        nominal_body_index, nominal_owner_index)
    end

    private def self.valid_index?(index : Int32, size : Int32) : Bool
      index >= 0 && index < size
    end

    private def self.index_for(ref : NodeRef, size : Int32) : Int32?
      return nil if ref.index < 0 || ref.index >= size.to_i64
      index = ref.index.to_i32
      index if valid_index?(index, size)
    end

    private def self.resolve(nodes : Array(SyntaxNode), ref : NodeRef) : SyntaxNode?
      index = index_for(ref, nodes.size)
      return nil unless index
      node = nodes[index]?
      node if node && node.ref == ref
    end
  end
end
