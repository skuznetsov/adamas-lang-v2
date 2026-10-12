module AdamasV2
  # Grants the attached-block exception only when source bytes and the complete
  # parser tree agree on one direct do/end callback hop and its nominal method
  # owner. This is not a general Block expression-ancestor route.
  private class NamedCallArgumentsCallBlockOwnerValidator
    ERROR = "named call arguments require one direct nominal do-block owner"

    @nodes : Array(SyntaxNode)
    @source_index : NamedCallArgumentsSourceIndex
    @layout : SyntaxSourceLayout
    @revision : SourceRevision
    @begin_rescue_owner : BeginRescueOwnershipValidator?

    def initialize(
      @nodes : Array(SyntaxNode),
      @source_index : NamedCallArgumentsSourceIndex,
      @layout : SyntaxSourceLayout,
      @revision : SourceRevision,
    )
      @begin_rescue_owner = nil.as(BeginRescueOwnershipValidator?)
    end

    # ParseSession calls this before publishing the arena. Expected owner
    # failures become a typed, tree-free Unsupported result rather than a
    # SyntaxTree constructor exception.
    def first_unadmitted : SyntaxNode?
      first_argument = @nodes.find(&.kind.named_argument?)
      return nil unless first_argument
      return first_argument unless @source_index.complete?

      parent_index, parent_slot = build_parent_routes
      @nodes.each_with_index do |argument, index|
        next unless argument.kind.named_argument?
        key = argument.name_span
        return argument unless key
        occurrence = @source_index.occurrence_at(key.start_byte)
        return argument unless occurrence

        call_parent = parent_index[index]?
        return argument unless call_parent && call_parent >= 0
        call = @nodes[call_parent]?
        return argument unless call && call.kind.call?

        next unless requires_attached_route?(call, occurrence, parent_index)
        return argument unless valid_attached_occurrence?(call, occurrence, parent_index, parent_slot)
      end
      nil
    end

    def requires_attached_route?(
      call : SyntaxNode,
      occurrence : NamedCallArgumentsOccurrenceFact,
      parent_index : Array(Int32),
    ) : Bool
      return true if @source_index.inside_do_body?(occurrence.call_span)

      if call.call_form.try(&.receiver_parenthesized?) == true
        receiver = call.children.first?.try { |ref| @nodes[ref.index.to_i32]? }
        return true if receiver && receiver.kind.path?
      end

      current_index = call.ref.index.to_i32
      while parent = parent_index[current_index]?
        break if parent < 0
        parent_node = @nodes[parent]?
        return true if parent_node && parent_node.kind.in?(SyntaxNodeKind::Block, SyntaxNodeKind::CallWithBlock)
        current_index = parent
      end
      false
    end

    def validate_attached_occurrence!(
      call : SyntaxNode,
      occurrence : NamedCallArgumentsOccurrenceFact,
      parent_index : Array(Int32),
    ) : Nil
      return unless requires_attached_route?(call, occurrence, parent_index)

      parent_slot = build_parent_slots
      unless valid_attached_occurrence?(call, occurrence, parent_index, parent_slot)
        raise ArgumentError.new(ERROR)
      end
    end

    private def valid_attached_occurrence?(
      call : SyntaxNode,
      occurrence : NamedCallArgumentsOccurrenceFact,
      parent_index : Array(Int32),
      parent_slot : Array(Int32),
    ) : Bool
      call_parent_index = parent_index[call.ref.index.to_i32]?
      return false unless call_parent_index && call_parent_index >= 0
      target_parent = @nodes[call_parent_index]?
      return false unless target_parent

      if target_parent.kind.begin_rescue?
        owner = begin_rescue_owner(parent_index, parent_slot)
        return !!(owner && owner.valid_assignment_protected_named_call?(
          call,
          occurrence.call_span,
          parent_index,
          parent_slot
        ))
      end

      block_index = if target_parent.kind.block? && target_parent.children.includes?(call.ref)
                      call_parent_index
                    elsif target_parent.kind.assign? && valid_assignment_rhs?(target_parent, call, parent_index, parent_slot)
                      parent_index[call_parent_index]?
                    else
                      nil
                    end
      return false unless block_index && block_index >= 0
      block = @nodes[block_index]?
      return false unless block && block.kind.block?

      call_block_index = parent_index[block_index]?
      return false unless call_block_index && call_block_index >= 0 && parent_slot[block_index]? == 1
      call_block = @nodes[call_block_index]?
      return false unless call_block && call_block.kind.call_with_block? && call_block.children.size == 2 &&
                          call_block.children[1] == block.ref && valid_outer_call?(call_block)
      return false unless @source_index.do_block_owns_body_span?(block.span, occurrence.call_span)

      method_body_index = method_body_for_call_block(call_block_index, parent_index, parent_slot)
      return false unless method_body_index
      method_index = parent_index[method_body_index]?
      return false unless method_index && method_index >= 0
      owner_validator = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      owner_validator.valid?(method_index, parent_index, allow_visibility_wrapper: true) &&
        valid_receiver_free_source_owner?(method_index, parent_index)
    end

    private def begin_rescue_owner(
      parent_index : Array(Int32),
      parent_slot : Array(Int32),
    ) : BeginRescueOwnershipValidator?
      return @begin_rescue_owner if @begin_rescue_owner
      return nil unless parent_index.size == @nodes.size && parent_slot.size == @nodes.size

      roots = [] of Int32
      parent_index.each_with_index do |parent, index|
        slot = parent_slot[index]?
        return nil unless slot
        if parent == -1
          return nil unless slot == -1
          roots << index.to_i32
        else
          return nil unless parent >= 0 && parent < @nodes.size && slot >= 0
        end
      end
      return nil unless roots.size == 1

      root_node = @nodes[roots.first]?
      return nil unless root_node
      root = root_node.ref
      source_index = BeginRescueSourceIndex.new(@revision, @source_index)
      @begin_rescue_owner = BeginRescueOwnershipValidator.new(@revision, @nodes, root, source_index)
    end

    private def valid_receiver_free_source_owner?(method_index : Int32, parent_index : Array(Int32)) : Bool
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def? && method.children.size == 2 &&
                          method.children[0].index.to_i32 >= 0
      signature = @nodes[method.children[0].index.to_i32]?
      name_span = method.name_span
      name = method.name
      return false unless signature && signature.kind.method_signature? && name && name_span &&
                          @layout.span_matches?(name_span, name) &&
                          @layout.span_matches_at?(method.span.start_byte, "def") &&
                          @layout.skip_complete_syntax_trivia(method.span.start_byte + 3, name_span.start_byte) == name_span.start_byte &&
                          name_span.end_byte <= signature.span.start_byte &&
                          @layout.skip_complete_syntax_trivia(name_span.end_byte, signature.span.start_byte) == signature.span.start_byte

      method_parent = parent_index[method_index]?
      return false unless method_parent
      return true if method_parent >= 0 && @nodes[method_parent].kind.visibility_modifier?
      return false unless method_parent >= 0 && @nodes[method_parent].kind.nominal_body?

      # The base owner validator authenticates a present wrapper. This reverse
      # check prevents a candidate from deleting a source-authored same-line
      # private/protected wrapper and promoting the MethodDef to a direct member.
      !same_line_visibility_prefix?(method.span.start_byte)
    end

    private def same_line_visibility_prefix?(method_start : Int64) : Bool
      bytes = @revision.bytes
      line_start = method_start.to_i32
      while line_start > 0 && bytes[line_start - 1] != '\n'.ord.to_u8
        line_start -= 1
      end
      prefix_end = method_start.to_i32
      while prefix_end > line_start && bytes[prefix_end - 1].in?(0x20_u8, 0x09_u8)
        prefix_end -= 1
      end
      prefix_start = line_start
      while prefix_start < prefix_end && bytes[prefix_start].in?(0x20_u8, 0x09_u8)
        prefix_start += 1
      end
      prefix = String.new(bytes[prefix_start...prefix_end])
      prefix.in?("private", "protected")
    end

    private def valid_assignment_rhs?(
      assignment : SyntaxNode,
      call : SyntaxNode,
      parent_index : Array(Int32),
      parent_slot : Array(Int32),
    ) : Bool
      return false unless assignment.children.size == 2 && parent_slot[call.ref.index.to_i32]? == 1 &&
                          assignment.children[1] == call.ref
      target = @nodes[assignment.children[0].index.to_i32]?
      return false unless target && target.kind.var? && target.children.empty?
      block_parent = parent_index[assignment.ref.index.to_i32]?
      assignment_slot = parent_slot[assignment.ref.index.to_i32]?
      return false unless block_parent && block_parent >= 0 && assignment_slot && assignment_slot >= 0
      block = @nodes[block_parent]?
      !!(block && block.kind.block? && block.children.includes?(assignment.ref))
    end

    private def valid_outer_call?(call_block : SyntaxNode) : Bool
      call = call_block.children.first?.try { |ref| @nodes[ref.index.to_i32]? }
      return false unless call && call.kind.call?

      call.receiver_call_block_owner? || (call.call_form == CallForm::Implicit && call.children.empty?)
    end

    private def method_body_for_call_block(
      call_block_index : Int32,
      parent_index : Array(Int32),
      parent_slot : Array(Int32),
    ) : Int32?
      parent = parent_index[call_block_index]?
      return nil unless parent && parent >= 0
      parent_node = @nodes[parent]?
      return nil unless parent_node

      if parent_node.kind.method_body?
        return parent if parent_node.children.size == 1 && parent_node.children.first?.try(&.index.to_i32) == call_block_index
        return nil
      end

      call_block_slot = parent_slot[call_block_index]?
      return nil unless parent_node.kind.expressions? && call_block_slot && call_block_slot >= 0 &&
                        parent_node.children.includes?(@nodes[call_block_index].ref)
      body_index = parent_index[parent]?
      return nil unless body_index && body_index >= 0
      body = @nodes[body_index]?
      return nil unless body && body.kind.method_body? && body.children.size == 1 && body.children.first == parent_node.ref
      body_index
    end

    private def build_parent_routes : Tuple(Array(Int32), Array(Int32))
      parents = Array(Int32).new(@nodes.size, -1)
      slots = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each_with_index do |ref, slot|
          child = ref.index.to_i32
          next unless child >= 0 && child < @nodes.size
          parents[child] = parent.to_i32
          slots[child] = slot.to_i32
        end
      end
      {parents, slots}
    end

    private def build_parent_slots : Array(Int32)
      slots = Array(Int32).new(@nodes.size, -1)
      @nodes.each do |node|
        node.children.each_with_index do |ref, slot|
          child = ref.index.to_i32
          slots[child] = slot.to_i32 if child >= 0 && child < @nodes.size
        end
      end
      slots
    end
  end
end
