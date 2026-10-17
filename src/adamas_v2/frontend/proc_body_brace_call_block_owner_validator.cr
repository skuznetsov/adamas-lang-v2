module AdamasV2
  # Proves the two ProcLiteralBody parent slots for the bounded brace
  # CallWithBlock form. The parser grant controls construction; this validator
  # independently authenticates immutable tree ownership.
  private class ProcBodyBraceCallBlockOwnerValidator
    OWNER_REFUSAL = "Proc-body brace CallWithBlock requires a direct statement or complete local assignment RHS"

    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @layout : SyntaxSourceLayout
    @validated_route_mask : Array(Bool)?

    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode), @root : NodeRef)
      @layout = SyntaxSourceLayout.new(@revision)
      @validated_route_mask = nil.as(Array(Bool)?)
    end

    def first_unadmitted : SyntaxNode?
      parents, slots = build_parent_routes
      route_mask = Array(Bool).new(@nodes.size, false)
      @nodes.each_with_index do |node, index|
        next unless node.kind.call_with_block? && proc_body_ancestor?(index.to_i32, parents)
        return node unless valid_proc_body_route?(index.to_i32, parents, slots)
        route_mask[index] = true
      end
      @validated_route_mask = route_mask
      nil
    end

    def admitted_route_mask : Array(Bool)
      @validated_route_mask || Array(Bool).new(@nodes.size, false)
    end

    def validate_ownership!(parent_index : Array(Int32)) : Array(Bool)
      unless parent_index.size == @nodes.size
        raise ArgumentError.new("Proc-body brace CallWithBlock ownership requires a complete parent index")
      end

      slots = parent_slots
      owned_routes = Array(Bool).new(@nodes.size, false)
      @nodes.each_with_index do |node, index|
        next unless node.kind.call_with_block? && proc_body_ancestor?(index.to_i32, parent_index)
        unless valid_proc_body_route?(index.to_i32, parent_index, slots)
          raise ArgumentError.new(OWNER_REFUSAL)
        end
        owned_routes[index] = true
      end
      owned_routes
    end

    private def valid_proc_body_route?(index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      wrapper = @nodes[index]?
      return false unless wrapper && wrapper.kind.call_with_block? && wrapper.children.size == 2
      call = node_for(wrapper.children[0])
      block = node_for(wrapper.children[1])
      return false unless valid_call_and_block?(wrapper, call, block)

      parent_index = parents[index]?
      return false unless parent_index && parent_index >= 0
      parent = @nodes[parent_index]?
      return false unless parent

      slot = slots[index]?
      return false unless slot && slot >= 0
      if parent.kind.proc_literal_body?
        parent.children[slot]? == wrapper.ref && valid_proc_literal_body_owner?(parent_index, parents)
      elsif parent.kind.assign?
        slot == 1 && parent.children.size == 2 && parent.children[1] == wrapper.ref &&
          valid_local_assignment_target?(node_for(parent.children[0])) &&
          direct_proc_body_assignment?(parent_index, parents, slots)
      else
        false
      end
    end

    private def valid_call_and_block?(wrapper : SyntaxNode, call : SyntaxNode, block : SyntaxNode) : Bool
      form = call.call_form
      return false unless call.kind.call? && form &&
                          form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized) &&
                          !call.children.empty? &&
                          call.children.skip(1).none? { |argument| node_for(argument).kind.named_argument? }
      return false unless block.kind.block? && brace_block?(block) && block.children.size == 1 &&
                          block.block_parameters.size == 1 && block.header_span &&
                          wrapper.children[0] == call.ref && wrapper.children[1] == block.ref &&
                          wrapper.span.start_byte == call.span.start_byte &&
                          wrapper.span.end_byte == block.span.end_byte
      true
    end

    private def valid_proc_literal_body_owner?(body_index : Int32, parents : Array(Int32)) : Bool
      body = @nodes[body_index]?
      return false unless body && body.kind.proc_literal_body?
      proc_index = parents[body_index]?
      return false unless proc_index && proc_index >= 0
      proc_literal = @nodes[proc_index]?
      return false unless proc_literal
      proc_literal.kind.proc_literal? && proc_literal.children.last? == body.ref
    end

    private def direct_proc_body_assignment?(assignment_index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      body_index = parents[assignment_index]?
      return false unless body_index && body_index >= 0
      body = @nodes[body_index]?
      return false unless body && body.kind.proc_literal_body?
      slot = slots[assignment_index]?
      return false unless slot && slot >= 0
      body.children[slot]? == @nodes[assignment_index].ref && valid_proc_literal_body_owner?(body_index, parents)
    end

    private def valid_local_assignment_target?(target : SyntaxNode) : Bool
      name = target.name
      return false unless target.kind.var? && target.children.empty? && name
      name != "_" &&
        !Lexer::KEYWORDS.includes?(name) && @layout.valid_identifier_spelling?(name, allow_suffix: false) &&
        @layout.span_matches?(target.span, name)
    end

    private def proc_body_ancestor?(index : Int32, parents : Array(Int32)) : Bool
      cursor = parents[index]?
      while cursor && cursor >= 0
        return true if @nodes[cursor]?.try(&.kind.proc_literal_body?) == true
        cursor = parents[cursor]?
      end
      false
    end

    private def brace_block?(block : SyntaxNode) : Bool
      block.span.start_byte < @revision.byte_size && block.span.end_byte > block.span.start_byte &&
        @revision.byte_at(block.span.start_byte) == '{'.ord.to_u8 &&
        @revision.byte_at(block.span.end_byte - 1) == '}'.ord.to_u8
    end

    private def build_parent_routes : Tuple(Array(Int32), Array(Int32))
      parents = Array(Int32).new(@nodes.size, -1)
      slots = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each_with_index do |ref, slot|
          child = ref.index.to_i32
          next if child < 0 || child >= @nodes.size
          parents[child] = parent.to_i32
          slots[child] = slot.to_i32
        end
      end
      {parents, slots}
    end

    private def parent_slots : Array(Int32)
      slots = Array(Int32).new(@nodes.size, -1)
      @nodes.each do |parent|
        parent.children.each_with_index do |ref, slot|
          child = ref.index.to_i32
          slots[child] = slot.to_i32 if child >= 0 && child < slots.size
        end
      end
      slots
    end

    private def node_for(ref : NodeRef) : SyntaxNode
      @nodes[ref.index.to_i32]
    end
  end
end
