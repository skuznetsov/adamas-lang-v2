require "set"

module AdamasV2
  # Keeps Yield source pairing and method-body ownership independent from the
  # shared ExceptionHandler grammar and ownership inventory.
  private class YieldOwnershipValidator
    SOURCE_REFUSAL = "Yield source occurrence is outside the admitted syntax slice"
    OWNER_REFUSAL  = "Yield is outside an admitted source-owned method body"

    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @source_index : ExceptionHandlerSourceIndex
    @handler_owner : ExceptionHandlerOwnershipValidator
    @layout : SyntaxSourceLayout
    @parents : Array(Int32)
    @slots : Array(Int32)
    @routes_complete : Bool
    @yield_indices : Set(Int32)
    @first_unadmitted : SyntaxNode?
    @first_unadmitted_span : SourceSpan?

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @source_index : ExceptionHandlerSourceIndex,
      @handler_owner : ExceptionHandlerOwnershipValidator,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @parents = Array(Int32).new(@nodes.size, -1)
      @slots = Array(Int32).new(@nodes.size, -1)
      @yield_indices = Set(Int32).new
      @first_unadmitted = nil.as(SyntaxNode?)
      @first_unadmitted_span = nil.as(SourceSpan?)
      @routes_complete = build_parent_routes
      inventory_yields
    end

    def first_unadmitted : SyntaxNode?
      @first_unadmitted
    end

    def first_unadmitted_span? : SourceSpan?
      @first_unadmitted_span
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      raise ArgumentError.new("#{OWNER_REFUSAL}: incomplete parent routes") unless @routes_complete
      raise ArgumentError.new("#{OWNER_REFUSAL}: parent map mismatch") unless parent_index == @parents
      raise ArgumentError.new("#{SOURCE_REFUSAL}: #{@first_unadmitted_span}") if @first_unadmitted_span
      raise ArgumentError.new(OWNER_REFUSAL) unless @first_unadmitted.nil?

      @yield_indices.each do |index|
        node = @nodes[index]?
        unless node && node.kind.yield? && valid_yield_owner?(index)
          raise ArgumentError.new(OWNER_REFUSAL)
        end
      end
    end

    private def inventory_yields : Nil
      unless @routes_complete
        mark_owner_unadmitted(root_node)
        return
      end
      unless @source_index.source_inventory_complete?
        mark_source_unadmitted(root_node, root_span)
        return
      end
      source_yield = @source_index.keyword_spans("yield")
      unless source_yield
        mark_source_unadmitted(root_node, root_span)
        return
      end

      source_yield = source_yield.not_nil!
      @nodes.each_with_index do |node, index|
        @yield_indices << index.to_i32 if node.kind.yield?
      end
      unless pair_yield_spans(source_yield)
        return
      end
      @yield_indices.each do |index|
        node = @nodes[index]?
        mark_owner_unadmitted(node) unless node && valid_yield_owner?(index)
      end
    end

    private def pair_yield_spans(source : Array(SourceSpan)) : Bool
      source_counts = Hash(Tuple(Int64, Int64), Int32).new(0)
      source.each do |span|
        key = {span.start_byte, span.end_byte}
        source_counts[key] = source_counts[key] + 1
      end

      node_counts = Hash(Tuple(Int64, Int64), Int32).new(0)
      @yield_indices.each do |index|
        node = @nodes[index]?
        next unless node
        key = {node.span.start_byte, node.span.end_byte}
        node_counts[key] = node_counts[key] + 1
      end

      source.each do |span|
        key = {span.start_byte, span.end_byte}
        unless source_counts[key] == 1 && node_counts[key]? == 1 && @layout.keyword_span_matches?(span, "yield")
          mark_source_unadmitted(root_node, span)
        end
      end
      @yield_indices.each do |index|
        node = @nodes[index]?
        next unless node
        key = {node.span.start_byte, node.span.end_byte}
        unless source_counts[key]? == 1 && node_counts[key] == 1 && @layout.keyword_span_matches?(node.span, "yield")
          mark_source_unadmitted(node, node.span)
        end
      end
      @first_unadmitted_span.nil?
    end

    private def valid_yield_owner?(index : Int32) : Bool
      node = @nodes[index]?
      return false unless node && node.kind.yield? && @yield_indices.includes?(index)
      return valid_direct_method_yield_statement?(index) if direct_method_body_member?(index)

      parent_index = @parents[index]?
      return false unless parent_index && parent_index >= 0
      parent = @nodes[parent_index]?
      return false unless parent

      if parent.kind.expressions?
        parent_slot = @slots[parent_index]?
        body_owner_index = @parents[parent_index]?
        return false unless parent_slot && body_owner_index && body_owner_index >= 0
        return false unless @handler_owner.handler_body_expression_edge?(body_owner_index, parent_slot)
        handler_index = handler_for_body_owner(body_owner_index)
        return false unless handler_index && @handler_owner.nominal_method_handler?(handler_index)
        members = resolved_children(parent)
        !!(members && members.any? { |member| member.ref == node.ref } && valid_statement_sequence?(members))
      else
        body_slot = @slots[index]?
        return false unless body_slot && @handler_owner.handler_body_expression_edge?(parent_index, body_slot)
        handler_index = handler_for_body_owner(parent_index)
        !!(handler_index && @handler_owner.nominal_method_handler?(handler_index))
      end
    end

    private def handler_for_body_owner(body_owner_index : Int32) : Int32?
      parent = @nodes[body_owner_index]?
      return nil unless parent
      return body_owner_index if parent.kind.exception_handler?
      return nil unless parent.kind.in?(SyntaxNodeKind::RescueArm, SyntaxNodeKind::ExceptionElseArm,
                          SyntaxNodeKind::ExceptionEnsureArm)
      handler_index = @parents[body_owner_index]?
      return nil unless handler_index && handler_index >= 0
      @nodes[handler_index]?.try(&.kind.exception_handler?) ? handler_index : nil
    end

    private def valid_direct_method_yield_statement?(index : Int32) : Bool
      return false unless @handler_owner.direct_method_statement_owner?(index)
      node = @nodes[index]?
      return false unless node && node.kind.yield?

      body_index = direct_method_body_index(index)
      return false unless body_index
      body = @nodes[body_index]?
      return false unless body && body.kind.method_body? && body.children.size == 1
      body_expression = @nodes[body.children.first.index.to_i32]?
      return false unless body_expression

      members = if body_expression.kind.expressions?
                  resolved_children(body_expression)
                else
                  [body_expression]
                end
      return false unless members && members.any? { |member| member.ref == node.ref }
      return false unless valid_statement_sequence?(members)

      method_index = @parents[body_index]?
      method = method_index.try { |candidate| @nodes[candidate]? }
      return false unless method_index && method_index >= 0 && method && method.kind.method_def? &&
                          method.children.last? == body.ref
      signature = method.children.find { |child| @nodes[child.index.to_i32]?.try(&.kind.method_signature?) }
        .try { |ref| @nodes[ref.index.to_i32]? }
      ending = method.end_span
      return false unless signature && ending && @layout.keyword_span_matches?(ending, "end")

      has_required_separator?(signature.span.end_byte, members.first.span.start_byte) &&
        members.each_cons(2).all? { |pair| has_required_separator?(pair[0].span.end_byte, pair[1].span.start_byte) } &&
        has_required_separator?(members.last.span.end_byte, ending.start_byte)
    end

    private def direct_method_body_member?(index : Int32) : Bool
      parent = @parents[index]?
      return false unless parent && parent >= 0
      parent_node = @nodes[parent]?
      return false unless parent_node
      return true if parent_node.kind.method_body?
      return false unless parent_node.kind.expressions?
      body = @parents[parent]?
      !!(body && body >= 0 && @nodes[body]?.try(&.kind.method_body?))
    end

    private def direct_method_body_index(index : Int32) : Int32?
      parent = @parents[index]?
      return nil unless parent && parent >= 0
      parent_node = @nodes[parent]?
      return nil unless parent_node
      return parent if parent_node.kind.method_body?
      return nil unless parent_node.kind.expressions?
      body = @parents[parent]?
      return nil unless body && body >= 0
      body_node = @nodes[body]?
      return nil unless body_node && body_node.kind.method_body? && body_node.children.size == 1 &&
                        body_node.children.first == parent_node.ref
      body
    end

    private def valid_statement_sequence?(members : Array(SyntaxNode)) : Bool
      members.each_cons(2).all? do |pair|
        pair[0].span.end_byte <= pair[1].span.start_byte &&
          has_required_separator?(pair[0].span.end_byte, pair[1].span.start_byte)
      end
    end

    private def has_required_separator?(start_byte : Int64, finish_byte : Int64) : Bool
      return false if start_byte > finish_byte
      cursor = start_byte
      found = false
      while cursor < finish_byte
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8
          cursor += 1
        when 0x0a_u8, ';'.ord.to_u8
          found = true
          cursor += 1
        when 0x0d_u8
          return false if cursor + 1 >= finish_byte || @revision.byte_at(cursor + 1) != 0x0a_u8
          found = true
          cursor += 2
        when 0x23_u8
          cursor += 1
          while cursor < finish_byte && @revision.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
          return false if cursor == finish_byte
        else
          return false
        end
      end
      found
    end

    private def resolved_children(node : SyntaxNode) : Array(SyntaxNode)?
      result = [] of SyntaxNode
      node.children.each do |ref|
        child = @nodes[ref.index.to_i32]?
        return nil unless child
        result << child
      end
      result
    end

    private def build_parent_routes : Bool
      return false unless @root.index >= 0 && @root.index < @nodes.size
      @nodes.each_with_index do |node, parent|
        node.children.each_with_index do |ref, slot|
          child = ref.index.to_i32
          return false unless child >= 0 && child < @nodes.size && child != @root.index
          return false unless @parents[child] == -1
          @parents[child] = parent.to_i32
          @slots[child] = slot.to_i32
        end
      end
      @nodes.each_with_index.all? { |_, index| index == @root.index || @parents[index] >= 0 }
    end

    private def root_node : SyntaxNode?
      index = @root.index.to_i32
      index >= 0 ? @nodes[index]? : nil
    end

    private def root_span : SourceSpan?
      root_node.try(&.span)
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end

    private def mark_source_unadmitted(node : SyntaxNode?, span : SourceSpan?) : Nil
      mark_unadmitted(node, span)
    end

    private def mark_owner_unadmitted(node : SyntaxNode?) : Nil
      mark_unadmitted(node, nil)
    end

    private def mark_unadmitted(node : SyntaxNode?, span : SourceSpan?) : Nil
      if @first_unadmitted.nil? || (node && node.span.start_byte < @first_unadmitted.not_nil!.span.start_byte)
        @first_unadmitted = node
      end
      if span && (@first_unadmitted_span.nil? || span.start_byte < @first_unadmitted_span.not_nil!.start_byte)
        @first_unadmitted_span = span
      end
      @first_unadmitted ||= root_node
    end
  end
end
