require "set"

module AdamasV2
  # Grants Return only through ordinary callable-body statement edges while a
  # source-authenticated While is an ancestor. If/elsif preflight facts remain
  # provisional; SyntaxTreeValidator invokes the final pass after the existing
  # IfChainOwnershipValidator has sealed exact member refs.
  private class ReturnWhileOwnershipValidator
    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @source_index : IfChainSourceIndex
    @prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator
    @layout : SyntaxSourceLayout
    @postfix_control_source_edge_fact : PostfixControlSourceEdgeFact

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @source_index : IfChainSourceIndex,
      prefix_loop_source_shape_validator : PrefixLoopSourceShapeValidator? = nil,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @prefix_loop_source_shape_validator = prefix_loop_source_shape_validator ||
                                            PrefixLoopSourceShapeValidator.new(@revision, @layout, @nodes, @source_index)
      @postfix_control_source_edge_fact = PostfixControlSourceEdgeFact.new(@nodes, @layout)
    end

    # Called before arena publication. It is a refusal preflight, not an
    # ownership grant: the immutable-tree pass repeats the walk after all
    # existing owner checks and requires the sealed If-chain member set.
    def first_unadmitted : SyntaxNode?
      parents = parent_index
      # Invalid refs/parents are rejected by the normal arena checks before
      # this preflight can publish a tree; do not infer ancestry from a bad map.
      return nil unless valid_parent_index?(parents)

      @nodes.each_with_index do |node, index|
        next unless node.kind.return?
        next unless has_while_ancestor?(index.to_i32, parents)
        return node unless admitted_return?(index.to_i32, parents, nil)
      end
      nil
    end

    def validate_ownership!(parents : Array(Int32), sealed_if_chain_members : Set(NodeRef)) : Nil
      raise ArgumentError.new("Return/While parent map must cover the complete syntax arena") unless valid_parent_index?(parents)

      @nodes.each_with_index do |node, index|
        next unless node.kind.return?
        next unless has_while_ancestor?(index.to_i32, parents)
        unless admitted_return?(index.to_i32, parents, sealed_if_chain_members)
          raise ArgumentError.new("Return inside While requires a sealed source-authenticated callable or nominal-method statement owner")
        end
      end
    end

    # Root callables use the existing FunctionDef/MethodDef AST shapes. This
    # authenticates the precise source owner for signature/type-slot checks and
    # Return/While; it grants no nominal method capabilities.
    def valid_root_callable_owner?(callable_index : Int32, parents : Array(Int32)) : Bool
      return false unless valid_parent_index?(parents)
      return false if callable_index < 0 || callable_index >= @nodes.size
      callable = @nodes[callable_index]?
      return false unless callable && callable.kind.in?(SyntaxNodeKind::FunctionDef, SyntaxNodeKind::MethodDef)
      return false unless current_revision_spans?(callable)

      signature_kind = callable.kind.function_def? ? SyntaxNodeKind::FunctionSignature : SyntaxNodeKind::MethodSignature
      body_kind = callable.kind.function_def? ? SyntaxNodeKind::FunctionBody : SyntaxNodeKind::MethodBody
      return false unless callable.children.size == 2
      signature = @nodes[callable.children[0].index.to_i32]?
      body = @nodes[callable.children[1].index.to_i32]?
      return false unless signature && body && signature.kind == signature_kind && body.kind == body_kind &&
                          parents[signature.ref.index.to_i32]? == callable_index &&
                          parents[body.ref.index.to_i32]? == callable_index && body.children.size <= 1 &&
                          current_revision_spans?(signature) && current_revision_spans?(body)

      member_index = callable_index
      callable_parent = parents[callable_index]?
      return false unless callable_parent
      if callable_parent >= 0 && @nodes[callable_parent].kind.visibility_modifier?
        return false unless callable.kind.method_def? && valid_root_visibility_wrapper?(@nodes[callable_parent], callable)
        member_index = callable_parent
      elsif callable.kind.method_def? && callable_parent >= 0
        # A root MethodDef may be a direct root statement, but a nominal body
        # or any other source owner must use its established owner validator.
        return false unless @nodes[callable_parent].kind.expressions?
      end

      root_index = @root.index.to_i32
      root = @nodes[root_index]?
      return false unless root
      rooted = member_index == root_index ||
               (root.kind.expressions? && parents[member_index]? == root_index)
      return false unless rooted

      ending_start = callable.span.end_byte - "end".bytesize.to_i64
      return false unless ending_start >= callable.span.start_byte &&
                          @layout.keyword_matches_at?(callable.span.start_byte, "def") &&
                          exact_source_text?(ending_start, callable.span.end_byte, "end") &&
                          @layout.keyword_matches_at?(ending_start, "end")
      if callable.kind.method_def?
        ending_span = callable.end_span
        return false unless ending_span && ending_span.start_byte == ending_start &&
                            ending_span.end_byte == callable.span.end_byte &&
                            @layout.keyword_span_matches?(ending_span, "end")
      else
        return false if callable.end_span
      end

      name = callable.name
      name_span = callable.name_span
      definition_keyword_end = callable.span.start_byte + "def".bytesize.to_i64
      return false unless name && name_span && current_revision_span?(name_span) &&
                          @layout.span_matches?(name_span, name) &&
                          @layout.skip_complete_syntax_trivia(definition_keyword_end, name_span.start_byte) == name_span.start_byte &&
                          callable.span.start_byte < name_span.start_byte &&
                          name_span.end_byte <= signature.span.start_byte

      signature_start = signature.span.start_byte
      signature_end = signature.span.end_byte
      body_start = body.span.start_byte
      body_end = body.span.end_byte
      return false unless signature_start >= name_span.end_byte && signature_end >= signature_start &&
                          signature_end <= body_start && body_end <= ending_start &&
                          valid_signature_opening?(name_span.end_byte, signature_start) &&
                          @layout.complete_statement_separator_gap?(signature_end, body_start)

      if body_ref = body.children.first?
        body_expression = @nodes[body_ref.index.to_i32]?
        return false unless body_expression && body_expression.span.start_byte == body_start &&
                            body_expression.span.end_byte == body_end
      else
        return false unless body_start == ending_start && body_end == ending_start
      end
      true
    rescue ArgumentError
      false
    end

    private def valid_parent_index?(parents : Array(Int32)) : Bool
      parents.size == @nodes.size && @root.index >= 0 && @root.index < @nodes.size && parents[@root.index.to_i32] == -1
    end

    private def parent_index : Array(Int32)
      parents = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each do |child|
          child_index = child.index.to_i32
          return [] of Int32 if child_index < 0 || child_index >= @nodes.size || parents[child_index] != -1
          parents[child_index] = parent.to_i32
        end
      end
      parents
    end

    private def has_while_ancestor?(index : Int32, parents : Array(Int32)) : Bool
      current = index
      remaining = @nodes.size
      while remaining > 0
        remaining -= 1
        parent_index = parents[current]?
        return false unless parent_index && parent_index >= 0
        parent = @nodes[parent_index]?
        return false unless parent
        return true if parent.kind.while? || parent.kind.until?
        current = parent_index
      end
      false
    end

    private def admitted_return?(index : Int32, parents : Array(Int32), sealed : Set(NodeRef)?) : Bool
      return false unless valid_return_shape?(@nodes[index]?)
      current = index
      saw_while = false
      remaining = @nodes.size

      while remaining > 0
        remaining -= 1
        parent_index = parents[current]?
        return false unless parent_index && parent_index >= 0
        parent = @nodes[parent_index]?
        child = @nodes[current]?
        return false unless parent && child
        child_slot = parent.children.index(child.ref)
        return false unless child_slot

        if parent.kind.expressions?
          return false unless valid_expression_statement_sequence?(parent, child_slot)
          current = parent_index
          next
        end

        if parent.kind.if? || parent.kind.unless?
          if parent.end_span.nil?
            return false unless child_slot == 1 &&
                                @postfix_control_source_edge_fact.valid?(parent_index, parents)
            current = parent_index
            next
          end
          return false unless parent.children.size == 3
          return false unless valid_source_if_member?(parent, parents, sealed)
          if child_slot == 1
            current = parent_index
            next
          end
          return false unless child_slot == 2 &&
                              (linked_elsif_body?(parent, child) || explicit_else_body?(parent, child, parents))
          current = parent_index
          next
        end

        if parent.kind.while? || parent.kind.until?
          return false unless child_slot == 1 && parent.children.size == 2 &&
                              @prefix_loop_source_shape_validator.valid_loop?(parent)
          saw_while = true
          current = parent_index
          next
        end

        if parent.kind.method_body? || parent.kind.function_body?
          return false unless saw_while && child_slot == 0 && parent.children.size == 1
          method_index = parents[parent_index]?
          return false unless method_index && method_index >= 0
          callable = @nodes[method_index]?
          return false unless callable && callable.children.last? == parent.ref
          return valid_root_callable_owner?(method_index, parents) ||
            (parent.kind.method_body? && valid_method_owner?(method_index, parents))
        end

        # Callback/function bodies, conditions, assignments, calls, arguments,
        # indexes, and all unlisted expression edges deliberately stop here.
        return false
      end
      false
    end

    # The general Expressions validator intentionally checks only shape and
    # ordered spans. On this Return-bearing statement route, authenticate every
    # sibling gap so an unmatched control keyword cannot be hidden between the
    # While and a later method statement.
    private def valid_expression_statement_sequence?(parent : SyntaxNode, child_slot : Int32) : Bool
      return false if parent.children.size < 2 || child_slot < 0 || child_slot >= parent.children.size

      previous_end : Int64? = nil
      parent.children.each do |child_ref|
        child = @nodes[child_ref.index.to_i32]?
        return false unless child
        if start_byte = previous_end
          return false unless @layout.skip_complete_control_separators(start_byte, child.span.start_byte) == child.span.start_byte &&
                              has_control_separator?(start_byte, child.span.start_byte)
        end
        previous_end = child.span.end_byte
      end
      true
    end

    private def valid_return_shape?(node : SyntaxNode?) : Bool
      return false unless node && node.kind.return? && node.name.nil? && node.value.nil? &&
                          node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute &&
                          !node.is_struct && !node.is_abstract && node.visibility.nil? &&
                          node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty? &&
                          node.children.size <= 1 && @layout.keyword_matches_at?(node.span.start_byte, "return")
      keyword_end = node.span.start_byte + "return".bytesize.to_i64
      return false unless node.span.end_byte >= keyword_end
      if value_ref = node.children.first?
        value = @nodes[value_ref.index.to_i32]?
        return false unless value && value.span.start_byte >= keyword_end &&
                            @layout.skip_complete_syntax_trivia(keyword_end, value.span.start_byte) == value.span.start_byte &&
                            node.span.end_byte == value.span.end_byte
      else
        return false unless node.span.end_byte == keyword_end
      end
      true
    end

    private def valid_source_if_member?(
      node : SyntaxNode,
      parents : Array(Int32),
      sealed : Set(NodeRef)?,
    ) : Bool
      member = @source_index.member_at(node.span.start_byte)
      return valid_ordinary_control_source?(node) unless member
      control = @source_index.control_at(member.control_start_byte)
      return false unless node.kind.if? && control && member.end_end_byte == node.span.end_byte &&
                          exact_end_span?(node.end_span, member.end_start_byte, member.end_end_byte) &&
                          node.children.size == 3
      spelling = member.root? ? "if" : "elsif"
      return false unless @layout.keyword_matches_at?(member.start_byte, spelling) &&
                          member.keyword_end_byte == member.start_byte + spelling.bytesize.to_i64
      condition = @nodes[node.children[0].index.to_i32]?
      then_body = @nodes[node.children[1].index.to_i32]?
      branch = @nodes[node.children[2].index.to_i32]?
      return false unless condition && then_body && branch &&
                          @layout.skip_complete_syntax_trivia(member.keyword_end_byte, condition.span.start_byte) == condition.span.start_byte &&
                          has_control_separator?(condition.span.end_byte, then_body.span.start_byte)

      if member.outgoing?
        outgoing = member.outgoing_marker_start_byte
        following = outgoing && @source_index.member_at(outgoing)
        outgoing_end = member.outgoing_marker_end_byte
        branch_end_span = branch.end_span
        return false unless outgoing && outgoing_end && following &&
                            @layout.keyword_matches_at?(outgoing, "elsif") &&
                            outgoing_end == outgoing + "elsif".bytesize.to_i64 &&
                            following.control_start_byte == member.control_start_byte &&
                            following.member_index == member.member_index + 1 &&
                            following.incoming_marker_start_byte == outgoing &&
                            following.start_byte == branch.span.start_byte &&
                            branch.kind.if? && branch_end_span &&
                            branch_end_span.start_byte == member.end_start_byte &&
                            branch_end_span.end_byte == member.end_end_byte &&
                            has_control_separator?(then_body.span.end_byte, outgoing)
      elsif member.explicit_else?
        else_start = member.final_else_marker_start_byte
        else_end = member.final_else_marker_end_byte
        return false unless member.terminal? && else_start && else_end &&
                            @layout.keyword_matches_at?(else_start, "else") &&
                            else_end == else_start + "else".bytesize.to_i64 &&
                            branch.span.start_byte < branch.span.end_byte &&
                            @layout.skip_complete_control_separators(else_end, branch.span.start_byte) == branch.span.start_byte &&
                            has_control_separator?(else_end, branch.span.start_byte) &&
                            has_control_separator?(branch.span.end_byte, member.end_start_byte)
      else
        return false unless branch.kind.nop? && branch.children.empty? &&
                            branch.span.start_byte == member.end_start_byte &&
                            branch.span.end_byte == member.end_start_byte &&
                            has_control_separator?(then_body.span.end_byte, member.end_start_byte)
      end

      if sealed
        return false unless sealed.includes?(node.ref)
      end
      true
    end

    # The source index contains only complete controls with an elsif member.
    # Its absence is not evidence that an arbitrary If/Unless-shaped node is
    # ordinary: authenticate the exact opener, end, condition/body boundary,
    # and either an end-anchored empty arm or an explicit source else arm.
    private def valid_ordinary_control_source?(node : SyntaxNode) : Bool
      return false unless node.kind.if? || node.kind.unless?
      return false unless node.children.size == 3

      ending = node.end_span
      return false unless ending && ending.end_byte == node.span.end_byte &&
                          @layout.keyword_span_matches?(ending, "end")

      opener = node.kind.if? ? "if" : "unless"
      return false unless @layout.keyword_matches_at?(node.span.start_byte, opener)
      opener_end = node.span.start_byte + opener.bytesize.to_i64
      condition = @nodes[node.children[0].index.to_i32]?
      then_body = @nodes[node.children[1].index.to_i32]?
      branch = @nodes[node.children[2].index.to_i32]?
      return false unless condition && then_body && branch &&
                          @layout.skip_complete_syntax_trivia(opener_end, condition.span.start_byte) == condition.span.start_byte &&
                          source_statement_starts_at?(condition.span.start_byte) &&
                          condition.span.end_byte <= then_body.span.start_byte &&
                          @layout.skip_complete_control_separators(condition.span.end_byte, then_body.span.start_byte) == then_body.span.start_byte &&
                          has_control_separator?(condition.span.end_byte, then_body.span.start_byte) &&
                          (then_body.kind.nop? || source_statement_starts_at?(then_body.span.start_byte))

      if branch.kind.nop?
        return false unless branch.children.empty? &&
                            branch.span.start_byte == ending.start_byte &&
                            branch.span.end_byte == ending.start_byte
        if then_body.kind.nop?
          return then_body.children.empty? &&
            then_body.span.start_byte == ending.start_byte &&
            then_body.span.end_byte == ending.start_byte
        end
        return then_body.span.end_byte <= ending.start_byte &&
          @layout.skip_complete_control_separators(then_body.span.end_byte, ending.start_byte) == ending.start_byte &&
          has_control_separator?(then_body.span.end_byte, ending.start_byte)
      end

      return false unless branch.span.start_byte < branch.span.end_byte &&
                          branch.span.end_byte <= ending.start_byte &&
                          source_statement_starts_at?(branch.span.start_byte)
      else_start = if then_body.kind.nop?
                     return false unless then_body.children.empty? &&
                                         then_body.span.start_byte == then_body.span.end_byte
                     then_body.span.start_byte
                   else
                     marker = @layout.skip_complete_control_separators(then_body.span.end_byte, branch.span.start_byte)
                     return false unless marker &&
                                         has_control_separator?(then_body.span.end_byte, marker)
                     marker
                   end
      return false unless else_start + "else".bytesize.to_i64 <= branch.span.start_byte &&
                          @layout.keyword_matches_at?(else_start, "else")
      else_end = else_start + "else".bytesize.to_i64
      @layout.skip_complete_control_separators(else_end, branch.span.start_byte) == branch.span.start_byte &&
        has_control_separator?(else_end, branch.span.start_byte) &&
        @layout.skip_complete_control_separators(branch.span.end_byte, ending.start_byte) == ending.start_byte &&
        has_control_separator?(branch.span.end_byte, ending.start_byte)
    end

    private def source_statement_starts_at?(start_byte : Int64) : Bool
      return false if start_byte < 0 || start_byte >= @revision.byte_size
      @layout.skip_complete_control_separators(start_byte, start_byte + 1) == start_byte
    end

    private def linked_elsif_body?(control : SyntaxNode, body : SyntaxNode) : Bool
      return false unless control.kind.if? && control.children.size == 3 &&
                          control.children[2] == body.ref
      member = @source_index.member_at(control.span.start_byte)
      return false unless member && member.outgoing?
      marker_start = member.outgoing_marker_start_byte
      marker_end = member.outgoing_marker_end_byte
      following = marker_start && @source_index.member_at(marker_start)
      body_end_span = body.end_span
      return false unless marker_start && marker_end && following &&
                          @layout.keyword_matches_at?(marker_start, "elsif") &&
                          marker_end == marker_start + "elsif".bytesize.to_i64 &&
                          following.control_start_byte == member.control_start_byte &&
                          following.member_index == member.member_index + 1 &&
                          following.incoming_marker_start_byte == marker_start &&
                          following.start_byte == body.span.start_byte &&
                          body.kind.if? && body_end_span &&
                          body_end_span.start_byte == member.end_start_byte &&
                          body_end_span.end_byte == member.end_end_byte
      then_body = @nodes[control.children[1].index.to_i32]?
      return false unless then_body
      has_control_separator?(then_body.span.end_byte, marker_start)
    end

    private def explicit_else_body?(control : SyntaxNode, body : SyntaxNode, parents : Array(Int32)) : Bool
      return false unless control.children.size == 3 && body.ref == control.children[2] &&
                          body.span.start_byte < body.span.end_byte
      if member = @source_index.member_at(control.span.start_byte)
        return false unless valid_source_if_member?(control, parents, nil) && member.terminal? && member.explicit_else?
        return true
      end
      valid_ordinary_control_source?(control)
    end

    private def valid_method_owner?(method_index : Int32, parents : Array(Int32)) : Bool
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def?
      ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout).valid?(
        method_index,
        parents,
        allow_visibility_wrapper: true
      ) || DirectSelfNominalMethodOwnerValidator.new(@nodes, @layout).valid?(method_index, parents)
    end

    private def current_revision_span?(span : SourceSpan) : Bool
      span.validate_for!(@revision)
      span.start_byte >= 0 && span.start_byte <= span.end_byte && span.end_byte <= @revision.byte_size
    rescue ArgumentError
      false
    end

    private def current_revision_spans?(node : SyntaxNode) : Bool
      return false unless current_revision_span?(node.span)
      return false if node.name_span && !current_revision_span?(node.name_span.not_nil!)
      return false if node.end_span && !current_revision_span?(node.end_span.not_nil!)
      true
    end

    private def valid_signature_opening?(name_end : Int64, signature_start : Int64) : Bool
      return false if name_end > signature_start
      return false unless @layout.skip_complete_syntax_trivia(name_end, signature_start) == signature_start
      return true if name_end == signature_start

      byte = @revision.byte_at(signature_start)
      byte.in?('('.ord.to_u8, ':'.ord.to_u8)
    end

    private def exact_source_text?(start_byte : Int64, end_byte : Int64, spelling : String) : Bool
      return false unless start_byte >= 0 && end_byte >= start_byte && end_byte <= @revision.byte_size &&
                          end_byte - start_byte == spelling.bytesize
      spelling.to_slice.each_with_index.all? do |byte, index|
        @revision.byte_at(start_byte + index.to_i64) == byte
      end
    end

    private def valid_root_visibility_wrapper?(wrapper : SyntaxNode, callable : SyntaxNode) : Bool
      return false unless wrapper.kind.visibility_modifier? && wrapper.children.size == 1 &&
                          wrapper.children.first == callable.ref && wrapper.span.end_byte == callable.span.end_byte &&
                          current_revision_spans?(wrapper)
      visibility = wrapper.visibility
      return false unless visibility && (visibility.private? || visibility.protected?)
      keyword = visibility.private? ? "private" : "protected"
      return false unless @layout.keyword_matches_at?(wrapper.span.start_byte, keyword)
      keyword_end = wrapper.span.start_byte + keyword.bytesize.to_i64
      callable.span.start_byte > keyword_end &&
        @layout.skip_horizontal_only(keyword_end, callable.span.start_byte) == callable.span.start_byte
    end

    private def has_control_separator?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte < 0 || start_byte >= end_byte || end_byte > @revision.byte_size
      cursor = start_byte
      while cursor < end_byte
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8
          cursor += 1
        when 0x0a_u8, 0x3b_u8
          return true
        when 0x0d_u8
          return cursor + 1 < end_byte && @revision.byte_at(cursor + 1) == 0x0a_u8
        when 0x23_u8
          cursor += 1
          while cursor < end_byte && @revision.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
          return true if cursor < end_byte
        else
          return false
        end
      end
      false
    end

    private def exact_end_span?(span : SourceSpan?, start_byte : Int64, end_byte : Int64) : Bool
      return false unless span
      span.start_byte == start_byte && span.end_byte == end_byte
    end
  end
end
