require "./scalar_ir"

module AdamasV2
  # These are source-resolved primitives in the borrowed export scope.
  # The type receiver of ByteCount.new is authority syntax, not an operand.
  private module ScalarBorrowedBytesSyntax
    def self.call_kind(tree : SyntaxTree, node : SyntaxNode) : ScalarNodeKind?
      form = node.call_form
      return unless form && form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)

      kind = case node.name
             when "new"
               if form.receiver_parenthesized? && node.child_count == 2 && byte_count_path?(tree, node.children.first)
                 ScalarNodeKind::ByteCountFromUInt64
               end
             when "start", "size", "null?"
               return unless node.child_count == 1
               case node.name
               when "start" then ScalarNodeKind::BorrowedBytesStart
               when "size"  then ScalarNodeKind::BorrowedBytesSize
               else              ScalarNodeKind::BorrowedBytesNull
               end
             when "read_u16_be"
               ScalarNodeKind::BorrowedReadU16BE if form.receiver_parenthesized? && node.child_count == 3
             end
      return unless kind
      return if node.children.any? do |child|
                  child_kind = tree.resolve(child).kind
                  child_kind.named_argument? || child_kind.call_argument_splat? || child_kind.block_argument?
                end
      kind
    end

    def self.operands(node : SyntaxNode, kind : ScalarNodeKind) : Array(NodeRef)
      refs = node.children
      kind.byte_count_from_u_int64? ? [refs.last] : refs
    end

    private def self.byte_count_path?(tree : SyntaxTree, ref : NodeRef) : Bool
      path = tree.resolve(ref)
      path.kind.path? && !path.path_is_absolute && path.child_count == 1 &&
        tree.resolve(path.children.first).name == "ByteCount"
    end
  end
end
