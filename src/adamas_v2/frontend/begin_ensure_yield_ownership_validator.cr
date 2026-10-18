require "set"

module AdamasV2
  # Reconciles the bounded BeginEnsure/EnsureArm/Yield graph with the existing
  # literal-aware keyword inventory and the direct nominal method corridor.
  private class BeginEnsureYieldOwnershipValidator
    SOURCE_REFUSAL = "Begin/ensure/yield source occurrence is outside the admitted syntax slice"
    OWNER_REFUSAL  = "Begin/ensure/yield is outside an admitted source-owned method body"

    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @source_index : BeginRescueSourceIndex
    @begin_owner : BeginRescueOwnershipValidator
    @layout : SyntaxSourceLayout
    @shape : BeginEnsureYieldShapeValidator
    @parents : Array(Int32)
    @slots : Array(Int32)
    @routes_complete : Bool
    @ensure_indices : Set(Int32)
    @yield_indices : Set(Int32)
    @begin_indices : Set(Int32)
    @first_unadmitted : SyntaxNode?
    @first_unadmitted_span : SourceSpan?

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @source_index : BeginRescueSourceIndex,
      @begin_owner : BeginRescueOwnershipValidator,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @shape = BeginEnsureYieldShapeValidator.new(@revision, @nodes)
      @parents = Array(Int32).new(@nodes.size, -1)
      @slots = Array(Int32).new(@nodes.size, -1)
      @ensure_indices = Set(Int32).new
      @yield_indices = Set(Int32).new
      @begin_indices = @begin_owner.begin_ensure_indices
      @first_unadmitted = nil.as(SyntaxNode?)
      @first_unadmitted_span = nil.as(SourceSpan?)
      @routes_complete = build_parent_routes
      inventory_occurrences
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
      if offender_span = @first_unadmitted_span
        raise ArgumentError.new("#{SOURCE_REFUSAL}: #{offender_span}")
      end
      raise ArgumentError.new(OWNER_REFUSAL) unless @first_unadmitted.nil?

      @begin_indices.each do |index|
        node = @nodes[index]?
        unless node && node.kind.begin_ensure? && valid_begin_ensure?(index)
          raise ArgumentError.new(OWNER_REFUSAL)
        end
      end
      @ensure_indices.each do |index|
        node = @nodes[index]?
        unless node && node.kind.ensure_arm? && valid_ensure_arm?(index)
          raise ArgumentError.new(OWNER_REFUSAL)
        end
      end
      @yield_indices.each do |index|
        node = @nodes[index]?
        unless node && node.kind.yield? && valid_yield_owner?(index)
          raise ArgumentError.new(OWNER_REFUSAL)
        end
      end
    end

    private def inventory_occurrences : Nil
      unless @routes_complete
        mark_owner_unadmitted(root_node)
        return
      end
      unless @source_index.source_inventory_complete?
        mark_source_unadmitted(root_node, root_span)
        return
      end

      source_ensure = @source_index.keyword_spans("ensure")
      source_yield = @source_index.keyword_spans("yield")
      unless source_ensure && source_yield
        mark_source_unadmitted(root_node, root_span)
        return
      end

      tree_ensure = [] of Int32
      tree_yield = [] of Int32
      @nodes.each_with_index do |node, index|
        if node.kind.ensure_arm?
          tree_ensure << index.to_i32
          @ensure_indices << index.to_i32
        elsif node.kind.yield?
          tree_yield << index.to_i32
          @yield_indices << index.to_i32
        end
      end

      unless pair_headers(source_ensure, tree_ensure, "ensure") && pair_spans(source_yield, tree_yield)
        return
      end

      @begin_indices.each do |index|
        node = @nodes[index]?
        unless node && node.kind.begin_ensure? && @begin_owner.direct_method_statement_owner?(index) && valid_begin_ensure?(index)
          mark_owner_unadmitted(node)
        end
      end
      @ensure_indices.each do |index|
        node = @nodes[index]?
        unless node && valid_ensure_arm?(index)
          mark_owner_unadmitted(node)
        end
      end
      @yield_indices.each do |index|
        node = @nodes[index]?
        unless node && valid_yield_owner?(index)
          mark_owner_unadmitted(node)
        end
      end
    end

    private def pair_headers(source : Array(SourceSpan), tree : Array(Int32), spelling : String) : Bool
      tags = Hash(Tuple(Int64, Int64), Array(Int32)).new { |hash, key| hash[key] = [] of Int32 }
      source_counts = Hash(Tuple(Int64, Int64), Int32).new(0)
      source.each do |span|
        key = {span.start_byte, span.end_byte}
        source_counts[key] += 1
      end
      tree.each do |index|
        node = @nodes[index]
        header = node.header_span
        unless header
          mark_source_unadmitted(node, node.span)
          next
        end
        tags[{header.start_byte, header.end_byte}] << index
      end
      source.each do |span|
        key = {span.start_byte, span.end_byte}
        matches = tags[key]?
        source_count = source_counts[key]
        unless source_count == 1 && matches && matches.size == 1 && @layout.keyword_span_matches?(span, spelling)
          mark_source_unadmitted(root_node, span)
        end
      end
      tree.each do |index|
        node = @nodes[index]
        header = node.header_span
        key = header.try { |candidate| {candidate.start_byte, candidate.end_byte} }
        source_matches = key.try { |candidate| source_counts[candidate] } || 0
        tree_matches = key.try { |candidate| tags[candidate]?.try(&.size) } || 0
        unless key && source_matches == 1 && tree_matches == 1
          mark_source_unadmitted(node, node.span)
        end
      end
      @first_unadmitted_span.nil?
    end

    private def pair_spans(source : Array(SourceSpan), tree : Array(Int32)) : Bool
      by_span = Hash(Tuple(Int64, Int64), Array(Int32)).new { |hash, key| hash[key] = [] of Int32 }
      source_counts = Hash(Tuple(Int64, Int64), Int32).new(0)
      source.each do |span|
        key = {span.start_byte, span.end_byte}
        source_counts[key] += 1
      end
      tree.each do |index|
        span = @nodes[index].span
        by_span[{span.start_byte, span.end_byte}] << index
      end
      source.each do |span|
        key = {span.start_byte, span.end_byte}
        matches = by_span[key]?
        source_count = source_counts[key]
        unless source_count == 1 && matches && matches.size == 1 && @layout.keyword_span_matches?(span, "yield")
          mark_source_unadmitted(root_node, span)
        end
      end
      tree.each do |index|
        node = @nodes[index]
        key = {node.span.start_byte, node.span.end_byte}
        source_matches = source_counts[key]
        tree_matches = by_span[key]?.try(&.size) || 0
        unless source_matches == 1 && tree_matches == 1 && @layout.keyword_span_matches?(node.span, "yield")
          mark_source_unadmitted(node, node.span)
        end
      end
      @first_unadmitted_span.nil?
    end

    private def valid_begin_ensure?(index : Int32) : Bool
      node = @nodes[index]?
      return false unless node && node.kind.begin_ensure? && @begin_indices.includes?(index)
      return false unless @begin_owner.direct_method_statement_owner?(index)

      children = resolved_children(node)
      return false unless children && children.size == 2
      protected_body = children[0]
      arm = children[1]
      ending = node.end_span
      header = node.header_span
      return false unless arm.kind.ensure_arm? && header && ending &&
                          @source_index.keyword_at?(header, "begin") && @source_index.keyword_at?(ending, "end") &&
                          @layout.keyword_span_matches?(header, "begin") && @layout.keyword_span_matches?(ending, "end") &&
                          node.span.start_byte == header.start_byte && node.span.end_byte == ending.end_byte &&
                          valid_body_route?(index, 0, protected_body, expected_parent: index) &&
                          valid_body_separators?(protected_body, header.end_byte, arm.span.start_byte)
      arm_index = arm.ref.index.to_i32
      valid_ensure_arm?(arm_index) && @parents[arm_index]? == index && @slots[arm_index]? == 1
    end

    private def valid_ensure_arm?(index : Int32) : Bool
      arm = @nodes[index]?
      return false unless arm && arm.kind.ensure_arm? && @ensure_indices.includes?(index)
      begin_index = @parents[index]?
      return false unless begin_index && begin_index >= 0 && @slots[index]? == 1
      begin_node = @nodes[begin_index]?
      return false unless begin_node && begin_node.kind.begin_ensure? && @begin_indices.includes?(begin_index)
      body = arm.children.first?.try { |ref| @nodes[ref.index.to_i32]? }
      header = arm.header_span
      ending = begin_node.end_span
      return false unless body && header && ending && begin_node.children[1]? == arm.ref &&
                          @source_index.keyword_at?(header, "ensure") &&
                          @layout.keyword_span_matches?(header, "ensure") &&
                          arm.span.start_byte == header.start_byte && arm.span.end_byte == body.span.end_byte &&
                          valid_body_route?(index, 0, body, expected_parent: index) &&
                          valid_body_separators?(body, header.end_byte, ending.start_byte)
      true
    end

    private def valid_yield_owner?(index : Int32) : Bool
      node = @nodes[index]?
      return false unless node && node.kind.yield? && @yield_indices.includes?(index)
      parent = @parents[index]?
      return false unless parent && parent >= 0
      parent_node = @nodes[parent]?
      return false unless parent_node

      if direct_method_body_member?(index)
        return valid_direct_method_yield_statement?(index)
      end
      if parent_node.kind.begin_ensure?
        return @slots[index]? == 0 && valid_begin_ensure?(parent)
      end
      if parent_node.kind.ensure_arm?
        begin_index = @parents[parent]?
        return !!(begin_index && begin_index >= 0 && @slots[index]? == 0 &&
          @slots[parent]? == 1 && valid_begin_ensure?(begin_index))
      end
      return false unless parent_node.kind.expressions?

      body_index = @parents[parent]?
      return false unless body_index && body_index >= 0
      body = @nodes[body_index]?
      return false unless body
      if body.kind.begin_ensure?
        return @slots[parent]? == 0 && valid_begin_ensure?(body_index)
      end
      if body.kind.ensure_arm?
        arm_index = body_index
        begin_index = @parents[arm_index]?
        return !!(begin_index && begin_index >= 0 && @slots[arm_index]? == 1 && valid_begin_ensure?(begin_index))
      end
      false
    end

    private def valid_body_route?(parent_index : Int32, slot : Int32, body : SyntaxNode, expected_parent : Int32) : Bool
      return false unless parent_index == expected_parent && @parents[body.ref.index.to_i32]? == parent_index &&
                          @slots[body.ref.index.to_i32]? == slot && @shape.valid_body_root?(body)
      return true unless body.kind.expressions?

      children = resolved_children(body)
      !!(children && children.size >= 2 && valid_statement_sequence?(children))
    end

    private def valid_body_separators?(body : SyntaxNode, after_header : Int64, before_closing : Int64) : Bool
      members = body.kind.expressions? ? resolved_children(body) : [body]
      return false unless members && !members.empty?
      return false unless has_required_separator?(after_header, members.first.span.start_byte)
      members.each_cons(2).all? { |pair| has_required_separator?(pair[0].span.end_byte, pair[1].span.start_byte) } &&
        has_required_separator?(members.last.span.end_byte, before_closing)
    end

    private def valid_statement_sequence?(members : Array(SyntaxNode)) : Bool
      members.each_cons(2).all? do |pair|
        pair[0].span.end_byte <= pair[1].span.start_byte && has_required_separator?(pair[0].span.end_byte, pair[1].span.start_byte)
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

    private def valid_direct_method_yield_statement?(index : Int32) : Bool
      return false unless @begin_owner.direct_method_statement_owner?(index)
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

    private def direct_method_body_index(index : Int32) : Int32?
      parent = @parents[index]?
      return nil unless parent && parent >= 0
      parent_node = @nodes[parent]?
      return nil unless parent_node
      if parent_node.kind.method_body?
        return parent
      end
      return nil unless parent_node.kind.expressions?
      body = @parents[parent]?
      return nil unless body && body >= 0
      body_node = @nodes[body]?
      return nil unless body_node && body_node.kind.method_body? && body_node.children.size == 1 &&
                        body_node.children.first == parent_node.ref
      body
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

    private def mark_source_unadmitted(node : SyntaxNode?, span : SourceSpan?) : Nil
      if @first_unadmitted.nil? || (node && node.span.start_byte < @first_unadmitted.not_nil!.span.start_byte)
        @first_unadmitted = node
      end
      if span && (@first_unadmitted_span.nil? || span.start_byte < @first_unadmitted_span.not_nil!.start_byte)
        @first_unadmitted_span = span
      end
      @first_unadmitted ||= root_node
    end

    private def mark_owner_unadmitted(node : SyntaxNode?) : Nil
      if @first_unadmitted.nil? || (node && node.span.start_byte < @first_unadmitted.not_nil!.span.start_byte)
        @first_unadmitted = node
      end
      @first_unadmitted ||= root_node
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end
  end
end
