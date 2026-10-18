module AdamasV2
  # Per-pass identity evidence for an assignment under one exact chain of
  # Case-arm statement edges rooted in a direct MethodBody. The ordinary Case
  # validator remains authoritative for arm ordering and source geometry; this
  # fact only authenticates the immutable owner corridor used by assignment
  # RHS If membership.
  private struct AssignmentRhsIfCaseArmOwnerFact
    getter method_index : Int32

    private def initialize(@method_index : Int32)
    end

    def self.authenticate(
      nodes : Array(SyntaxNode),
      assignment_index : Int32,
      parents : Array(Int32),
    ) : AssignmentRhsIfCaseArmOwnerFact?
      return nil if assignment_index < 0 || assignment_index >= nodes.size || parents.size != nodes.size
      assignment = nodes[assignment_index]?
      return nil unless assignment && assignment.kind.assign? && assignment.children.size == 2

      current_index = assignment_index
      visited_cases = [] of Int32
      loop do
        arm_body_index = parent_index_of(current_index, nodes, parents)
        return nil unless arm_body_index
        arm_body = nodes[arm_body_index]?
        current = nodes[current_index]?
        return nil unless arm_body && current && arm_body.children.includes?(current.ref)

        case_index = case_for_arm_body(arm_body_index, nodes, parents)
        return nil unless case_index
        case_node = nodes[case_index]?
        return nil unless case_node && case_node.kind.case?
        return nil if visited_cases.includes?(case_index)
        visited_cases << case_index

        outer_index = parent_index_of(case_index, nodes, parents)
        return nil unless outer_index
        outer = nodes[outer_index]?
        return nil unless outer && outer.children.includes?(case_node.ref)

        if outer.kind.when_body? || outer.kind.else_arm?
          # The only recursive edge is another direct statement in an exact
          # Case arm. If/While/callback/visibility wrappers terminate refusal.
          current_index = case_index
          next
        end

        method_body_index = if outer.kind.method_body?
                              return nil unless outer.children.size == 1 && outer.children.first == case_node.ref
                              outer_index
                            elsif outer.kind.expressions?
                              body_index = parent_index_of(outer_index, nodes, parents)
                              body = body_index ? nodes[body_index]? : nil
                              return nil unless body && body.kind.method_body? && body.children.size == 1 &&
                                                body.children.first == outer.ref && outer.children.includes?(case_node.ref)
                              body_index.not_nil!
                            else
                              return nil
                            end

        method_index = parent_index_of(method_body_index, nodes, parents)
        return nil unless method_index
        method = nodes[method_index]?
        method_body = nodes[method_body_index]?
        return nil unless method && method_body && method.kind.method_def? &&
                          method.children.size == 3 && method.children.last == method_body.ref

        return new(method_index)
      end
    end

    private def self.case_for_arm_body(
      arm_body_index : Int32,
      nodes : Array(SyntaxNode),
      parents : Array(Int32),
    ) : Int32?
      arm_body = nodes[arm_body_index]?
      return nil unless arm_body

      if arm_body.kind.when_body?
        when_arm_index = parent_index_of(arm_body_index, nodes, parents)
        when_arm = when_arm_index ? nodes[when_arm_index]? : nil
        return nil unless when_arm && when_arm.kind.when_arm? && when_arm.children.size == 2 &&
                          when_arm.children[1] == arm_body.ref
        case_index = parent_index_of(when_arm_index.not_nil!, nodes, parents)
        case_node = case_index ? nodes[case_index]? : nil
        return nil unless case_node && case_node.kind.case?
        arm_slot = case_node.children.index(when_arm.ref)
        return nil unless arm_slot && arm_slot > 0
        case_index
      elsif arm_body.kind.else_arm?
        case_index = parent_index_of(arm_body_index, nodes, parents)
        case_node = case_index ? nodes[case_index]? : nil
        return nil unless case_node && case_node.kind.case? && case_node.children.size >= 2 &&
                          case_node.children.last == arm_body.ref
        case_index
      else
        nil
      end
    end

    private def self.parent_index_of(index : Int32, nodes : Array(SyntaxNode), parents : Array(Int32)) : Int32?
      return nil if index < 0 || index >= nodes.size || parents.size != nodes.size
      parent_index = parents[index]?
      return nil unless parent_index && parent_index >= 0 && parent_index < nodes.size
      parent_index
    end
  end
end
