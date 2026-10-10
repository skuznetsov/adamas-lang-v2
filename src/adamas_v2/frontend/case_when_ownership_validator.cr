module AdamasV2
  # Owns local source-shape laws and the cross-node Case statement-slot fence.
  private class CaseWhenOwnershipValidator
    def initialize(@revision : SourceRevision)
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def validate_shape!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      children = input.children
      case node.kind
      when .case?
        validate_case!(node, children)
      when .when_arm?
        validate_when_arm!(node, children)
      when .when_header?
        validate_when_header!(node, children)
      when .when_body?
        validate_statement_body!(node, children, "WhenBody")
      when .else_arm?
        validate_else_arm!(node, children)
      else
        raise ArgumentError.new("unexpected node in Case/When validator")
      end
    end

    def validate_ownership!(nodes : Array(SyntaxNode), parent_index : Array(Int32)) : Nil
      nodes.each_with_index do |node, index|
        case node.kind
        when .case?
          validate_statement_owner!(index, nodes, parent_index, false)
          validate_case_subject_call_blocks!(node, nodes)
        when .when_arm?
          parent = parent_node(index, nodes, parent_index)
          unless parent && parent.kind.case? && parent.children[1..].any? { |child| child == node.ref }
            raise ArgumentError.new("WhenArm must be an ordered direct child of Case")
          end
        when .when_header?
          parent = parent_node(index, nodes, parent_index)
          unless parent && parent.kind.when_arm? && parent.children.first? == node.ref
            raise ArgumentError.new("WhenHeader must be child slot 0 of WhenArm")
          end
        when .when_body?
          parent = parent_node(index, nodes, parent_index)
          unless parent && parent.kind.when_arm? && parent.children[1]? == node.ref
            raise ArgumentError.new("WhenBody must be child slot 1 of WhenArm")
          end
        when .else_arm?
          parent = parent_node(index, nodes, parent_index)
          unless parent && parent.kind.case? && parent.children.last? == node.ref
            raise ArgumentError.new("ElseArm must be the optional final Case child")
          end
        end
      end
    end

    private def validate_case!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      ending = node.end_span
      unless node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
             !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
             node.integer_literal.nil? && ending && children.size >= 2 &&
             case_subject_node?(children.first.kind) &&
             @layout.keyword_matches_at?(node.span.start_byte, "case") &&
             ending.start_byte < ending.end_byte && @layout.keyword_span_matches?(ending, "end") &&
             node.span.start_byte < children.first.span.start_byte &&
             node.span.end_byte == ending.end_byte &&
             @layout.skip_complete_syntax_trivia(node.span.start_byte + 4, children.first.span.start_byte) == children.first.span.start_byte &&
             line_terminator_free?(node.span.start_byte + 4, children.first.span.start_byte)
        raise ArgumentError.new("Case requires a source-owned subject, ordered arms, and exact end token")
      end

      arms = children[1..].select(&.kind.when_arm?)
      optional_else = children.last.kind.else_arm?
      expected_arm_count = children.size - 1 - (optional_else ? 1 : 0)
      unless arms.size == expected_arm_count && expected_arm_count > 0 &&
             (!optional_else || children.last.kind.else_arm?)
        raise ArgumentError.new("Case requires one or more ordered WhenArm children and an optional final ElseArm")
      end

      prior_end = children.first.span.end_byte
      arms.each do |arm|
        unless arm.span.start_byte > prior_end && gap_has_line_break?(prior_end, arm.span.start_byte)
          raise ArgumentError.new("Case subject and arms require source-owned line separators")
        end
        prior_end = arm.span.end_byte
      end
      if optional_else
        else_arm = children.last
        unless else_arm.span.start_byte > prior_end && gap_has_line_break?(prior_end, else_arm.span.start_byte)
          raise ArgumentError.new("Case ElseArm must follow its WhenArm children on a new line")
        end
        prior_end = else_arm.span.end_byte
      end
      unless prior_end < ending.start_byte && gap_has_line_break?(prior_end, ending.start_byte)
        raise ArgumentError.new("Case requires a line separator before its closing end")
      end
    end

    private def validate_when_arm!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless plain_wrapper?(node) && children.size == 2 && children[0].kind.when_header? &&
             children[1].kind.when_body? && node.span.start_byte == children[0].span.start_byte &&
             node.span.end_byte == children[1].span.end_byte &&
             gap_has_line_break?(children[0].span.end_byte, children[1].span.start_byte)
        raise ArgumentError.new("WhenArm requires one source-owned WhenHeader and following WhenBody")
      end
    end

    private def validate_when_header!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless plain_wrapper?(node) && !children.empty? && @layout.keyword_matches_at?(node.span.start_byte, "when") &&
             node.span.end_byte == children.last.span.end_byte &&
             node.span.start_byte + 4 <= children.first.span.start_byte &&
             @layout.skip_complete_syntax_trivia(node.span.start_byte + 4, children.first.span.start_byte) == children.first.span.start_byte &&
             line_terminator_free?(node.span.start_byte + 4, children.first.span.start_byte)
        raise ArgumentError.new("WhenHeader requires one or more source-owned conditions after when")
      end

      children.each_with_index do |condition, index|
        unless when_condition_node?(condition.kind)
          raise ArgumentError.new("WhenHeader children must be condition expressions")
        end
        next if index == children.size - 1

        next_condition = children[index + 1]
        comma = @layout.skip_horizontal_only(condition.span.end_byte, next_condition.span.start_byte)
        unless comma && comma < next_condition.span.start_byte && @revision.byte_at(comma) == ','.ord.to_u8 &&
               @layout.skip_complete_syntax_trivia(comma + 1, next_condition.span.start_byte) == next_condition.span.start_byte
          raise ArgumentError.new("WhenHeader conditions must be separated by source-owned commas")
        end
      end
    end

    private def validate_statement_body!(node : SyntaxNode, children : Array(SyntaxNode), label : String) : Nil
      unless plain_wrapper?(node) && !children.empty? &&
             node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte &&
             children.all? { |child| case_statement_node?(child.kind) }
        raise ArgumentError.new("#{label} requires one or more admitted direct statements")
      end
      validate_statement_gaps!(children, label)
    end

    private def validate_else_arm!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      keyword = node.name_span
      unless node.name.nil? && node.value.nil? && node.call_form.nil? && !node.path_is_absolute &&
             !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
             node.integer_literal.nil? && keyword && !children.empty? &&
             keyword.start_byte == node.span.start_byte && @layout.keyword_span_matches?(keyword, "else") &&
             node.span.end_byte == children.last.span.end_byte &&
             keyword.end_byte < children.first.span.start_byte &&
             @layout.skip_complete_syntax_trivia(keyword.end_byte, children.first.span.start_byte) == children.first.span.start_byte &&
             gap_has_line_break?(keyword.end_byte, children.first.span.start_byte) &&
             children.all? { |child| case_statement_node?(child.kind) }
        raise ArgumentError.new("ElseArm requires its exact else token and nonempty direct statements")
      end
      validate_statement_gaps!(children, "ElseArm")
    end

    private def validate_statement_gaps!(children : Array(SyntaxNode), label : String) : Nil
      children.each_with_index do |child, index|
        next if index == children.size - 1

        following = children[index + 1]
        unless gap_has_line_break?(child.span.end_byte, following.span.start_byte)
          raise ArgumentError.new("#{label} statements require source-owned line separators")
        end
      end
    end

    private def validate_statement_owner!(
      index : Int32,
      nodes : Array(SyntaxNode),
      parent_index : Array(Int32),
      control_ancestor : Bool,
    ) : Nil
      parent_index_value = parent_index[index]
      unless parent_index_value >= 0
        raise ArgumentError.new("Case control must reach an admitted nominal method or Case-arm statement slot")
      end

      parent = nodes[parent_index_value]
      case parent.kind
      when .method_body?
        validate_nominal_method_body_owner!(parent_index_value, nodes, parent_index, control_ancestor)
      when .when_body?, .else_arm?
        unless parent.children.any? { |child| child == nodes[index].ref }
          raise ArgumentError.new("Case control must occupy a direct Case-arm statement slot")
        end
        validate_case_arm_owner!(parent, nodes, parent_index, control_ancestor)
      when .if?, .unless?
        validate_control_then_owner!(parent_index_value, nodes[index].ref, nodes)
        validate_statement_owner!(parent_index_value, nodes, parent_index, true)
      when .expressions?
        container_index = parent_index[parent_index_value]
        unless container_index >= 0
          raise ArgumentError.new("Case Expressions must belong to a direct admitted statement body")
        end

        container = nodes[container_index]
        if container.kind.method_body?
          unless container.children.size == 1 && container.children.first == parent.ref
            raise ArgumentError.new("Case Expressions must be the exact nominal MethodBody")
          end
          validate_nominal_method_body_owner!(container_index, nodes, parent_index, control_ancestor)
        elsif container.kind.when_body? || container.kind.else_arm?
          unless container.children.any? { |child| child == parent.ref }
            raise ArgumentError.new("Case Expressions must be a direct Case-arm statement body")
          end
          validate_case_arm_owner!(container, nodes, parent_index, control_ancestor)
        elsif container.kind.if? || container.kind.unless?
          validate_control_then_owner!(container_index, nodes[index].ref, nodes)
          validate_statement_owner!(container_index, nodes, parent_index, true)
        else
          raise ArgumentError.new("Case Expressions must be the exact block-control then body")
        end
      else
        raise ArgumentError.new("Case control must occupy a direct nominal or Case-arm statement slot")
      end
    end

    private def validate_control_then_owner!(control_index : Int32, statement_ref : NodeRef, nodes : Array(SyntaxNode)) : Nil
      control = nodes[control_index]
      children = control.children.map { |child| nodes[child.index.to_i32] }
      ending = control.end_span
      unless (control.kind.if? || control.kind.unless?) && ending && children.size == 3 &&
             children[2].kind.nop? && children[2].span.start_byte == ending.start_byte &&
             children[2].span.end_byte == ending.start_byte && ending.start_byte < ending.end_byte &&
             control.span.end_byte == ending.end_byte && @layout.keyword_span_matches?(ending, "end")
        raise ArgumentError.new("Case control owner must be a block If/Unless with its implicit Nop else")
      end

      condition = children[0]
      then_body = children[1]
      unless condition.span.end_byte < then_body.span.start_byte &&
             gap_has_line_break?(condition.span.end_byte, then_body.span.start_byte) &&
             then_body.span.end_byte < ending.start_byte && gap_has_line_break?(then_body.span.end_byte, ending.start_byte)
        raise ArgumentError.new("Case control then edges require source-owned line-separated, non-semicolon gaps")
      end

      if then_body.ref == statement_ref
        unless case_statement_node?(then_body.kind)
          raise ArgumentError.new("Case control singleton then body must be an admitted statement")
        end
      elsif then_body.kind.expressions?
        unless then_body.children.any? { |child| child == statement_ref } && !then_body.children.empty?
          raise ArgumentError.new("Case control Expressions must contain its direct then statement")
        end
        validate_statement_body!(then_body, then_body.children.map { |child| nodes[child.index.to_i32] }, "Case control then body")
      else
        raise ArgumentError.new("Case must occupy the singleton or direct Expressions block-control then slot")
      end
    end

    private def validate_nominal_method_body_owner!(
      method_body_index : Int32,
      nodes : Array(SyntaxNode),
      parent_index : Array(Int32),
      control_ancestor : Bool,
    ) : Nil
      method_index = parent_index[method_body_index]
      unless method_index >= 0
        raise ArgumentError.new("Case MethodBody must belong to a receiver-free nominal MethodDef")
      end
      method = nodes[method_index]
      if method.kind.method_def? && method.children.size == 2 &&
         nodes[method.children.first.index.to_i32].kind.method_signature? &&
         method.children.last == nodes[method_body_index].ref
        # Preserve the existing receiver-free route unchanged.
      elsif method.kind.method_def? && method.children.size == 3 &&
            nodes[method.children[0].index.to_i32].kind.method_self_receiver? &&
            nodes[method.children[1].index.to_i32].kind.method_signature? &&
            method.children[2] == nodes[method_body_index].ref
        if control_ancestor
          raise ArgumentError.new("receiver Case arms cannot inherit a nested Case grant through If/Unless")
        end
        unless DirectSelfNominalMethodOwnerValidator.new(nodes, @layout).valid_for_case?(method_index, parent_index)
          raise ArgumentError.new("receiver Case requires an authenticated typed direct-self nominal method")
        end
      else
        raise ArgumentError.new("Case MethodBody must belong to an admitted nominal MethodDef")
      end
      nominal_body_index = parent_index[method_index]
      unless nominal_body_index >= 0 && nodes[nominal_body_index].kind.nominal_body?
        raise ArgumentError.new("Case MethodDef must be a direct NominalBody member")
      end
      owner_index = parent_index[nominal_body_index]
      body = nodes[nominal_body_index]
      unless owner_index >= 0 && nodes[owner_index].kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
             nodes[owner_index].children.last? == body.ref
        raise ArgumentError.new("Case requires the final NominalBody of a ClassDef/ModuleDef owner")
      end
    end

    private def validate_case_arm_owner!(
      parent : SyntaxNode,
      nodes : Array(SyntaxNode),
      parent_index : Array(Int32),
      control_ancestor : Bool,
    ) : Nil
      if parent.kind.when_body?
        arm_index = parent_index[parent.ref.index.to_i32]
        unless arm_index >= 0 && nodes[arm_index].kind.when_arm? && nodes[arm_index].children[1]? == parent.ref
          raise ArgumentError.new("Case WhenBody must occupy child slot 1 of a WhenArm")
        end
        owner_case_index = parent_index[arm_index]
        arm = nodes[arm_index]
        unless owner_case_index >= 0 && nodes[owner_case_index].kind.case? &&
               nodes[owner_case_index].children[1..].any? { |child| child == arm.ref }
          raise ArgumentError.new("Case WhenArm must belong to an ordered Case arm slot")
        end
      else
        owner_case_index = parent_index[parent.ref.index.to_i32]
        unless owner_case_index >= 0 && nodes[owner_case_index].kind.case? &&
               nodes[owner_case_index].children.last? == parent.ref
          raise ArgumentError.new("Case ElseArm must be the optional final child of its Case")
        end
      end

      validate_statement_owner!(owner_case_index, nodes, parent_index, control_ancestor)
    end

    private def parent_node(index : Int32, nodes : Array(SyntaxNode), parent_index : Array(Int32)) : SyntaxNode?
      parent = parent_index[index]
      parent >= 0 ? nodes[parent] : nil
    end

    private def plain_wrapper?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil?
    end

    private def expression_node?(kind : SyntaxNodeKind) : Bool
      kind.in?(SyntaxNodeKind::ExpressionsParen, SyntaxNodeKind::NumberLiteral, SyntaxNodeKind::CharLiteral, SyntaxNodeKind::StringLiteral,
        SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::NilLiteral, SyntaxNodeKind::NilPredicate,
        SyntaxNodeKind::NilableCast, SyntaxNodeKind::Var, SyntaxNodeKind::Call, SyntaxNodeKind::ClassVariable,
        SyntaxNodeKind::ReadInstanceVar, SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::Path,
        SyntaxNodeKind::And, SyntaxNodeKind::Or, SyntaxNodeKind::Not)
    end

    private def when_condition_node?(kind : SyntaxNodeKind) : Bool
      expression_node?(kind) || kind.hash_literal?
    end

    private def case_subject_node?(kind : SyntaxNodeKind) : Bool
      expression_node?(kind) || kind.in?(SyntaxNodeKind::Assign, SyntaxNodeKind::If, SyntaxNodeKind::Unless)
    end

    private def case_statement_node?(kind : SyntaxNodeKind) : Bool
      expression_node?(kind) || kind.in?(SyntaxNodeKind::Assign, SyntaxNodeKind::CallWithBlock,
        SyntaxNodeKind::If, SyntaxNodeKind::Unless, SyntaxNodeKind::Return, SyntaxNodeKind::Break,
        SyntaxNodeKind::Next, SyntaxNodeKind::Case)
    end

    private def validate_case_subject_call_blocks!(node : SyntaxNode, nodes : Array(SyntaxNode)) : Nil
      subject = node.children.first?
      raise ArgumentError.new("Case requires a subject") unless subject

      pending = [subject]
      while ref = pending.pop?
        child = nodes[ref.index.to_i32]
        raise ArgumentError.new("Case subject cannot contain a CallWithBlock") if child.kind.call_with_block?
        child.children.each { |nested| pending << nested }
      end
    end

    private def gap_has_line_break?(start : Int64, finish : Int64) : Bool
      return false if start >= finish || @layout.skip_complete_syntax_trivia(start, finish) != finish
      cursor = start
      while cursor < finish
        byte = @revision.byte_at(cursor)
        return true if byte == 0x0a_u8
        if byte == 0x0d_u8 && cursor + 1 < finish && @revision.byte_at(cursor + 1) == 0x0a_u8
          return true
        end
        cursor += 1
      end
      false
    end

    private def line_terminator_free?(start : Int64, finish : Int64) : Bool
      return false if start > finish
      cursor = start
      while cursor < finish
        return false if @revision.byte_at(cursor).in?(0x0a_u8, 0x0d_u8)
        cursor += 1
      end
      true
    end
  end
end
