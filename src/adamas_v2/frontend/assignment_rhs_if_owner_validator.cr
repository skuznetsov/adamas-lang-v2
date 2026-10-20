require "set"

module AdamasV2
  # Seals source-discovered assignment-RHS If values after ordinary arena,
  # shape, and owner validation has completed. Source occurrences are matched
  # against exact immutable node geometry; this validator grants no parser
  # capability and never broadens an existing statement slot.
  private class AssignmentRhsIfOwnerValidator
    OWNER_MESSAGE      = "assignment RHS If must occupy an admitted statement-body slot"
    SOURCE_MESSAGE     = "assignment RHS If tree must match one complete source-authenticated assignment occurrence"
    EXPRESSION_MESSAGE = "assignment RHS If condition or arm contains an unadmitted assignment or control node"

    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @source_index : AssignmentRhsIfSourceIndex
    @layout : SyntaxSourceLayout
    @assignments_by_start : Hash(Int64, Array(SyntaxNode))
    @ifs_by_start : Hash(Int64, Array(SyntaxNode))

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @source_index : AssignmentRhsIfSourceIndex,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @assignments_by_start = Hash(Int64, Array(SyntaxNode)).new do |nodes, start_byte|
        nodes[start_byte] = [] of SyntaxNode
      end
      @ifs_by_start = Hash(Int64, Array(SyntaxNode)).new do |nodes, start_byte|
        nodes[start_byte] = [] of SyntaxNode
      end
      @nodes.each do |node|
        @assignments_by_start[node.span.start_byte] << node if node.kind.assign?
        @ifs_by_start[node.span.start_byte] << node if node.kind.if?
      end
    end

    # ParseSession uses this only as an untrusted Proc-literal subset preflight.
    # SyntaxTreeValidator independently rebuilds the parent map and seal after
    # the immutable arena's refs, topology, and shapes have been checked.
    def preflight_members : Set(NodeRef)
      parents = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent_index|
        node.children.each do |child|
          child_index = child.index.to_i32
          raise ArgumentError.new("assignment RHS If preflight child ref is outside the syntax arena") unless child.owner == @root.owner && child_index >= 0 && child_index < @nodes.size
          raise ArgumentError.new("assignment RHS If preflight child has multiple parents") unless parents[child_index] == -1
          parents[child_index] = parent_index.to_i32
        end
      end
      validate_ownership!(parents)
    end

    def validate_ownership!(parents : Array(Int32)) : Set(NodeRef)
      raise ArgumentError.new("assignment RHS If parent map must match the syntax arena") unless parents.size == @nodes.size

      # Check the tree side before rejecting an incomplete source occurrence.
      # A source-authored `=` inside a condition/arm makes its occurrence
      # incomplete, but the immutable candidate must independently reject a
      # coherent Assign node in that expression subtree as well.
      validate_candidate_expression_subtrees!(parents)

      sealed = Set(NodeRef).new
      covered_assignments = Set(NodeRef).new
      covered_controls = Set(NodeRef).new
      legacy_starts = Set(Int64).new

      # Historical generic root and typed FunctionDef expression routes are
      # source-authenticated separately. They preserve existing generic If
      # behavior, but never acquire nominal feature membership.
      @source_index.legacy_occurrences.each do |legacy|
        candidates = @assignments_by_start[legacy.assignment_span.start_byte]?
        next unless candidates && candidates.size == 1 &&
                    actual_legacy_route?(candidates.first, legacy.function_body, parents)
        if legacy_starts.includes?(legacy.assignment_span.start_byte)
          raise ArgumentError.new(SOURCE_MESSAGE)
        end
        legacy_starts << legacy.assignment_span.start_byte
        assignment = validate_legacy_occurrence!(legacy, parents)
        if covered_assignments.includes?(assignment.ref)
          raise ArgumentError.new(SOURCE_MESSAGE)
        end
        covered_assignments << assignment.ref
      end

      @source_index.occurrences.each do |occurrence|
        # This authored source belongs to the preserved generic parser lane.
        # Its shape is validated by the existing validators; it is not sealed
        # as a feature member and does not inherit one-expression arm rules.
        next if legacy_starts.includes?(occurrence.assignment_span.start_byte)

        unless occurrence.complete? && !occurrence.controls.empty?
          raise ArgumentError.new(SOURCE_MESSAGE)
        end

        assignment = validate_occurrence!(occurrence, parents, covered_controls)
        if covered_assignments.includes?(assignment.ref)
          raise ArgumentError.new(SOURCE_MESSAGE)
        end
        covered_assignments << assignment.ref
        occurrence.controls.each do |control|
          candidates = @ifs_by_start[control.if_span.start_byte]?
          member = candidates.try(&.first?)
          raise ArgumentError.new(SOURCE_MESSAGE) unless member
          sealed << member.ref
        end
      end

      # An immutable arena cannot introduce an assignment-value control which
      # was absent from the independent source index. This closes the reverse
      # direction as well as the source-to-tree omission direction above.
      @nodes.each do |node|
        next unless node.kind.assign? && node.children.size == 2

        value = resolve(node.children[1])
        next unless value.kind.if?
        # Existing postfix control may be the assignment's ordinary RHS
        # expression. Its shape and source layout were already authenticated
        # by SyntaxNodeShapeValidator; it is outside this prefix-RHS family.
        if SyntaxNodeExpressionValidator.postfix_control_node?(value, resolved_children(value))
          children = resolved_children(value)
          then_body = children[1]
          condition = children[0]
          next if @layout.line_terminator_free?(then_body.span.end_byte, condition.span.start_byte)
        end

        raise ArgumentError.new(SOURCE_MESSAGE) unless covered_assignments.includes?(node.ref)
      end

      sealed
    end

    private def validate_occurrence!(
      occurrence : AssignmentRhsIfSourceFact,
      parents : Array(Int32),
      covered_controls : Set(NodeRef),
    ) : SyntaxNode
      assignment_candidates = @assignments_by_start[occurrence.assignment_span.start_byte]?
      unless assignment_candidates && assignment_candidates.size == 1
        raise ArgumentError.new(SOURCE_MESSAGE)
      end
      assignment = assignment_candidates.first
      children = resolved_children(assignment)
      unless assignment.kind.assign? && children.size == 2 &&
             same_span?(assignment.span, occurrence.assignment_span) &&
             children[0].kind.var? && children[0].name == occurrence.target_name &&
             same_span?(children[0].span, occurrence.target_span) &&
             @layout.span_matches?(occurrence.equals_span, "=") &&
             children[1].kind.if? &&
             children[1].span.start_byte == occurrence.root_if_start_byte
        raise ArgumentError.new(SOURCE_MESSAGE)
      end

      control_nodes = Hash(Int64, SyntaxNode).new
      occurrence.controls.each do |control|
        candidates = @ifs_by_start[control.if_span.start_byte]?
        unless candidates && candidates.size == 1
          raise ArgumentError.new(SOURCE_MESSAGE)
        end
        control_node = candidates.first
        validate_control!(control, control_node)
        if covered_controls.includes?(control_node.ref)
          raise ArgumentError.new(SOURCE_MESSAGE)
        end
        covered_controls << control_node.ref
        control_nodes[control.if_span.start_byte] = control_node
      end

      root_control = control_nodes[occurrence.root_if_start_byte]?
      unless root_control && children[1].ref == root_control.ref &&
             root_control.span.start_byte == occurrence.root_if_start_byte
        raise ArgumentError.new(SOURCE_MESSAGE)
      end

      occurrence.controls.each do |control|
        current = control_nodes[control.if_span.start_byte]?
        raise ArgumentError.new(SOURCE_MESSAGE) unless current
        if parent_if_start_byte = control.parent_if_start_byte
          parent = control_nodes[parent_if_start_byte]?
          slot = control.parent_arm_slot
          unless parent && slot && slot.in?(1, 2) &&
                 parent.children[slot]? == current.ref && parents[current.ref.index.to_i32] == parent.ref.index.to_i32
            raise ArgumentError.new(SOURCE_MESSAGE)
          end
        else
          unless control.parent_arm_slot.nil? && current.ref == root_control.ref &&
                 parents[current.ref.index.to_i32] == assignment.ref.index.to_i32
            raise ArgumentError.new(SOURCE_MESSAGE)
          end
        end
      end

      validate_statement_owner!(assignment, parents)
      assignment
    end

    private def validate_legacy_occurrence!(
      occurrence : AssignmentRhsIfLegacySourceFact,
      parents : Array(Int32),
    ) : SyntaxNode
      assignment_candidates = @assignments_by_start[occurrence.assignment_span.start_byte]?
      unless assignment_candidates && assignment_candidates.size == 1
        raise ArgumentError.new(SOURCE_MESSAGE)
      end
      assignment = assignment_candidates.first
      children = resolved_children(assignment)
      unless children.size == 2 && assignment.kind.assign? &&
             assignment.span.start_byte == occurrence.assignment_span.start_byte &&
             assignment.span.end_byte >= occurrence.end_span.end_byte &&
             children[0].kind.var? && children[0].name == occurrence.target_name &&
             same_span?(children[0].span, occurrence.target_span) &&
             @layout.span_matches?(occurrence.equals_span, "=")
        raise ArgumentError.new(SOURCE_MESSAGE)
      end

      root_if = unique_legacy_if_descendant(children[1], occurrence.root_if_span)
      unless root_if && root_if.kind.if? && root_if.end_span.nil? &&
             @layout.keyword_span_matches?(occurrence.if_keyword_span, "if") &&
             @layout.keyword_span_matches?(occurrence.else_keyword_span, "else") &&
             @layout.keyword_span_matches?(occurrence.end_span, "end") &&
             occurrence.root_if_span.end_byte == occurrence.end_span.end_byte
        raise ArgumentError.new(SOURCE_MESSAGE)
      end

      validate_legacy_assignment_statement_slot!(assignment, occurrence.function_body, parents)
      validate_legacy_owner_path!(assignment, occurrence.function_body, parents)
      assignment
    end

    private def unique_legacy_if_descendant(root : SyntaxNode, expected_span : SourceSpan) : SyntaxNode?
      pending = [root.ref]
      visited = Set(Int32).new
      matches = [] of SyntaxNode
      until pending.empty?
        ref = pending.pop
        node = resolve(ref)
        unless visited.add?(ref.index.to_i32)
          raise ArgumentError.new(SOURCE_MESSAGE)
        end
        if node.kind.if? && same_span?(node.span, expected_span)
          matches << node
        end
        node.children.each { |child| pending << child }
      end
      return nil unless matches.size == 1
      matches.first
    end

    private def validate_legacy_assignment_statement_slot!(
      assignment : SyntaxNode,
      function_body_expected : Bool,
      parents : Array(Int32),
    ) : Nil
      parent_index = parents[assignment.ref.index.to_i32]?
      if parent_index.nil? || parent_index == -1
        unless !function_body_expected && assignment.ref == @root
          raise ArgumentError.new(SOURCE_MESSAGE)
        end
        return
      end

      parent = @nodes[parent_index]?
      raise ArgumentError.new(SOURCE_MESSAGE) unless parent
      slot = parent.children.index(assignment.ref)
      raise ArgumentError.new(SOURCE_MESSAGE) unless slot

      if parent.kind.expressions?
        validate_legacy_expression_statement_slot!(parent, function_body_expected, parents)
      elsif parent.kind.if?
        raise ArgumentError.new(SOURCE_MESSAGE) unless slot.in?(1, 2)
      elsif parent.kind.while?
        raise ArgumentError.new(SOURCE_MESSAGE) unless slot == 1
      elsif parent.kind.function_body?
        unless function_body_expected && slot == 0 && valid_legacy_function_body_owner?(parent, parents)
          raise ArgumentError.new(SOURCE_MESSAGE)
        end
      else
        raise ArgumentError.new(SOURCE_MESSAGE)
      end
    end

    private def validate_legacy_expression_statement_slot!(
      expressions : SyntaxNode,
      function_body_expected : Bool,
      parents : Array(Int32),
    ) : Nil
      if expressions.ref == @root
        raise ArgumentError.new(SOURCE_MESSAGE) if function_body_expected || !expressions.kind.expressions?
        return
      end

      parent_index = parents[expressions.ref.index.to_i32]?
      raise ArgumentError.new(SOURCE_MESSAGE) unless parent_index && parent_index >= 0
      parent = @nodes[parent_index]?
      raise ArgumentError.new(SOURCE_MESSAGE) unless parent
      slot = parent.children.index(expressions.ref)
      raise ArgumentError.new(SOURCE_MESSAGE) unless slot

      if parent.kind.function_body?
        unless function_body_expected && slot == 0 && valid_legacy_function_body_owner?(parent, parents)
          raise ArgumentError.new(SOURCE_MESSAGE)
        end
      elsif parent.kind.if?
        raise ArgumentError.new(SOURCE_MESSAGE) unless slot.in?(1, 2)
      elsif parent.kind.while?
        raise ArgumentError.new(SOURCE_MESSAGE) unless slot == 1
      else
        raise ArgumentError.new(SOURCE_MESSAGE)
      end
    end

    private def validate_legacy_owner_path!(
      assignment : SyntaxNode,
      function_body_expected : Bool,
      parents : Array(Int32),
    ) : Nil
      current_index = assignment.ref.index.to_i32
      until current_index == @root.index.to_i32
        parent_index = parents[current_index]?
        raise ArgumentError.new(SOURCE_MESSAGE) unless parent_index && parent_index >= 0
        parent = @nodes[parent_index]?
        raise ArgumentError.new(SOURCE_MESSAGE) unless parent
        current = @nodes[current_index]?
        raise ArgumentError.new(SOURCE_MESSAGE) unless current
        slot = parent.children.index(current.ref)
        raise ArgumentError.new(SOURCE_MESSAGE) unless slot

        if parent.kind.function_body?
          unless function_body_expected && slot == 0 && valid_legacy_function_body_owner?(parent, parents)
            raise ArgumentError.new(SOURCE_MESSAGE)
          end
          return
        end

        unless legacy_expression_parent?(parent.kind)
          raise ArgumentError.new(SOURCE_MESSAGE)
        end
        if parent.kind.if?
          raise ArgumentError.new(SOURCE_MESSAGE) unless slot.in?(1, 2)
        elsif parent.kind.while?
          raise ArgumentError.new(SOURCE_MESSAGE) unless slot == 1
        end
        current_index = parent_index
      end

      raise ArgumentError.new(SOURCE_MESSAGE) if function_body_expected
    end

    private def valid_legacy_function_body_owner?(body : SyntaxNode, parents : Array(Int32)) : Bool
      return false unless body.children.size == 1
      function_index = parents[body.ref.index.to_i32]?
      return false unless function_index && function_index >= 0
      function = @nodes[function_index]?
      return false unless function && function.kind.function_def? && function.children.size == 2 &&
                          function.children.last? == body.ref

      function_parent_index = parents[function_index]?
      return true if function.ref == @root && function_parent_index == -1
      return false unless function_parent_index == @root.index.to_i32

      root = resolve(@root)
      root.kind.expressions? && root.children.includes?(function.ref)
    end

    private def legacy_expression_parent?(kind : SyntaxNodeKind) : Bool
      kind.in?(
        SyntaxNodeKind::Nop,
        SyntaxNodeKind::Expressions,
        SyntaxNodeKind::ExpressionsParen,
        SyntaxNodeKind::NumberLiteral,
        SyntaxNodeKind::Var,
        SyntaxNodeKind::Call,
        SyntaxNodeKind::Assign,
        SyntaxNodeKind::OpAssign,
        SyntaxNodeKind::ClassVariable,
        SyntaxNodeKind::BoolLiteral,
        SyntaxNodeKind::If,
        SyntaxNodeKind::While,
        SyntaxNodeKind::StringLiteral,
        SyntaxNodeKind::Require,
        SyntaxNodeKind::Path,
        SyntaxNodeKind::InstanceVariable,
        SyntaxNodeKind::ReadInstanceVar,
        SyntaxNodeKind::Or,
        SyntaxNodeKind::Return,
        SyntaxNodeKind::And,
        SyntaxNodeKind::Ternary,
        SyntaxNodeKind::NilLiteral,
        SyntaxNodeKind::NilPredicate,
        SyntaxNodeKind::NilableCast,
        SyntaxNodeKind::Cast,
        SyntaxNodeKind::CharLiteral,
        SyntaxNodeKind::Not,
        SyntaxNodeKind::HashLiteral,
        SyntaxNodeKind::NonemptyHashLiteral,
        SyntaxNodeKind::ArrayLiteral,
        SyntaxNodeKind::TupleLiteral,
        SyntaxNodeKind::NonemptyArrayLiteral,
      )
    end

    private def validate_control!(control : AssignmentRhsIfControlFact, node : SyntaxNode) : Nil
      children = resolved_children(node)
      unless children.size == 3 && node.kind.if? &&
             node.span.start_byte == control.if_span.start_byte &&
             node.span.end_byte == control.end_span.end_byte &&
             exact_span?(node.end_span, control.end_span) &&
             same_span?(children[0].span, control.condition_span) &&
             same_span?(children[1].span, control.then_span) &&
             same_span?(children[2].span, control.else_span) &&
             @layout.keyword_span_matches?(control.if_span, "if") &&
             @layout.keyword_span_matches?(control.else_keyword_span, "else") &&
             @layout.keyword_span_matches?(control.end_span, "end")
        raise ArgumentError.new(SOURCE_MESSAGE)
      end
    end

    private def validate_candidate_expression_subtrees!(parents : Array(Int32)) : Nil
      @source_index.occurrences.each do |occurrence|
        next if actual_legacy_occurrence?(occurrence.assignment_span.start_byte, parents)

        control_facts = Hash(Int64, AssignmentRhsIfControlFact).new
        occurrence.controls.each do |control|
          if control_facts.has_key?(control.if_span.start_byte)
            raise ArgumentError.new(SOURCE_MESSAGE)
          end
          control_facts[control.if_span.start_byte] = control
        end

        root_candidates = @ifs_by_start[occurrence.root_if_start_byte]?
        root_control = root_candidates.try(&.first?)
        next unless root_control

        # The root is always checked even when source discovery could not emit
        # complete nested facts. A nested If is skipped from its parent's arm
        # only when the independent source fact marks that exact whole arm and
        # the candidate parent/child edge agrees.
        candidates = Set(NodeRef).new
        candidates << root_control.ref
        occurrence.controls.each do |control|
          if nested_candidates = @ifs_by_start[control.if_span.start_byte]?
            nested = nested_candidates.first?
            candidates << nested.ref if nested
          end
        end

        candidates.each do |ref|
          node = resolve(ref)
          next unless node.kind.if? && node.children.size == 3

          children = resolved_children(node)
          validate_expression_subtree!(children[0].ref)
          {1, 2}.each do |slot|
            arm = children[slot]
            nested_fact = control_facts[arm.span.start_byte]?
            if nested_fact && nested_fact.parent_if_start_byte == node.span.start_byte &&
               nested_fact.parent_arm_slot == slot && arm.kind.if? &&
               parents[arm.ref.index.to_i32] == node.ref.index.to_i32
              next
            end

            validate_expression_subtree!(arm.ref)
          end
        end
      end
    end

    private def validate_expression_subtree!(root : NodeRef) : Nil
      pending = [root]
      visited = Set(Int32).new
      until pending.empty?
        ref = pending.pop
        node = resolve(ref)
        index = ref.index.to_i32
        unless visited.add?(index)
          raise ArgumentError.new(EXPRESSION_MESSAGE)
        end
        if forbidden_expression_node?(node.kind)
          raise ArgumentError.new(EXPRESSION_MESSAGE)
        end
        node.children.each { |child| pending << child }
      end
    end

    private def forbidden_expression_node?(kind : SyntaxNodeKind) : Bool
      kind.in?(
        SyntaxNodeKind::Assign,
        SyntaxNodeKind::OpAssign,
        SyntaxNodeKind::If,
        SyntaxNodeKind::Unless,
        SyntaxNodeKind::While,
        SyntaxNodeKind::Case,
        SyntaxNodeKind::Return,
        SyntaxNodeKind::Break,
        SyntaxNodeKind::Next,
      )
    end

    private def validate_statement_owner!(assignment : SyntaxNode, parents : Array(Int32)) : Nil
      current_index = assignment.ref.index.to_i32
      loop do
        parent_index = parents[current_index]?
        raise ArgumentError.new(OWNER_MESSAGE) unless parent_index && parent_index >= 0

        parent = @nodes[parent_index]?
        current = @nodes[current_index]?
        raise ArgumentError.new(OWNER_MESSAGE) unless parent && current
        slot = parent.children.index(current.ref)
        raise ArgumentError.new(OWNER_MESSAGE) unless slot

        case parent.kind
        when .expressions?
          current_index = parent_index
        when .if?, .unless?
          raise ArgumentError.new(OWNER_MESSAGE) unless slot.in?(1, 2)
          current_index = parent_index
        when .while?
          raise ArgumentError.new(OWNER_MESSAGE) unless parent.children.size == 2 && slot == 1
          current_index = parent_index
        when .when_body?
          raise ArgumentError.new(OWNER_MESSAGE) unless parent.children.includes?(current.ref)
          current_index = parent_index
        when .else_arm?
          raise ArgumentError.new(OWNER_MESSAGE) unless parent.children.includes?(current.ref)
          current_index = parent_index
        when .when_arm?
          raise ArgumentError.new(OWNER_MESSAGE) unless slot == 1 && current.kind.when_body?
          current_index = parent_index
        when .case?
          unless slot > 0 && (current.kind.when_arm? || current.kind.else_arm?)
            raise ArgumentError.new(OWNER_MESSAGE)
          end
          current_index = parent_index
        when .block?
          unless parent.children.includes?(current.ref) && valid_call_with_block_owner?(parent_index, parents)
            raise ArgumentError.new(OWNER_MESSAGE)
          end
          current_index = parents[parent_index].to_i32
        when .method_body?
          unless parent.children.size == 1 && slot == 0 && valid_method_body_owner?(parent_index, parents)
            raise ArgumentError.new(OWNER_MESSAGE)
          end
          return
        when .proc_literal_body?
          unless parent.children.includes?(current.ref) && valid_proc_literal_body_owner?(parent_index, parents)
            raise ArgumentError.new(OWNER_MESSAGE)
          end
          return
        else
          raise ArgumentError.new(OWNER_MESSAGE)
        end
      end
    end

    private def valid_call_with_block_owner?(block_index : Int32, parents : Array(Int32)) : Bool
      call_block_index = parents[block_index]?
      return false unless call_block_index && call_block_index >= 0
      call_block = @nodes[call_block_index]?
      return false unless call_block && call_block.kind.call_with_block? && call_block.children.size == 2 &&
                          call_block.children.last? == @nodes[block_index].ref
      call = @nodes[call_block.children.first.index.to_i32]?
      return false unless call && call.kind.call?

      call.receiver_call_block_owner? || (call.call_form == CallForm::Implicit && call.children.empty?)
    end

    private def valid_method_body_owner?(body_index : Int32, parents : Array(Int32)) : Bool
      body = @nodes[body_index]?
      return false unless body && body.kind.method_body? && body.children.size == 1
      method_index = parents[body_index]?
      return false unless method_index && method_index >= 0
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def? && method.children.last? == body.ref

      if method.children.size == 2
        return ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
          .valid?(method_index, parents, allow_visibility_wrapper: true)
      end

      return false unless method.children.size == 3
      receiver = @nodes[method.children[0].index.to_i32]?
      signature = @nodes[method.children[1].index.to_i32]?
      !!(receiver && receiver.kind.method_self_receiver? && signature && signature.kind.method_signature?)
    end

    private def valid_proc_literal_body_owner?(body_index : Int32, parents : Array(Int32)) : Bool
      body = @nodes[body_index]?
      return false unless body && body.kind.proc_literal_body?
      proc_index = parents[body_index]?
      return false unless proc_index && proc_index >= 0
      proc_literal = @nodes[proc_index]?
      !!(proc_literal && proc_literal.kind.proc_literal? && proc_literal.children.last? == body.ref)
    end

    private def actual_legacy_route?(
      assignment : SyntaxNode,
      function_body_expected : Bool,
      parents : Array(Int32),
    ) : Bool
      return !function_body_expected if assignment.ref == @root

      current_index = assignment.ref.index.to_i32
      loop do
        parent_index = parents[current_index]?
        return false unless parent_index && parent_index >= 0
        parent = @nodes[parent_index]?
        current = @nodes[current_index]?
        return false unless parent && current
        slot = parent.children.index(current.ref)
        return false unless slot

        if parent.kind.function_body?
          return function_body_expected && slot == 0 && valid_legacy_function_body_owner?(parent, parents)
        end

        return false unless legacy_expression_parent?(parent.kind)
        return false if parent.kind.if? && !slot.in?(1, 2)
        return false if parent.kind.while? && slot != 1

        current_index = parent_index
        return !function_body_expected if current_index == @root.index.to_i32
      end
    end

    private def actual_legacy_occurrence?(assignment_start_byte : Int64, parents : Array(Int32)) : Bool
      legacy = @source_index.legacy_occurrence_at(assignment_start_byte)
      return false unless legacy
      candidates = @assignments_by_start[assignment_start_byte]?
      !!(candidates && candidates.size == 1 && actual_legacy_route?(candidates.first, legacy.function_body, parents))
    end

    private def resolved_children(node : SyntaxNode) : Array(SyntaxNode)
      node.children.map { |child| resolve(child) }
    end

    private def resolve(ref : NodeRef) : SyntaxNode
      ref.validate_for!(@root.owner, @nodes.size.to_i64)
      @nodes[ref.index.to_i32]
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end

    private def exact_span?(actual : SourceSpan?, expected : SourceSpan) : Bool
      return false unless actual
      same_span?(actual, expected)
    end
  end
end
