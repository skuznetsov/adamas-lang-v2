require "./scalar_ir"

module AdamasV2
  # Source forms for the primitives of each hosted export scope.
  private module ScalarExportSyntax
    def self.call_kind(tree : SyntaxTree, node : SyntaxNode, export_kind : ScalarExportKind) : ScalarNodeKind?
      return unless export_kind.borrows_bytes?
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
             when "to_u64"
               ScalarNodeKind::UInt32ToUInt64 if node.child_count == 1
             when "stage"
               ScalarNodeKind::FrameStageOutput if export_kind.hosted_frame? && form.receiver_parenthesized? && node.child_count == 3
             end
      return unless kind
      return if node.children.any? do |child|
                  child_kind = tree.resolve(child).kind
                  child_kind.named_argument? || child_kind.call_argument_splat? || child_kind.block_argument?
                end
      kind
    end

    def self.union_kind(tree : SyntaxTree, node : SyntaxNode) : ScalarNodeKind?
      return unless node.child_count == 2

      target = node.children.last
      case node.kind
      when .cast?
        ScalarNodeKind::UnionWrap if local_union_type?(tree, target)
      when .is_a_predicate?
        case ProjectFunctionInventory.scalar_type(tree, target)
        when ScalarValueType::Int32 then ScalarNodeKind::UnionIsInt32
        when ScalarValueType::Bool  then ScalarNodeKind::UnionIsBool
        end
      end
    end

    private def self.local_union_type?(tree : SyntaxTree, ref : NodeRef) : Bool
      node = tree.resolve(ref)
      return false unless node.kind.union_type? && node.child_count == 2

      left, right = node.children
      first = ProjectFunctionInventory.scalar_type(tree, left)
      second = ProjectFunctionInventory.scalar_type(tree, right)
      (first == ScalarValueType::Int32 && second == ScalarValueType::Bool) ||
        (first == ScalarValueType::Bool && second == ScalarValueType::Int32)
    end

    def self.operands(node : SyntaxNode, kind : ScalarNodeKind) : Array(NodeRef)
      refs = node.children
      return [refs.first] if kind.union_test? || kind.union_wrap?
      # ByteCount.new uses the type path as the constructor receiver.
      kind.byte_count_from_u_int64? ? [refs.last] : refs
    end

    def self.frame_status(tree : SyntaxTree, node : SyntaxNode) : HostedFrameStatus?
      return unless node.kind.path? && !node.path_is_absolute && node.child_count == 2
      owner, member = node.children
      return unless tree.resolve(owner).name == "FrameStatus"
      name = tree.resolve(member).name
      HostedFrameStatus.values.find { |status| status.to_s == name }
    end

    private def self.byte_count_path?(tree : SyntaxTree, ref : NodeRef) : Bool
      path = tree.resolve(ref)
      path.kind.path? && !path.path_is_absolute && path.child_count == 1 &&
        tree.resolve(path.children.first).name == "ByteCount"
    end
  end
end
