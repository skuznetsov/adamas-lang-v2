module AdamasV2
  # Adds one source-owned direct-self While route after legacy transfer routes
  # have failed. It does not grant transfer ownership through arbitrary
  # expression ancestry: only statement Expressions and If/Unless body edges
  # may lead from Break/Next to a direct MethodBody While.
  private class DirectSelfWhileTransferOwnerFact
    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode))
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def self.valid?(
      revision : SourceRevision,
      nodes : Array(SyntaxNode),
      transfer_index : Int32,
      parents : Array(Int32),
    ) : Bool
      new(revision, nodes).valid?(transfer_index, parents)
    end

    def valid?(transfer_index : Int32, parents : Array(Int32)) : Bool
      return false unless parents.size == @nodes.size && valid_index?(transfer_index)
      transfer = @nodes[transfer_index]
      return false unless transfer.kind.in?(SyntaxNodeKind::Break, SyntaxNodeKind::Next)

      current_index = transfer_index
      steps = 0
      while steps < @nodes.size
        parent_index = parents[current_index]?
        return false unless parent_index && valid_index?(parent_index)
        parent = @nodes[parent_index]
        current = @nodes[current_index]
        child_slot = parent.children.index(current.ref) || -1
        return false if child_slot < 0

        if parent.kind.expressions?
          return false unless valid_statement_expressions?(parent_index, parents)
          current_index = parent_index
        elsif parent.kind.in?(SyntaxNodeKind::If, SyntaxNodeKind::Unless)
          return false unless body_child?(parent, child_slot) &&
                              valid_traversed_control_source_edges?(parent_index, parents)
          current_index = parent_index
        elsif parent.kind.while?
          return false unless child_slot == 1 && valid_while_source_shape?(parent_index, parents)
          return direct_method_while_owner?(parent_index, parents)
        else
          return false
        end

        steps += 1
      end
      false
    end

    private def valid_statement_expressions?(index : Int32, parents : Array(Int32)) : Bool
      return false unless valid_index?(index)
      expressions = @nodes[index]
      children = expressions.children
      return false unless expressions.kind.expressions? && children.size >= 2 && plain_node?(expressions)
      return false unless valid_statement_expressions_parent?(index, parents)

      first = child_node(children.first, index, parents)
      last = child_node(children.last, index, parents)
      return false unless first && last &&
                          expressions.span.start_byte == first.span.start_byte &&
                          expressions.span.end_byte == last.span.end_byte

      previous = first
      children[1..].each do |child_ref|
        child = child_node(child_ref, index, parents)
        return false unless child && previous.span.end_byte <= child.span.start_byte &&
                            complete_statement_separator?(previous.span.end_byte, child.span.start_byte)
        previous = child
      end
      true
    end

    private def valid_statement_expressions_parent?(index : Int32, parents : Array(Int32)) : Bool
      parent_index = parents[index]?
      return false unless parent_index && valid_index?(parent_index)
      parent = @nodes[parent_index]
      slot = parent.children.index(@nodes[index].ref) || -1

      if parent.kind.method_body?
        return parent.children.size == 1 && slot == 0
      end

      if parent.kind.while?
        return parent.children.size == 2 && slot == 1
      end

      if parent.kind.in?(SyntaxNodeKind::If, SyntaxNodeKind::Unless)
        return body_child?(parent, slot)
      end

      false
    end

    private def body_child?(control : SyntaxNode, slot : Int32) : Bool
      if control.end_span
        slot.in?(1, 2)
      else
        slot == 1 && SyntaxNodeExpressionValidator.postfix_control_node?(control, resolved_children(control))
      end
    end

    # The general If/Unless validators allow incomplete trivia on some edges.
    # This route authenticates the source edges it traverses without changing
    # the shared control validators or legacy owner routes.
    private def valid_traversed_control_source_edges?(index : Int32, parents : Array(Int32)) : Bool
      return false unless valid_index?(index)
      control = @nodes[index]
      return valid_postfix_control_source_edges?(index, parents) unless control.end_span
      return true if @layout.keyword_matches_at?(control.span.start_byte, "elsif")

      children = control.children
      return false unless children.size == 3
      ending = control.end_span.not_nil!
      condition = child_node(children[0], index, parents)
      then_body = child_node(children[1], index, parents)
      else_body = child_node(children[2], index, parents)
      return false unless condition && then_body && else_body

      # An explicit else (including an attached else-if) is already checked by
      # the ordinary control/If-chain validators. This local predicate covers
      # only the no-else block whose third child is the end-anchored Nop.
      return true unless else_body.kind.nop? && else_body.children.empty? &&
                         else_body.span.start_byte == ending.start_byte &&
                         else_body.span.end_byte == ending.start_byte

      keyword = control.kind.if? ? "if" : "unless"
      keyword_end = control.span.start_byte + keyword.bytesize.to_i64
      control.span.start_byte <= condition.span.start_byte &&
        condition.span.end_byte <= then_body.span.start_byte &&
        then_body.span.end_byte <= ending.start_byte &&
        control.span.end_byte == ending.end_byte &&
        @layout.keyword_matches_at?(control.span.start_byte, keyword) &&
        @layout.skip_complete_syntax_trivia(keyword_end, condition.span.start_byte) == condition.span.start_byte &&
        complete_statement_separator?(condition.span.end_byte, then_body.span.start_byte) &&
        complete_statement_separator?(then_body.span.end_byte, ending.start_byte)
    end

    private def valid_postfix_control_source_edges?(index : Int32, parents : Array(Int32)) : Bool
      control = @nodes[index]
      children = control.children
      return false unless children.size == 3
      condition = child_node(children[0], index, parents)
      then_body = child_node(children[1], index, parents)
      else_body = child_node(children[2], index, parents)
      return false unless condition && then_body && else_body && else_body.kind.nop? &&
                          else_body.children.empty? && else_body.span.start_byte == condition.span.end_byte &&
                          else_body.span.end_byte == condition.span.end_byte &&
                          then_body.span.start_byte == control.span.start_byte &&
                          condition.span.start_byte > then_body.span.start_byte &&
                          condition.span.end_byte == control.span.end_byte

      keyword = control.kind.if? ? "if" : "unless"
      marker = @layout.skip_horizontal_only(then_body.span.end_byte, condition.span.start_byte)
      return false unless marker && then_body.span.end_byte < marker &&
                          @layout.keyword_matches_at?(marker, keyword)

      marker_end = marker + keyword.bytesize.to_i64
      @layout.skip_complete_syntax_trivia(marker_end, condition.span.start_byte) == condition.span.start_byte
    end

    private def direct_method_while_owner?(while_index : Int32, parents : Array(Int32)) : Bool
      while_node = @nodes[while_index]?
      return false unless while_node && while_node.kind.while?
      statement_parent_index = parents[while_index]?
      return false unless statement_parent_index && valid_index?(statement_parent_index)
      statement_parent = @nodes[statement_parent_index]

      method_body_index = if statement_parent.kind.method_body?
                            return false unless statement_parent.children.size == 1 &&
                                                statement_parent.children.first == while_node.ref
                            statement_parent_index
                          elsif statement_parent.kind.expressions?
                            return false unless valid_statement_expressions?(statement_parent_index, parents)
                            body_parent_index = parents[statement_parent_index]?
                            return false unless body_parent_index && valid_index?(body_parent_index)
                            body = @nodes[body_parent_index]
                            return false unless body.kind.method_body? && body.children.size == 1 &&
                                                body.children.first == statement_parent.ref
                            body_parent_index
                          else
                            return false
                          end

      method_index = parents[method_body_index]?
      return false unless method_index && valid_index?(method_index)
      fact = DirectSelfNominalMethodOwnerFact.authenticate(@nodes, @layout, method_index, parents)
      return false unless fact && fact.body_index == method_body_index
      method = @nodes[method_index]
      return false unless method.visibility.nil?

      signature = @nodes[fact.signature_index]?
      body = @nodes[fact.body_index]?
      return false unless signature && body && signature.span.end_byte < body.span.start_byte
      complete_statement_separator?(signature.span.end_byte, body.span.start_byte)
    end

    private def valid_while_source_shape?(index : Int32, parents : Array(Int32)) : Bool
      return false unless valid_index?(index)
      node = @nodes[index]
      return false unless node.kind.while? && node.children.size == 2 && plain_node?(node) &&
                          node.span.end_byte >= node.span.start_byte + 8
      condition = child_node(node.children[0], index, parents)
      body = child_node(node.children[1], index, parents)
      return false unless condition && body && condition.span.start_byte < condition.span.end_byte &&
                          body.span.start_byte < body.span.end_byte

      end_start = node.span.end_byte - 3
      @layout.keyword_matches_at?(node.span.start_byte, "while") &&
        @layout.keyword_matches_at?(end_start, "end") &&
        @layout.skip_complete_syntax_trivia(node.span.start_byte + 5, condition.span.start_byte) == condition.span.start_byte &&
        condition.span.end_byte <= body.span.start_byte &&
        complete_statement_separator?(condition.span.end_byte, body.span.start_byte) &&
        body.span.end_byte <= end_start &&
        complete_statement_separator?(body.span.end_byte, end_start)
    end

    private def complete_statement_separator?(start_byte : Int64, end_byte : Int64) : Bool
      return false unless start_byte < end_byte &&
                          @layout.skip_complete_control_separators(start_byte, end_byte) == end_byte
      actual_control_separator?(start_byte, end_byte)
    end

    private def actual_control_separator?(start_byte : Int64, end_byte : Int64) : Bool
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
          return cursor < end_byte
        else
          return false
        end
      end
      false
    end

    private def child_node(ref : NodeRef, parent_index : Int32, parents : Array(Int32)) : SyntaxNode?
      child_index = ref.index.to_i32
      return nil unless valid_index?(parent_index) && valid_index?(child_index) &&
                        parents[child_index]? == parent_index
      @nodes[ref.index.to_i32]?
    end

    private def resolved_children(node : SyntaxNode) : Array(SyntaxNode)
      node.children.compact_map { |ref| @nodes[ref.index.to_i32]? }
    end

    private def plain_node?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.block_parameters.empty? && node.header_span.nil?
    end

    private def valid_index?(index : Int32) : Bool
      index >= 0 && index < @nodes.size
    end
  end
end
