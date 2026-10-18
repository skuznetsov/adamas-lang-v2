module AdamasV2
  # Authenticates the source edges of a postfix If/Unless control. Callers
  # still decide whether that control is an allowed owner in their route.
  private class PostfixControlSourceEdgeFact
    @nodes : Array(SyntaxNode)
    @layout : SyntaxSourceLayout

    def initialize(@nodes : Array(SyntaxNode), @layout : SyntaxSourceLayout)
    end

    def valid?(index : Int32, parents : Array(Int32)) : Bool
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

      keyword = control.kind.if? ? "if" : "unless"
      marker = @layout.skip_horizontal_only(then_body.span.end_byte, condition.span.start_byte)
      return false unless marker && then_body.span.end_byte < marker &&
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
