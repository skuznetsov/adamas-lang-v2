module AdamasV2
  # Authenticates the source edges of a postfix If/Unless control. Callers
  # still decide whether that control is an allowed owner in their route.
  private class PostfixControlSourceEdgeFact
    @nodes : Array(SyntaxNode)
    @layout : SyntaxSourceLayout

    def initialize(@nodes : Array(SyntaxNode), @layout : SyntaxSourceLayout)
    end

    def valid?(index : Int32, parents : Array(Int32)) : Bool
      valid_layout?(index, parents, include_consumed_body_delimiter: false)
    end

    # Some admitted Break/Next payloads consume an adjacent closing delimiter
    # without including it in their raw node span. This opt-in path authenticates
    # the postfix edge from that exact source-owned consumed extent.
    def valid_after_consumed_body_delimiter?(index : Int32, parents : Array(Int32)) : Bool
      valid_layout?(index, parents, include_consumed_body_delimiter: true)
    end

    private def valid_layout?(
      index : Int32,
      parents : Array(Int32),
      include_consumed_body_delimiter : Bool,
    ) : Bool
      return false unless parents.size == @nodes.size && valid_index?(index)
      control = @nodes[index]
      return false unless control.kind.in?(SyntaxNodeKind::If, SyntaxNodeKind::Unless) && control.end_span.nil?
      return false unless control.children.size == 3

      children = resolved_children(index, parents)
      return false unless children && SyntaxNodeExpressionValidator.postfix_control_node?(control, children)
      condition = children[0]
      then_body = children[1]
      else_body = children[2]
      return false unless else_body.kind.nop? && else_body.children.empty? &&
                          else_body.span.start_byte == condition.span.end_byte &&
                          else_body.span.end_byte == condition.span.end_byte &&
                          then_body.span.start_byte == control.span.start_byte &&
                          condition.span.start_byte > then_body.span.start_byte &&
                          condition.span.end_byte == control.span.end_byte

      marker_start = then_body.span.end_byte
      if include_consumed_body_delimiter
        consumed_end = @layout.expression_consumed_end(then_body, @nodes)
        return false unless consumed_end && consumed_end > then_body.span.end_byte &&
                            consumed_end <= condition.span.start_byte
        marker_start = consumed_end
      end

      keyword = control.kind.if? ? "if" : "unless"
      marker = @layout.skip_horizontal_only(marker_start, condition.span.start_byte)
      return false unless marker && marker_start < marker &&
                          @layout.keyword_matches_at?(marker, keyword)

      marker_end = marker + keyword.bytesize.to_i64
      @layout.skip_complete_syntax_trivia(marker_end, condition.span.start_byte) == condition.span.start_byte
    end

    private def resolved_children(index : Int32, parents : Array(Int32)) : Array(SyntaxNode)?
      return nil unless parents.size == @nodes.size && valid_index?(index)

      children = [] of SyntaxNode
      @nodes[index].children.each do |ref|
        child = child_node(ref, index, parents)
        return nil unless child
        children << child
      end
      children
    end

    private def child_node(ref : NodeRef, parent_index : Int32, parents : Array(Int32)) : SyntaxNode?
      child_index = ref.index.to_i32
      return nil unless valid_index?(parent_index) && valid_index?(child_index) &&
                        parents[child_index]? == parent_index
      @nodes[child_index]?
    end

    private def valid_index?(index : Int32) : Bool
      index >= 0 && index < @nodes.size
    end
  end
end
