require "set"

module AdamasV2
  # Reconciles every lexical Begin token with one exact BeginRescue family and
  # proves the narrow nominal-method owner corridors. Family source/shape facts
  # are computed once per validator instance and reused by the named-call hook.
  private class BeginRescueOwnershipValidator
    ERROR = "Begin/rescue requires an exact source-owned bounded nominal owner"

    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @source_index : BeginRescueSourceIndex
    @layout : SyntaxSourceLayout
    @parents : Array(Int32)
    @slots : Array(Int32)
    @routes_complete : Bool
    @family_indices : Set(Int32)
    @begin_ensure_indices : Set(Int32)
    @admitted_begin_indices : Set(Int32)
    @proc_assignment_route_indices : Set(Int32)
    @admitted_family_tag_indices : Set(Int32)
    @first_unadmitted : SyntaxNode?
    @first_unadmitted_span : SourceSpan?

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @source_index : BeginRescueSourceIndex,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @parents = Array(Int32).new(@nodes.size, -1)
      @slots = Array(Int32).new(@nodes.size, -1)
      @family_indices = Set(Int32).new
      @begin_ensure_indices = Set(Int32).new
      @admitted_begin_indices = Set(Int32).new
      @proc_assignment_route_indices = Set(Int32).new
      @admitted_family_tag_indices = Set(Int32).new
      @first_unadmitted = nil.as(SyntaxNode?)
      @first_unadmitted_span = nil.as(SourceSpan?)
      @routes_complete = build_parent_routes
      inventory_source_and_family
    end

    def first_unadmitted : SyntaxNode?
      @first_unadmitted
    end

    def first_unadmitted_span? : SourceSpan?
      @first_unadmitted_span
    end

    # These queries expose only the route inventory produced by this validator
    # pass. Consumers cannot grant authority from Proc ancestry alone.
    def proc_assignment_route?(begin_index : Int32) : Bool
      @routes_complete && @first_unadmitted.nil? && @proc_assignment_route_indices.includes?(begin_index)
    end

    def proc_body_expression_edge?(parent_index : Int32, child_slot : Int32) : Bool
      return false unless @routes_complete && @first_unadmitted.nil?
      return false unless parent_index >= 0 && parent_index < @nodes.size

      parent = @nodes[parent_index]?
      return false unless parent
      if parent.kind.begin_rescue?
        return child_slot == 0 && proc_assignment_route?(parent_index)
      end
      return false unless parent.kind.rescue_arm? && child_slot == 1

      begin_index = @parents[parent_index]?
      begin_slot = @slots[parent_index]?
      !!(begin_index && begin_slot && begin_slot > 0 && proc_assignment_route?(begin_index))
    end

    # The new ensure/yield validator may rely on a BeginEnsure only after this
    # inventory has paired it with one real lexical `begin` token.
    def begin_ensure_indices : Set(Int32)
      @begin_ensure_indices.dup
    end

    # Checks the narrow ordinary direct method-statement corridor used by the
    # BeginEnsure/Yield slice. This does not expose rescue-family authority.
    def direct_method_statement_owner?(node_index : Int32) : Bool
      return false unless @routes_complete && @first_unadmitted.nil?
      return false unless node_index >= 0 && node_index < @nodes.size

      node = @nodes[node_index]?
      return false unless node && node.kind.in?(SyntaxNodeKind::BeginRescue, SyntaxNodeKind::BeginEnsure, SyntaxNodeKind::Yield)
      direct_method_body_owner?(node_index, @parents, @slots)
    end

    # Authenticate caller-built routes once for a named-call pass. This is
    # intentionally separate from the per-occurrence query below so a source
    # with many named arguments cannot trigger repeated arena-wide scans.
    def parent_routes_match?(parents : Array(Int32), slots : Array(Int32)) : Bool
      @routes_complete && @first_unadmitted.nil? &&
        unique_root_matches?(@parents, @slots) &&
        parents == @parents && slots == @slots
    end

    # Parse-session validation runs before publication. It returns a typed
    # Unsupported result; completed SyntaxTree validation raises ArgumentError.
    def validate_ownership!(parent_index : Array(Int32)) : Nil
      raise ArgumentError.new("#{ERROR}: incomplete parent routes") unless @routes_complete
      raise ArgumentError.new("#{ERROR}: parent map mismatch") unless same_parent_index?(parent_index)
      raise ArgumentError.new("#{ERROR}: unadmitted #{@first_unadmitted_span}") unless @first_unadmitted.nil?

      @family_indices.each do |index|
        node = @nodes[index]?
        unless node && node.kind.begin_rescue? && valid_family?(index, @parents, @slots)
          raise ArgumentError.new(ERROR)
        end
      end
      @begin_ensure_indices.each do |index|
        node = @nodes[index]?
        unless node && node.kind.begin_ensure? && @admitted_begin_indices.includes?(index)
          raise ArgumentError.new(ERROR)
        end
      end
    end

    # Called only after parent_routes_match? authenticated the caller's maps
    # once for this pass. The occurrence check uses this instance's cached
    # routes and does not rescan caller maps.
    def valid_assignment_protected_named_call?(
      call : SyntaxNode,
      call_span : SourceSpan,
    ) : Bool
      return false unless @routes_complete && @first_unadmitted.nil?
      return false unless call.kind.call? && same_span?(call.span, call_span)

      call_index = call.ref.index.to_i32
      begin_index = @parents[call_index]?
      return false unless begin_index && begin_index >= 0 && @slots[call_index]? == 0
      begin_node = @nodes[begin_index]?
      return false unless begin_node && begin_node.kind.begin_rescue? && @family_indices.includes?(begin_index)
      return false unless begin_node.children.first? == call.ref &&
                          @source_index.has_named_call?(call_span) &&
                          @source_index.call_at(call_span).try do |fact|
                            same_span?(fact.call_span, call_span) && fact.call_form == call.call_form
                          end == true

      proc_assignment_route?(begin_index) ||
        callback_assignment_owns?(begin_index, @parents, @slots, require_named_call: true)
    end

    private def inventory_source_and_family : Nil
      source_begins = @source_index.begin_keyword_spans
      tree_begins = [] of Int32
      tree_family_tags = [] of Int32
      @nodes.each_with_index do |node, index|
        tree_begins << index.to_i32 if node.kind.in?(SyntaxNodeKind::BeginRescue, SyntaxNodeKind::BeginEnsure)
        tree_family_tags << index.to_i32 if node.kind.rescue_arm? || node.kind.rescue_type_list?
      end

      unless source_begins
        offender = tree_begins.first?.try { |index| @nodes[index] }
        span = source_begins.try(&.first?) || offender.try { |node| lexical_begin_at(node.span.start_byte) } || root_span
        mark_unadmitted(offender, span)
        return
      end

      # No family is a normal fast path, but only after a complete lexical
      # inventory proves there are no real Begin tokens (including interpolation).
      if source_begins.empty? && tree_begins.empty? && tree_family_tags.empty?
        return
      end

      unless @routes_complete
        span = source_begins.first?
        mark_unadmitted(tree_begins.first?.try { |index| @nodes[index] }, span)
        return
      end

      tags_by_span = Hash(Tuple(Int64, Int64), Array(Int32)).new { |hash, key| hash[key] = [] of Int32 }
      tree_begins.each do |index|
        node = @nodes[index]
        header = node.header_span
        if header
          tags_by_span[{header.start_byte, header.end_byte}] << index
        else
          span = lexical_begin_at(node.span.start_byte) || node.span
          mark_unadmitted(node, span)
        end
      end

      source_begins.each do |span|
        matching = tags_by_span[{span.start_byte, span.end_byte}]?
        unless matching && matching.size == 1
          mark_unadmitted(root_node, span)
          next
        end
        index = matching.first
        node = @nodes[index]?
        unless @source_index.includes_begin_token?(span) && node
          mark_unadmitted(@nodes[index]?, span)
          next
        end
        if node.kind.begin_rescue?
          unless valid_family?(index, @parents, @slots)
            mark_unadmitted(node, span)
            next
          end
          @family_indices << index
          @proc_assignment_route_indices << index if proc_assignment_owns?(index, @parents, @slots)
          collect_direct_family_tags(node)
          @admitted_begin_indices << index
        elsif node.kind.begin_ensure?
          @begin_ensure_indices << index
          @admitted_begin_indices << index
        else
          mark_unadmitted(node, span)
        end
      end

      tree_begins.each do |index|
        node = @nodes[index]
        header = node.header_span
        next if header && source_begins.any? { |span| same_span?(span, header) }
        mark_unadmitted(node, lexical_begin_at(node.span.start_byte) || header || node.span)
      end

      # A duplicate source tag, an invalid family, or a missing source token
      # cannot be hidden by a valid sibling family.
      tree_begins.each do |index|
        next if @admitted_begin_indices.includes?(index)
        node = @nodes[index]?
        mark_unadmitted(node, node.try { |item| lexical_begin_at(item.span.start_byte) || item.header_span || item.span })
      end

      tree_family_tags.each do |index|
        next if @admitted_family_tag_indices.includes?(index)
        node = @nodes[index]?
        mark_unadmitted(node, node.try { |item| item.header_span || item.span })
      end
    end

    private def valid_family?(begin_index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      begin_node = @nodes[begin_index]?
      return false unless begin_node && begin_node.kind.begin_rescue?
      children = resolved_children(begin_node)
      return false unless children && children.size >= 2
      proc_assignment = proc_assignment_owns?(begin_index, parents, slots)

      header = begin_node.header_span
      ending = begin_node.end_span
      unless header && ending && @source_index.keyword_at?(header, "begin") &&
             @source_index.keyword_at?(ending, "end") &&
             @layout.keyword_span_matches?(header, "begin") &&
             @layout.keyword_span_matches?(ending, "end") &&
             begin_node.span.start_byte == header.start_byte &&
             begin_node.span.end_byte == ending.end_byte &&
             children[1..].all?(&.kind.rescue_arm?)
        return false
      end

      protected_node = children.first
      return false unless bounded_protected_expression?(begin_node, protected_node, parents, slots, proc_assignment)
      return false unless has_required_separator?(header.end_byte, protected_node.span.start_byte)

      previous_end = protected_node.span.end_byte
      children[1..].each do |arm|
        arm_header = arm.header_span
        type_list = arm.children.first?.try { |ref| @nodes[ref.index.to_i32]? }
        return false unless arm_header && type_list && arm.kind.rescue_arm? &&
                            valid_arm?(arm, type_list, proc_assignment) &&
                            has_required_separator?(previous_end, arm_header.start_byte)
        body = arm.children[1]?.try { |ref| @nodes[ref.index.to_i32]? }
        return false unless body && has_required_separator?(arm_header.end_byte, body.span.start_byte)
        previous_end = body.span.end_byte
      end
      return false unless has_required_separator?(previous_end, ending.start_byte)
      return false if children.any? { |child| descendant_begin?(child, begin_node.ref) }

      owner_route?(begin_index, parents, slots, proc_assignment)
    end

    private def bounded_protected_expression?(
      begin_node : SyntaxNode,
      protected_node : SyntaxNode,
      parents : Array(Int32),
      slots : Array(Int32),
      proc_assignment : Bool,
    ) : Bool
      return false if protected_node.kind.begin_rescue? || contains_attached_block?(protected_node)
      return false unless if proc_assignment
                            proc_expression_root_kind?(protected_node)
                          else
                            protected_node.kind.unless? || protected_expression_kind?(protected_node)
                          end

      if protected_node.kind.unless?
        valid_protected_unless?(protected_node)
      else
        # Keep the protected payload an ordinary measured expression; the only
        # extra grammar is the exact Return-first postfix Unless handled above.
        protected_node.span.start_byte >= begin_node.header_span.not_nil!.end_byte
      end
    end

    private def protected_expression_kind?(node : SyntaxNode) : Bool
      node.kind.in?(SyntaxNodeKind::Expressions, SyntaxNodeKind::ExpressionsParen,
        SyntaxNodeKind::NumberLiteral, SyntaxNodeKind::Var, SyntaxNodeKind::Call,
        SyntaxNodeKind::ClassVariable, SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::NilLiteral,
        SyntaxNodeKind::SymbolLiteral,
        SyntaxNodeKind::NilPredicate, SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast, SyntaxNodeKind::StringLiteral,
        SyntaxNodeKind::Path, SyntaxNodeKind::InstanceVariable, SyntaxNodeKind::ReadInstanceVar,
        SyntaxNodeKind::Or, SyntaxNodeKind::And, SyntaxNodeKind::Ternary, SyntaxNodeKind::Not,
        SyntaxNodeKind::HashLiteral, SyntaxNodeKind::NonemptyHashLiteral, SyntaxNodeKind::ArrayLiteral, SyntaxNodeKind::TupleLiteral,
        SyntaxNodeKind::NonemptyArrayLiteral, SyntaxNodeKind::CharLiteral,
        SyntaxNodeKind::IsAPredicate)
    end

    private def valid_arm?(arm : SyntaxNode, type_list : SyntaxNode, proc_assignment : Bool) : Bool
      refs = arm.children
      return false unless refs.size == 2 && refs[0] == type_list.ref
      body = @nodes[refs[1].index.to_i32]?
      return false unless body && (if proc_assignment
                            proc_expression_root_kind?(body)
                          else
                            body.kind.return? && valid_return?(body)
                          end)

      name = arm.name
      name_span = arm.name_span
      header = arm.header_span
      rescue_keyword = header.try do |span|
        SourceSpan.new(@revision, span.start_byte, span.start_byte + "rescue".bytesize.to_i64)
      end
      return false unless name && name_span && header && type_list.kind.rescue_type_list? &&
                          @layout.valid_identifier_spelling?(name, allow_suffix: false) &&
                          @layout.span_matches?(name_span, name) &&
                          rescue_keyword && @source_index.keyword_at?(rescue_keyword, "rescue") &&
                          @layout.keyword_span_matches?(rescue_keyword, "rescue") &&
                          header.start_byte == arm.span.start_byte &&
                          header.end_byte == type_list.span.end_byte &&
                          arm.span.end_byte == body.span.end_byte &&
                          valid_type_list?(type_list) &&
                          valid_arm_header_gap?(header, name_span, type_list)
      true
    end

    private def valid_type_list?(type_list : SyntaxNode) : Bool
      refs = type_list.children
      return false if refs.empty?
      paths = refs.map { |ref| @nodes[ref.index.to_i32]? }
      return false if paths.any?(&.nil?)
      resolved = paths.map(&.not_nil!)
      return false unless resolved.all?(&.kind.path?) &&
                          type_list.span.start_byte == resolved.first.span.start_byte &&
                          type_list.span.end_byte == resolved.last.span.end_byte

      resolved.each_cons(2).all? do |pair|
        left = pair[0]
        right = pair[1]
        pipe = @layout.skip_horizontal_only(left.span.end_byte, right.span.start_byte)
        !!(pipe && pipe < right.span.start_byte && @revision.byte_at(pipe) == '|'.ord.to_u8 &&
          @layout.skip_horizontal_only(pipe + 1, right.span.start_byte) == right.span.start_byte)
      end
    end

    private def valid_arm_header_gap?(header : SourceSpan, name_span : SourceSpan, type_list : SyntaxNode) : Bool
      rescue_end = header.start_byte + "rescue".bytesize.to_i64
      return false unless rescue_end < name_span.start_byte &&
                          @layout.skip_horizontal_only(rescue_end, name_span.start_byte) == name_span.start_byte
      colon = @layout.skip_horizontal_only(name_span.end_byte, type_list.span.start_byte)
      return false unless colon && colon < type_list.span.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8
      first_path = @nodes[type_list.children.first.index.to_i32]?
      !!(first_path && @layout.skip_horizontal_only(colon + 1, first_path.span.start_byte) == first_path.span.start_byte)
    end

    private def valid_return?(node : SyntaxNode) : Bool
      return false unless node.kind.return? && node.end_span.nil? && node.name.nil? && node.value.nil? &&
                          node.call_form.nil? && node.name_span.nil? && !node.path_is_absolute &&
                          !node.is_struct && !node.is_abstract && node.visibility.nil? &&
                          node.integer_literal.nil? && node.header_span.nil? && node.block_parameters.empty? &&
                          @source_index.keyword_at?(SourceSpan.new(@revision, node.span.start_byte, node.span.start_byte + "return".bytesize), "return")

      refs = node.children
      return false if refs.size > 1
      keyword_end = node.span.start_byte + "return".bytesize.to_i64
      return node.span.end_byte == keyword_end if refs.empty?

      value = @nodes[refs.first.index.to_i32]?
      !!(value && value.span.start_byte >= keyword_end && value.span.end_byte == node.span.end_byte &&
        @layout.skip_horizontal_only(keyword_end, value.span.start_byte) == value.span.start_byte)
    rescue ArgumentError
      false
    end

    private def valid_protected_unless?(node : SyntaxNode) : Bool
      children = resolved_children(node)
      return false unless children && children.size == 3
      condition, body, nop = children
      return false unless body.kind.return? && valid_return?(body) && nop.kind.nop? && nop.children.empty? &&
                          nop.span.start_byte == condition.span.end_byte && nop.span.end_byte == condition.span.end_byte &&
                          node.end_span.nil? && node.name.nil? && node.value.nil? && node.call_form.nil? &&
                          node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
                          node.visibility.nil? && node.integer_literal.nil? && node.header_span.nil? &&
                          node.span.start_byte == body.span.start_byte && node.span.end_byte == condition.span.end_byte

      unless_spans = @source_index.keyword_spans("unless")
      return false unless unless_spans
      unless_span = unless_spans.find do |span|
        body.span.end_byte <= span.start_byte && span.end_byte <= condition.span.start_byte &&
          @layout.keyword_span_matches?(span, "unless")
      end
      !!(unless_span &&
        @layout.skip_horizontal_only(body.span.end_byte, unless_span.start_byte) == unless_span.start_byte &&
        @layout.skip_horizontal_only(unless_span.end_byte, condition.span.start_byte) == condition.span.start_byte)
    end

    private def owner_route?(begin_index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      direct_method_body_owner?(begin_index, parents, slots) ||
        callback_assignment_owns?(begin_index, parents, slots, require_named_call: false) ||
        proc_assignment_owns?(begin_index, parents, slots)
    end

    private def owner_route?(
      begin_index : Int32,
      parents : Array(Int32),
      slots : Array(Int32),
      proc_assignment : Bool,
    ) : Bool
      proc_assignment || owner_route?(begin_index, parents, slots)
    end

    private def proc_assignment_owns?(begin_index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      begin_node = @nodes[begin_index]?
      return false unless begin_node && begin_node.kind.begin_rescue?

      assignment_index = parents[begin_index]?
      return false unless assignment_index && assignment_index >= 0 && slots[begin_index]? == 1
      assignment = @nodes[assignment_index]?
      return false unless assignment && assignment.kind.assign? && assignment.children.size == 2 &&
                          assignment.children[1] == begin_node.ref
      target = @nodes[assignment.children[0].index.to_i32]?
      return false unless target && target.kind.var? && target.children.empty?
      name = target.name
      return false unless name && name != "_" && !Lexer::KEYWORDS.includes?(name) &&
                          @layout.valid_identifier_spelling?(name, allow_suffix: false) &&
                          @layout.span_matches?(target.span, name) &&
                          @layout.valid_horizontal_assignment_layout?(assignment.span, target.span, begin_node.span)

      body_index = parents[assignment_index]?
      body_slot = slots[assignment_index]?
      return false unless body_index && body_index >= 0 && body_slot && body_slot >= 0
      body = @nodes[body_index]?
      return false unless body && body.kind.proc_literal_body? && body.children[body_slot]? == assignment.ref

      proc_index = parents[body_index]?
      return false unless proc_index && proc_index >= 0
      proc_literal = @nodes[proc_index]?
      return false unless proc_literal && proc_literal.kind.proc_literal? &&
                          proc_literal.children.last? == body.ref && slots[body_index]? == proc_literal.children.size - 1 &&
                          proc_literal.children.size >= 2
      true
    end

    private def proc_expression_root_kind?(node : SyntaxNode) : Bool
      node.kind.in?(SyntaxNodeKind::Expressions, SyntaxNodeKind::ExpressionsParen,
        SyntaxNodeKind::NumberLiteral, SyntaxNodeKind::BoolLiteral, SyntaxNodeKind::NilLiteral,
        SyntaxNodeKind::CharLiteral, SyntaxNodeKind::StringLiteral, SyntaxNodeKind::InstanceVariable,
        SyntaxNodeKind::ClassVariable, SyntaxNodeKind::Path, SyntaxNodeKind::Var,
        SyntaxNodeKind::GenericApplication, SyntaxNodeKind::Call, SyntaxNodeKind::ReadInstanceVar,
        SyntaxNodeKind::NilPredicate, SyntaxNodeKind::And, SyntaxNodeKind::Or, SyntaxNodeKind::Not,
        SyntaxNodeKind::Ternary, SyntaxNodeKind::NilableCast, SyntaxNodeKind::Cast, SyntaxNodeKind::IsAPredicate)
    end

    private def direct_method_body_owner?(begin_index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      parent = parents[begin_index]?
      return false unless parent && parent >= 0
      parent_node = @nodes[parent]?
      return false unless parent_node

      body_index = if parent_node.kind.method_body?
                     parent
                   elsif parent_node.kind.expressions?
                     body = parents[parent]?
                     body_node = body.try { |index| @nodes[index]? }
                     return false unless body && body >= 0 && body_node && body_node.kind.method_body? &&
                                         body_node.children.size == 1 && body_node.children.first == parent_node.ref
                     body
                   else
                     return false
                   end
      body = @nodes[body_index]?
      return false unless body && body.kind.method_body?
      method_index = parents[body_index]?
      return false unless method_index && method_index >= 0
      valid_nominal_method_owner?(method_index, parents)
    end

    private def callback_assignment_owns?(
      begin_index : Int32,
      parents : Array(Int32),
      slots : Array(Int32),
      require_named_call : Bool,
    ) : Bool
      begin_node = @nodes[begin_index]?
      return false unless begin_node
      assignment_index = parents[begin_index]?
      return false unless assignment_index && assignment_index >= 0 && slots[begin_index]? == 1
      assignment = @nodes[assignment_index]?
      return false unless assignment && assignment.kind.assign? && assignment.children.size == 2 &&
                          assignment.children[1] == begin_node.ref
      target = @nodes[assignment.children[0].index.to_i32]?
      return false unless target && target.kind.var? && target.children.empty?
      target_name = target.name
      return false unless target_name &&
                          @layout.valid_identifier_spelling?(target_name, allow_suffix: false) &&
                          @layout.span_matches?(target.span, target_name) &&
                          @layout.valid_horizontal_assignment_layout?(assignment.span, target.span, begin_node.span)

      outer_block_index = parents[assignment_index]?
      assignment_slot = slots[assignment_index]?
      return false unless outer_block_index && outer_block_index >= 0 && assignment_slot && assignment_slot >= 0
      outer_block = @nodes[outer_block_index]?
      return false unless outer_block && outer_block.kind.block? && outer_block.children.includes?(assignment.ref)

      call_block_index = parents[outer_block_index]?
      return false unless call_block_index && call_block_index >= 0 && slots[outer_block_index]? == 1
      call_block = @nodes[call_block_index]?
      return false unless call_block && call_block.kind.call_with_block? && call_block.children.size == 2 &&
                          call_block.children[1] == outer_block.ref
      outer_call = @nodes[call_block.children[0].index.to_i32]?
      return false unless outer_call && outer_call.kind.call? && outer_call.receiver_call_block_owner? &&
                          @source_index.do_block_owns_body_span?(outer_block.span, begin_node.span)

      return false unless method_body_for_call_block(call_block_index, parents, slots).try do |method_body_index|
                            method_index = parents[method_body_index]?
                            method_index && method_index >= 0 && valid_nominal_method_owner?(method_index, parents)
                          end == true

      return true unless require_named_call
      protected_call = begin_node.children.first?.try { |ref| @nodes[ref.index.to_i32]? }
      return false unless protected_call && protected_call.kind.call? &&
                          @source_index.has_named_call?(protected_call.span) &&
                          @source_index.call_at(protected_call.span).try do |fact|
                            same_span?(fact.call_span, protected_call.span) && fact.call_form == protected_call.call_form
                          end == true
      true
    end

    private def method_body_for_call_block(
      call_block_index : Int32,
      parents : Array(Int32),
      slots : Array(Int32),
    ) : Int32?
      parent = parents[call_block_index]?
      return nil unless parent && parent >= 0
      parent_node = @nodes[parent]?
      return nil unless parent_node
      if parent_node.kind.method_body?
        return parent if parent_node.children.size == 1 && parent_node.children.first?.try(&.index.to_i32) == call_block_index
        return nil
      end
      call_block_slot = slots[call_block_index]?
      return nil unless parent_node.kind.expressions? && call_block_slot && call_block_slot >= 0 &&
                        parent_node.children.includes?(@nodes[call_block_index].ref)
      body_index = parents[parent]?
      return nil unless body_index && body_index >= 0
      body = @nodes[body_index]?
      return nil unless body && body.kind.method_body? && body.children.size == 1 && body.children.first == parent_node.ref
      body_index
    end

    private def valid_nominal_method_owner?(method_index : Int32, parents : Array(Int32)) : Bool
      method = @nodes[method_index]?
      return false unless method && method.kind.method_def? && method.children.size == 2 &&
                          method.children[0].index.to_i32 >= 0 && method.children[1].index.to_i32 >= 0
      body = @nodes[method.children[1].index.to_i32]?
      return false unless body && body.kind.method_body? &&
                          ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout).valid?(method_index, parents, allow_visibility_wrapper: true) &&
                          valid_method_source_owner?(method)

      method_parent = parents[method_index]?
      return false unless method_parent && method_parent >= 0
      member_index = method_parent
      member = @nodes[member_index]?
      return false unless member
      if member.kind.visibility_modifier?
        return true
      end
      !same_line_visibility_prefix?(method.span.start_byte)
    end

    private def valid_method_source_owner?(method : SyntaxNode) : Bool
      name = method.name
      name_span = method.name_span
      signature = method.children.first?.try { |ref| @nodes[ref.index.to_i32]? }
      !!(name && name_span && signature && signature.kind.method_signature? &&
        @layout.span_matches?(name_span, name) && @layout.keyword_matches_at?(method.span.start_byte, "def") &&
        @layout.skip_complete_syntax_trivia(method.span.start_byte + "def".bytesize, name_span.start_byte) == name_span.start_byte &&
        name_span.end_byte <= signature.span.start_byte &&
        @layout.skip_complete_syntax_trivia(name_span.end_byte, signature.span.start_byte) == signature.span.start_byte)
    end

    private def same_line_visibility_prefix?(method_start : Int64) : Bool
      bytes = @revision.bytes
      line_start = method_start.to_i32
      while line_start > 0 && bytes[line_start - 1] != 0x0a_u8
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
      String.new(bytes[prefix_start...prefix_end]).in?("private", "protected")
    end

    private def contains_attached_block?(node : SyntaxNode) : Bool
      pending = node.children.map(&.index.to_i32)
      until pending.empty?
        index = pending.pop
        child = @nodes[index]?
        next unless child
        return true if child.kind.in?(SyntaxNodeKind::Block, SyntaxNodeKind::CallWithBlock)
        child.children.each { |ref| pending << ref.index.to_i32 }
      end
      false
    end

    private def descendant_begin?(node : SyntaxNode, excluded : NodeRef) : Bool
      pending = node.children.map(&.index.to_i32)
      until pending.empty?
        index = pending.pop
        child = @nodes[index]?
        next unless child
        return true if child.ref != excluded && child.kind.begin_rescue?
        child.children.each { |ref| pending << ref.index.to_i32 }
      end
      false
    end

    private def collect_direct_family_tags(begin_node : SyntaxNode) : Nil
      begin_node.children.each_with_index do |arm_ref, slot|
        next if slot == 0

        arm_index = arm_ref.index.to_i32
        arm = @nodes[arm_index]?
        next unless arm && arm.kind.rescue_arm? && @parents[arm_index]? == begin_node.ref.index.to_i32 &&
                    @slots[arm_index]? == slot

        @admitted_family_tag_indices << arm_index
        type_list_ref = arm.children.first?
        next unless type_list_ref

        type_list_index = type_list_ref.index.to_i32
        type_list = @nodes[type_list_index]?
        next unless type_list && type_list.kind.rescue_type_list? &&
                    @parents[type_list_index]? == arm_index && @slots[type_list_index]? == 0

        @admitted_family_tag_indices << type_list_index
      end
    end

    private def has_required_separator?(start : Int64, finish : Int64) : Bool
      return false unless start >= 0 && start < finish && finish <= @revision.byte_size
      return false unless @layout.skip_complete_control_separators(start, finish) == finish

      cursor = start
      separated = false
      while cursor < finish
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8
          cursor += 1
        when 0x0a_u8, ';'.ord.to_u8
          separated = true
          cursor += 1
        when 0x0d_u8
          return false unless cursor + 1 < finish && @revision.byte_at(cursor + 1) == 0x0a_u8
          separated = true
          cursor += 2
        when '#'.ord.to_u8
          cursor += 1
          while cursor < finish && !@revision.byte_at(cursor).in?(0x0a_u8, 0x0d_u8)
            cursor += 1
          end
        else
          return false
        end
      end
      separated
    end

    private def build_parent_routes : Bool
      counts = Array(Int32).new(@nodes.size, 0)
      @nodes.each_with_index do |node, parent|
        node.children.each_with_index do |ref, slot|
          child_index = ref.index.to_i32
          unless child_index >= 0 && child_index < @nodes.size && @nodes[child_index].ref == ref
            return false
          end
          counts[child_index] += 1
          if counts[child_index] > 1
            return false
          end
          @parents[child_index] = parent.to_i32
          @slots[child_index] = slot.to_i32
        end
      end
      root_index = @root.index.to_i32
      unless root_index >= 0 && root_index < @nodes.size && @nodes[root_index].ref == @root && counts[root_index] == 0
        return false
      end
      roots = [] of Int32
      counts.each_index do |index|
        roots << index.to_i32 if counts[index] == 0
      end
      return false unless roots == [root_index]
      valid = counts.each_with_index.all? { |count, index| index == root_index || count == 1 }
      valid
    end

    private def unique_root_matches?(parents : Array(Int32), slots : Array(Int32)) : Bool
      return false unless parents.size == @nodes.size && slots.size == @nodes.size
      roots = [] of Int32
      parents.each_with_index do |parent, index|
        slot = slots[index]?
        return false unless slot
        if parent == -1
          return false unless slot == -1
          roots << index.to_i32
        else
          return false unless parent >= 0 && parent < @nodes.size && slot >= 0
        end
      end
      roots.size == 1 && roots.first == @root.index && @nodes[roots.first].ref == @root
    end

    private def same_parent_index?(parents : Array(Int32)) : Bool
      parents == @parents
    end

    private def resolved_children(node : SyntaxNode) : Array(SyntaxNode)?
      children = [] of SyntaxNode
      node.children.each do |ref|
        child = @nodes[ref.index.to_i32]?
        return nil unless child && child.ref == ref
        children << child
      end
      children
    end

    private def lexical_begin_at(offset : Int64) : SourceSpan?
      return nil unless @layout.keyword_matches_at?(offset, "begin")
      SourceSpan.new(@revision, offset, offset + "begin".bytesize)
    rescue ArgumentError
      nil
    end

    private def root_node : SyntaxNode?
      index = @root.index.to_i32
      index >= 0 ? @nodes[index]? : nil
    end

    private def root_span : SourceSpan?
      root_node.try(&.span)
    end

    private def mark_unadmitted(node : SyntaxNode?, span : SourceSpan?) : Nil
      if @first_unadmitted.nil? || (node && node.span.start_byte < @first_unadmitted.not_nil!.span.start_byte)
        @first_unadmitted = node
      end
      if span && (@first_unadmitted_span.nil? || span.start_byte < @first_unadmitted_span.not_nil!.start_byte)
        @first_unadmitted_span = span
      end
      if @first_unadmitted.nil? && root_node
        @first_unadmitted = root_node
      end
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end
  end
end
