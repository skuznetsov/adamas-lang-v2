module AdamasV2
  # Owns local Case/When source-shape and structural ownership laws.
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
        when .when_implicit_receiver?
          validate_when_implicit_receiver_owner!(index, nodes, parent_index)
        end
      end
    end

    private def validate_when_implicit_receiver_owner!(
      index : Int32,
      nodes : Array(SyntaxNode),
      parent_index : Array(Int32),
    ) : Nil
      marker = nodes[index]
      call = parent_node(index, nodes, parent_index)
      unless call && call.kind.call? && call.children.first? == marker.ref &&
             call.call_form.try { |form| form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized) } == true
        raise ArgumentError.new("WhenImplicitReceiver must be child slot 0 of its root receiver Call")
      end

      call_index = call.ref.index.to_i32
      header = parent_node(call_index, nodes, parent_index)
      unless header && header.kind.when_header? && header.children.includes?(call.ref)
        raise ArgumentError.new("When implicit receiver Call must be a direct WhenHeader condition")
      end

      header_index = header.ref.index.to_i32
      arm = parent_node(header_index, nodes, parent_index)
      unless arm && arm.kind.when_arm? && arm.children.first? == header.ref
        raise ArgumentError.new("WhenHeader must remain child slot 0 of the owning WhenArm")
      end

      arm_index = arm.ref.index.to_i32
      owner_case = parent_node(arm_index, nodes, parent_index)
      subject = owner_case.try { |candidate| candidate.children.first?.try { |ref| nodes[ref.index.to_i32]? } }
      unless owner_case && owner_case.kind.case? && subject && case_subject_node?(subject.kind) &&
             owner_case.children[1..].includes?(arm.ref)
        raise ArgumentError.new("When implicit receiver must belong to an arm of a subject-bearing Case")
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
      header_end = children[0]?.try(&.span.end_byte)
      body_start = children[1]?.try(&.span.start_byte)
      inline_then = if header_end && body_start
                      inline_then_gap?(header_end, body_start)
                    else
                      false
                    end
      unless plain_wrapper?(node) && children.size == 2 && children[0].kind.when_header? &&
             children[1].kind.when_body? && node.span.start_byte == children[0].span.start_byte &&
             node.span.end_byte == children[1].span.end_byte &&
             (gap_has_line_break?(children[0].span.end_byte, children[1].span.start_byte) ||
             (inline_then && children[1].children.size == 1))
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
      inline_gap = keyword && !children.empty? &&
                   @layout.skip_horizontal_only(keyword.end_byte, children.first.span.start_byte) ==
                   children.first.span.start_byte
      unless node.name.nil? && node.value.nil? && node.call_form.nil? && !node.path_is_absolute &&
             !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
             node.integer_literal.nil? && keyword && !children.empty? &&
             keyword.start_byte == node.span.start_byte && @layout.keyword_span_matches?(keyword, "else") &&
             node.span.end_byte == children.last.span.end_byte &&
             keyword.end_byte < children.first.span.start_byte &&
             (gap_has_line_break?(keyword.end_byte, children.first.span.start_byte) ||
             (inline_gap && children.size == 1)) &&
             children.all? { |child| case_statement_node?(child.kind) }
        raise ArgumentError.new("ElseArm requires its exact else token and nonempty direct statements")
      end
      validate_statement_gaps!(children, "ElseArm")
    end

    private def inline_then_gap?(start_byte : Int64, finish_byte : Int64) : Bool
      then_start = @layout.skip_horizontal_only(start_byte, finish_byte)
      return false unless then_start && then_start + "then".bytesize <= finish_byte &&
                          @layout.keyword_matches_at?(then_start, "then")
      @layout.skip_horizontal_only(then_start + "then".bytesize, finish_byte) == finish_byte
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

    private def parent_node(index : Int32, nodes : Array(SyntaxNode), parent_index : Array(Int32)) : SyntaxNode?
      parent = parent_index[index]
      parent >= 0 ? nodes[parent] : nil
    end

    private def plain_wrapper?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil?
    end

    private def when_condition_node?(kind : SyntaxNodeKind) : Bool
      SyntaxNodeExpressionValidator.ordinary_expression_kind?(kind)
    end

    private def case_subject_node?(kind : SyntaxNodeKind) : Bool
      SyntaxNodeExpressionValidator.ordinary_expression_kind?(kind) ||
        kind.in?(SyntaxNodeKind::Assign, SyntaxNodeKind::Unless)
    end

    private def case_statement_node?(kind : SyntaxNodeKind) : Bool
      SyntaxNodeExpressionValidator.ordinary_expression_kind?(kind) ||
        kind.in?(SyntaxNodeKind::Assign, SyntaxNodeKind::Unless, SyntaxNodeKind::Return,
          SyntaxNodeKind::Break, SyntaxNodeKind::Next)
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
