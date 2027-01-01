module AdamasV2
  # Owns local Case/When source-shape and structural ownership laws.
  private class CaseWhenOwnershipValidator
    def initialize(
      @revision : SourceRevision,
      @layout : SyntaxSourceLayout,
      @nodes : Array(SyntaxNode),
      @tuple_literal_validator : TupleLiteralValidator,
    )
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
      when .wildcard_pattern?
        validate_wildcard_pattern!(input, children)
      else
        raise ArgumentError.new("unexpected node in Case/When validator")
      end
    end

    private def validate_wildcard_pattern!(input : SyntaxNodeShapeInput, children : Array(SyntaxNode)) : Nil
      node = input.node
      node.span.validate_for!(@revision)
      unless input.revision.id == @revision.id && children.empty? && node.name.nil? && node.value.nil? &&
             node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute && !node.is_struct &&
             !node.is_abstract && node.visibility.nil? && node.end_span.nil? && node.integer_literal.nil? &&
             node.float_literal.nil? && node.header_span.nil? && node.multi_assignment_layout.nil? &&
             node.external_parameter_name.nil? && node.block_parameters.empty? &&
             @layout.valid_discard_target_token?(node.span)
        raise ArgumentError.new("WildcardPattern must be a metadata-free exact underscore leaf")
      end
    end

    def validate_ownership!(nodes : Array(SyntaxNode), parent_index : Array(Int32)) : Nil
      nodes.each_with_index do |node, index|
        case node.kind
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
          if node.value == "guard"
            arm = parent
            owner = parent_node(arm.ref.index.to_i32, nodes, parent_index)
            unless owner && owner.kind.case? && owner.value == "match"
              raise ArgumentError.new("guarded WhenHeader requires an experimental match")
            end
          end
          validate_tuple_condition_arities!(index, nodes, parent_index)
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
        when .tuple_pattern?
          validate_tuple_pattern_owner!(index, nodes, parent_index)
        when .wildcard_pattern?
          parent = parent_node(index, nodes, parent_index)
          tuple_owner = parent && parent.kind.tuple_pattern? && parent.children.includes?(node.ref)
          variant_owner = parent && parent.kind.variant_application? && parent.children[1..].includes?(node.ref) &&
                          variant_pattern_owner?(parent, nodes, parent_index)
          unless tuple_owner || variant_owner
            raise ArgumentError.new("WildcardPattern must belong to a tuple or match variant pattern")
          end
        end
      end
    end

    private def variant_pattern_owner?(variant : SyntaxNode, nodes : Array(SyntaxNode), parent_index : Array(Int32)) : Bool
      current = variant
      loop do
        owner = parent_node(current.ref.index.to_i32, nodes, parent_index)
        return false unless owner
        if owner.kind.when_header?
          patterns = owner.value == "guard" ? owner.children[0...-1] : owner.children
          return false unless patterns.includes?(current.ref)
          arm = parent_node(owner.ref.index.to_i32, nodes, parent_index)
          match = arm.try { |a| parent_node(a.ref.index.to_i32, nodes, parent_index) }
          return !!(match && match.kind.case? && match.value == "match")
        end
        # A pattern may sit inside ok(...). The typed planner checks the
        # enclosing expression and rejects unsupported pattern operators.
        return false if owner.kind.when_arm? || owner.kind.case?
        current = owner
      end
    end

    private def validate_tuple_pattern_owner!(
      index : Int32,
      nodes : Array(SyntaxNode),
      parent_index : Array(Int32),
    ) : Nil
      pattern = nodes[index]
      header = parent_node(index, nodes, parent_index)
      unless header && header.kind.when_header? && header.children.includes?(pattern.ref)
        raise ArgumentError.new("TuplePattern must be a direct WhenHeader condition")
      end

      arm = parent_node(header.ref.index.to_i32, nodes, parent_index)
      owner_case = arm.try { |candidate| parent_node(candidate.ref.index.to_i32, nodes, parent_index) }
      subject = owner_case.try { |candidate| candidate.children.first?.try { |ref| node_for(ref) } }
      unless arm && arm.kind.when_arm? && arm.children.first? == header.ref &&
             owner_case && owner_case.kind.case? && owner_case.children[1..].includes?(arm.ref) &&
             subject && subject.kind.tuple_literal? && subject.children.size == pattern.children.size
        raise ArgumentError.new("TuplePattern must match the arity of its direct TupleLiteral Case subject")
      end
    end

    private def validate_tuple_condition_arities!(
      index : Int32,
      nodes : Array(SyntaxNode),
      parent_index : Array(Int32),
    ) : Nil
      header = nodes[index]
      arm = parent_node(index, nodes, parent_index)
      owner_case = arm.try { |candidate| parent_node(candidate.ref.index.to_i32, nodes, parent_index) }
      return unless arm && arm.kind.when_arm? && owner_case && owner_case.kind.case?

      subject = owner_case.children.first?.try { |ref| node_for(ref) }
      return unless subject && subject.kind.tuple_literal?

      header.children.each do |condition_ref|
        condition = node_for(condition_ref)
        next unless condition && condition.kind.tuple_literal?
        condition_children = [] of SyntaxNode
        condition.children.each do |child_ref|
          child = node_for(child_ref)
          raise ArgumentError.new("tuple When condition has an unresolved child") unless child
          condition_children << child
        end
        @tuple_literal_validator.validate_case_tuple_condition!(condition, condition_children)
        unless condition.children.size == subject.children.size
          raise ArgumentError.new("tuple When condition must match the arity of its direct TupleLiteral Case subject")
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
      condition = call
      header = parent_node(call_index, nodes, parent_index)
      # `case {a, b}` reads `when {.x?, .y?}` slot by slot.
      if header && header.kind.in?(SyntaxNodeKind::TupleLiteral, SyntaxNodeKind::TuplePattern)
        tuple = header
        condition = tuple if tuple.children.includes?(call.ref)
        header = parent_node(tuple.ref.index.to_i32, nodes, parent_index)
      end
      unless header && header.kind.when_header? && header.children.includes?(condition.ref)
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
             (condition.ref == call.ref || subject.kind.tuple_literal?) &&
             owner_case.children[1..].includes?(arm.ref)
        raise ArgumentError.new("When implicit receiver must belong to an arm of a subject-bearing Case")
      end
    end

    private def validate_case!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      ending = node.end_span
      spelling = node.value == "match" ? "match" : "case"
      opener_end = node.span.start_byte + spelling.bytesize.to_i64
      opener_owned = if spelling == "match"
                       @layout.experimental_adamas? &&
                         @layout.receiver_free_identifier_token_at?(node.span.start_byte, opener_end, spelling) &&
                         children.first?.try { |subject| subject.span.start_byte > opener_end &&
                           @layout.skip_horizontal_only(opener_end, subject.span.start_byte) == subject.span.start_byte } == true
                     else
                       node.value.nil? && @layout.keyword_token_at?(node.span.start_byte, opener_end, spelling)
                     end
      unless opener_owned && node.name.nil? && node.call_form.nil? && node.name_span.nil? &&
             !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
             node.integer_literal.nil? && node.float_literal.nil? && node.header_span.nil? &&
             node.multi_assignment_layout.nil? && node.external_parameter_name.nil? &&
             node.block_parameters.empty? && node.regex_options.nil? && ending && children.size >= 2 &&
             case_subject_node?(children.first.kind) &&
             ending.start_byte < ending.end_byte && @layout.keyword_token_at?(ending.start_byte, ending.end_byte, "end") &&
             node.span.start_byte < children.first.span.start_byte &&
             node.span.end_byte == ending.end_byte &&
             @layout.skip_complete_syntax_trivia(opener_end, children.first.span.start_byte) == children.first.span.start_byte &&
             line_terminator_free?(opener_end, children.first.span.start_byte)
        raise ArgumentError.new("Case requires a source-owned subject, ordered arms, and exact end token")
      end

      arms = children[1..].select(&.kind.when_arm?)
      optional_else = children.last.kind.else_arm?
      expected_arm_count = children.size - 1 - (optional_else ? 1 : 0)
      unless arms.size == expected_arm_count && expected_arm_count > 0 &&
             (!optional_else || children.last.kind.else_arm?)
        raise ArgumentError.new("Case requires one or more ordered WhenArm children and an optional final ElseArm")
      end

      prior_end = expression_consumed_end(children.first)
      raise ArgumentError.new("Case subject has no authenticated consumed extent") unless prior_end
      previous_empty_anchor = false
      arms.each_with_index do |arm, index|
        if index == 0
          unless arm.span.start_byte > prior_end && gap_has_line_break?(prior_end, arm.span.start_byte)
            raise ArgumentError.new("Case subject and arms require source-owned line separators")
          end
        elsif arm.span.start_byte == prior_end
          raise ArgumentError.new("adjacent Case arms require an authenticated empty-body anchor") unless previous_empty_anchor
        elsif arm.span.start_byte > prior_end
          unless gap_has_line_break?(prior_end, arm.span.start_byte)
            raise ArgumentError.new("Case subject and arms require source-owned line separators")
          end
        else
          raise ArgumentError.new("Case arms must be ordered after their preceding source extent")
        end

        body = when_arm_body(arm)
        if body && body.children.empty?
          stop_start, stop_word = following_when_stop(children, index, arms.size, optional_else, ending)
          unless valid_empty_when_anchor?(body, stop_start, stop_word)
            raise ArgumentError.new("empty WhenBody must anchor at its immediate Case delimiter")
          end
          prior_end = stop_start
          previous_empty_anchor = true
        else
          prior_end = when_arm_consumed_end(arm)
          raise ArgumentError.new("WhenArm has no authenticated consumed extent") unless prior_end
          previous_empty_anchor = false
        end
      end
      if optional_else
        else_arm = children.last
        unless (else_arm.span.start_byte > prior_end && gap_has_line_break?(prior_end, else_arm.span.start_byte)) ||
               (previous_empty_anchor && else_arm.span.start_byte == prior_end)
          raise ArgumentError.new("Case ElseArm must follow its WhenArm children on a new line")
        end
        prior_end = statement_container_consumed_end(else_arm)
        raise ArgumentError.new("ElseArm has no authenticated consumed extent") unless prior_end
        previous_empty_anchor = false
      end
      unless (prior_end < ending.start_byte && gap_has_line_break?(prior_end, ending.start_byte)) ||
             (previous_empty_anchor && prior_end == ending.start_byte)
        raise ArgumentError.new("Case requires a line separator before its closing end")
      end
    end

    private def validate_when_arm!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      header_end = children[0]?.try { |header| when_header_consumed_end(header) }
      body = children[1]?
      body_start = body.try(&.span.start_byte)
      body_empty = body.try { |candidate| candidate.children.empty? } == true
      inline_then = header_end && body_start ? inline_then_gap?(header_end, body_start) : false
      multiline_then = header_end && body_start ? multiline_then_gap?(header_end, body_start) : false
      ordinary_gap = header_end && body_start ? gap_has_line_break?(header_end, body_start) : false
      valid_body_gap = if body_empty
                         ordinary_gap || multiline_then
                       else
                         ordinary_gap || (inline_then && body.try(&.children.size) == 1) || multiline_then
                       end
      unless header_end && plain_wrapper?(node) && children.size == 2 && children[0].kind.when_header? &&
             children[1].kind.when_body? && node.span.start_byte == children[0].span.start_byte &&
             node.span.end_byte == children[1].span.end_byte &&
             valid_body_gap
        raise ArgumentError.new("WhenArm requires one source-owned WhenHeader and following WhenBody")
      end
    end

    private def validate_when_header!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      guarded = node.value == "guard" && @layout.experimental_adamas?
      plain = plain_wrapper?(node, guarded ? "guard" : nil)
      unless plain && (!guarded || children.size >= 2) && !children.empty? && @layout.keyword_matches_at?(node.span.start_byte, "when") &&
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
        if guarded && index == children.size - 2
          condition_end = expression_consumed_end(condition)
          marker = condition_end.try { |finish| @layout.skip_horizontal_only(finish, next_condition.span.start_byte) }
          unless marker && @layout.keyword_token_at?(marker, marker + 2, "if") &&
                 @layout.skip_horizontal_only(marker + 2, next_condition.span.start_byte) == next_condition.span.start_byte
            raise ArgumentError.new("guard must follow its exact if token")
          end
          next
        end
        condition_end = expression_consumed_end(condition)
        comma = condition_end.try { |finish| @layout.skip_horizontal_only(finish, next_condition.span.start_byte) }
        unless comma && comma < next_condition.span.start_byte && @revision.byte_at(comma) == ','.ord.to_u8 &&
               @layout.skip_complete_syntax_trivia(comma + 1, next_condition.span.start_byte) == next_condition.span.start_byte
          raise ArgumentError.new("WhenHeader conditions must be separated by source-owned commas")
        end
      end
    end

    private def validate_statement_body!(node : SyntaxNode, children : Array(SyntaxNode), label : String) : Nil
      if children.empty?
        unless plain_wrapper?(node) && node.span.start_byte == node.span.end_byte
          raise ArgumentError.new("#{label} empty body must be an unadorned zero-width source anchor")
        end
        return
      end

      unless plain_wrapper?(node) && node.span.start_byte == children.first.span.start_byte &&
             node.span.end_byte == children.last.span.end_byte &&
             children.all? { |child| CaseWhenOwnershipValidator.statement_kind?(child.kind) }
        raise ArgumentError.new("#{label} requires one or more admitted direct statements")
      end
      validate_statement_gaps!(children, label)
    end

    private def validate_else_arm!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      keyword = node.name_span
      inline_gap = keyword && !children.empty? &&
                   @layout.skip_horizontal_only(keyword.end_byte, children.first.span.start_byte) ==
                   children.first.span.start_byte
      valid_children = if children.empty?
                         keyword && node.span.end_byte == keyword.end_byte
                       else
                         keyword && node.span.end_byte == children.last.span.end_byte &&
                           keyword.end_byte < children.first.span.start_byte &&
                           (gap_has_line_break?(keyword.end_byte, children.first.span.start_byte) ||
                             (inline_gap && children.size == 1)) &&
                           children.all? { |child| CaseWhenOwnershipValidator.statement_kind?(child.kind) }
                       end
      unless node.name.nil? && node.value.nil? && node.call_form.nil? && !node.path_is_absolute &&
             !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
             node.integer_literal.nil? && keyword && keyword.start_byte == node.span.start_byte &&
             @layout.keyword_span_matches?(keyword, "else") && valid_children
        raise ArgumentError.new("ElseArm requires its exact else token and admitted direct statements")
      end
      validate_statement_gaps!(children, "ElseArm") unless children.empty?
    end

    private def inline_then_gap?(start_byte : Int64, finish_byte : Int64) : Bool
      then_start = @layout.skip_horizontal_only(start_byte, finish_byte)
      return false unless then_start && then_start + "then".bytesize <= finish_byte &&
                          @layout.keyword_matches_at?(then_start, "then")
      @layout.skip_horizontal_only(then_start + "then".bytesize, finish_byte) == finish_byte
    end

    private def multiline_then_gap?(start_byte : Int64, finish_byte : Int64) : Bool
      then_start = @layout.skip_horizontal_only(start_byte, finish_byte)
      return false unless then_start && then_start + "then".bytesize <= finish_byte &&
                          @layout.keyword_matches_at?(then_start, "then")
      trivia_start = then_start + "then".bytesize
      return false unless @layout.skip_complete_syntax_trivia(trivia_start, finish_byte) == finish_byte
      contains_line_break?(trivia_start, finish_byte)
    end

    private def contains_line_break?(start_byte : Int64, finish_byte : Int64) : Bool
      cursor = start_byte
      while cursor < finish_byte
        byte = @revision.byte_at(cursor)
        return true if byte == 0x0a_u8
        if byte == 0x0d_u8 && cursor + 1 < finish_byte && @revision.byte_at(cursor + 1) == 0x0a_u8
          return true
        end
        cursor += 1
      end
      false
    end

    private def validate_statement_gaps!(children : Array(SyntaxNode), label : String) : Nil
      children.each_with_index do |child, index|
        next if index == children.size - 1

        following = children[index + 1]
        child_end = expression_consumed_end(child)
        unless child_end && child.span.end_byte <= child_end && child_end <= following.span.start_byte &&
               gap_has_line_break?(child_end, following.span.start_byte)
          raise ArgumentError.new("#{label} statements require source-owned line separators")
        end
      end
    end

    private def when_header_consumed_end(header : SyntaxNode) : Int64?
      return nil unless header.kind.when_header?
      last_condition_ref = header.children.last?
      return header.span.end_byte unless last_condition_ref
      last_condition = node_for(last_condition_ref)
      return nil unless last_condition && last_condition.span.end_byte == header.span.end_byte
      expression_consumed_end(last_condition)
    end

    private def when_arm_consumed_end(arm : SyntaxNode) : Int64?
      return nil unless arm.kind.when_arm? && arm.children.size == 2
      body = node_for(arm.children[1])
      return nil unless body && body.kind.when_body? && body.span.end_byte == arm.span.end_byte
      return body.span.start_byte if body.children.empty? && body.span.start_byte == body.span.end_byte
      statement_container_consumed_end(body)
    end

    private def when_arm_body(arm : SyntaxNode) : SyntaxNode?
      return nil unless arm.kind.when_arm? && arm.children.size == 2
      body = node_for(arm.children[1])
      body if body && body.kind.when_body?
    end

    private def following_when_stop(
      children : Array(SyntaxNode),
      arm_index : Int32,
      arm_count : Int32,
      optional_else : Bool,
      ending : SourceSpan,
    ) : Tuple(Int64, String)
      if arm_index + 1 < arm_count
        {children[arm_index + 2].span.start_byte, "when"}
      elsif optional_else
        {children.last.span.start_byte, "else"}
      else
        {ending.start_byte, "end"}
      end
    end

    private def valid_empty_when_anchor?(body : SyntaxNode, offset : Int64, word : String) : Bool
      body.span.start_byte == offset && body.span.end_byte == offset &&
        @layout.keyword_matches_at?(offset, word)
    end

    private def statement_container_consumed_end(container : SyntaxNode) : Int64?
      if container.children.empty?
        if container.kind.when_body?
          return container.span.start_byte if container.span.start_byte == container.span.end_byte
        elsif container.kind.else_arm?
          keyword = container.name_span
          return keyword.end_byte if keyword &&
                                     keyword.start_byte == container.span.start_byte &&
                                     keyword.end_byte == container.span.end_byte &&
                                     @layout.keyword_span_matches?(keyword, "else")
        end
        return nil
      end
      first = node_for(container.children.first)
      last = node_for(container.children.last)
      return nil unless first && last && last.span.end_byte == container.span.end_byte
      if container.kind.when_body?
        return nil unless first.span.start_byte == container.span.start_byte
      elsif container.kind.else_arm?
        keyword = container.name_span
        return nil unless keyword && keyword.start_byte == container.span.start_byte &&
                          keyword.end_byte <= first.span.start_byte
      else
        return nil
      end
      expression_consumed_end(last)
    end

    private def expression_consumed_end(node : SyntaxNode) : Int64?
      consumed_end = @layout.expression_consumed_end(node, @nodes)
      return nil unless consumed_end && node.span.end_byte <= consumed_end && consumed_end <= @revision.byte_size
      consumed_end
    end

    private def node_for(ref : NodeRef) : SyntaxNode?
      index = ref.index.to_i32
      return nil if index < 0 || index >= @nodes.size
      node = @nodes[index]?
      node if node && node.ref == ref
    end

    private def parent_node(index : Int32, nodes : Array(SyntaxNode), parent_index : Array(Int32)) : SyntaxNode?
      parent = parent_index[index]
      parent >= 0 ? nodes[parent] : nil
    end

    private def plain_wrapper?(node : SyntaxNode, value : String? = nil) : Bool
      node.name.nil? && node.value == value && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil?
    end

    private def when_condition_node?(kind : SyntaxNodeKind) : Bool
      SyntaxNodeExpressionValidator.ordinary_expression_kind?(kind) || kind.assign? || kind.tuple_pattern?
    end

    private def case_subject_node?(kind : SyntaxNodeKind) : Bool
      SyntaxNodeExpressionValidator.ordinary_expression_kind?(kind) ||
        kind.in?(SyntaxNodeKind::Assign, SyntaxNodeKind::Unless)
    end

    # The case parser refuses every other statement by the same rule, so that an
    # arm never reaches this validator with a node it cannot own.
    def self.statement_kind?(kind : SyntaxNodeKind) : Bool
      SyntaxNodeExpressionValidator.ordinary_expression_kind?(kind) ||
        kind.in?(SyntaxNodeKind::Assign, SyntaxNodeKind::MultiAssign, SyntaxNodeKind::Unless, SyntaxNodeKind::Return,
          SyntaxNodeKind::Break, SyntaxNodeKind::Next, SyntaxNodeKind::FailureReturn)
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
