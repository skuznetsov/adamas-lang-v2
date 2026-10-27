require "set"

module AdamasV2
  # Reconciles Begin expressions and explicit/implicit handlers with
  # authenticated code-scope keyword facts and exact source regions. The
  # handler-specific queries remain available to consumers that need them.
  private class ExceptionHandlerOwnershipValidator
    ERROR = "exception handler requires exact source-owned delimiters and body regions"

    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @source_index : ExceptionHandlerSourceIndex
    @layout : SyntaxSourceLayout
    @call_block_source_shape_validator : CallBlockSourceShapeValidator?
    @parents : Array(Int32)
    @slots : Array(Int32)
    @routes_complete : Bool
    @family_indices : Set(Int32)
    @implicit_handler_indices : Set(Int32)
    @proc_assignment_route_indices : Set(Int32)
    @begin_expression_indices : Set(Int32)
    @admitted_family_tag_indices : Set(Int32)
    @first_unadmitted : SyntaxNode?
    @first_unadmitted_span : SourceSpan?

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @source_index : ExceptionHandlerSourceIndex,
    )
      @layout = SyntaxSourceLayout.new(@revision, @nodes)
      @call_block_source_shape_validator = nil
      @parents = Array(Int32).new(@nodes.size, -1)
      @slots = Array(Int32).new(@nodes.size, -1)
      @family_indices = Set(Int32).new
      @implicit_handler_indices = Set(Int32).new
      @proc_assignment_route_indices = Set(Int32).new
      @begin_expression_indices = Set(Int32).new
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
    def proc_assignment_route?(handler_index : Int32) : Bool
      @routes_complete && @first_unadmitted.nil? && @proc_assignment_route_indices.includes?(handler_index)
    end

    def proc_body_expression_edge?(parent_index : Int32, child_slot : Int32) : Bool
      return false unless @routes_complete && @first_unadmitted.nil?
      handler_index = body_handler_index(parent_index, child_slot)
      !!(handler_index && @family_indices.includes?(handler_index) &&
        source_owned_handler?(handler_index, @parents) && proc_owned_handler?(handler_index))
    end

    def handler_body_expression_edge?(parent_index : Int32, child_slot : Int32) : Bool
      return false unless @routes_complete && @first_unadmitted.nil?
      handler_index = body_handler_index(parent_index, child_slot)
      !!(handler_index && @family_indices.includes?(handler_index) &&
        source_owned_handler?(handler_index, @parents))
    end

    def authenticated_handler?(handler_index : Int32) : Bool
      @routes_complete && @first_unadmitted.nil? && @family_indices.includes?(handler_index) &&
        source_owned_handler?(handler_index, @parents)
    end

    def authenticated_begin_expression?(begin_index : Int32) : Bool
      @routes_complete && @first_unadmitted.nil? && @begin_expression_indices.includes?(begin_index)
    end

    def proc_body_begin_expression?(begin_index : Int32) : Bool
      authenticated_begin_expression?(begin_index) && proc_owned_expression_path?(begin_index)
    end

    def nominal_method_handler?(handler_index : Int32) : Bool
      return false unless authenticated_handler?(handler_index)
      cursor = handler_index
      seen = Set(Int32).new
      loop do
        return false unless seen.add?(cursor)
        parent = @parents[cursor]?
        return false unless parent && parent >= 0
        parent_node = @nodes[parent]?
        return false unless parent_node
        case parent_node.kind
        when .method_body?
          method_index = @parents[parent]?
          return false unless method_index && method_index >= 0
          return valid_nominal_method_owner?(method_index, @parents)
        when .function_body?, .function_def?, .proc_literal?
          return false
        else
          cursor = parent
        end
      end
    end

    # Direct source-owned method statements remain a separate Yield corridor.
    def direct_method_statement_owner?(node_index : Int32) : Bool
      return false unless @routes_complete && @first_unadmitted.nil?
      return false unless node_index >= 0 && node_index < @nodes.size

      node = @nodes[node_index]?
      return false unless node && node.kind.in?(SyntaxNodeKind::ExceptionHandler, SyntaxNodeKind::Yield)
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
        unless node && node.kind.exception_handler? && valid_handler?(index, @parents, @slots)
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
      handler_index = @parents[call_index]?
      return false unless handler_index && handler_index >= 0 && @slots[call_index]? == 0
      handler_node = @nodes[handler_index]?
      return false unless handler_node && handler_node.kind.exception_handler? && @family_indices.includes?(handler_index)
      return false unless handler_node.children.first? == call.ref &&
                          @source_index.has_named_call?(call_span) &&
                          @source_index.call_at(call_span).try do |fact|
                            same_span?(fact.call_span, call_span) && fact.call_form == call.call_form
                          end == true

      proc_assignment_route?(handler_index) ||
        callback_assignment_owns?(handler_index, @parents, @slots, require_named_call: true)
    end

    private def inventory_source_and_family : Nil
      unless @routes_complete && @source_index.source_inventory_complete?
        mark_unadmitted(root_node, root_span)
        return
      end

      handlers = [] of Int32
      begin_expressions = [] of Int32
      rescue_arms = [] of Int32
      type_lists = [] of Int32
      else_arms = [] of Int32
      ensure_arms = [] of Int32
      legacy_nodes = [] of Int32
      @nodes.each_with_index do |node, index|
        case node.kind
        when .exception_handler?
          handlers << index.to_i32
        when .begin_expression?
          begin_expressions << index.to_i32
        when .rescue_arm?
          rescue_arms << index.to_i32
        when .rescue_type_list?
          type_lists << index.to_i32
        when .exception_else_arm?
          else_arms << index.to_i32
        when .exception_ensure_arm?
          ensure_arms << index.to_i32
        when .begin_rescue?, .begin_ensure?, .ensure_arm?
          legacy_nodes << index.to_i32
        end
      end

      legacy_nodes.each do |index|
        node = @nodes[index]?
        mark_unadmitted(node, node.try(&.span))
      end

      begin_facts = @source_index.keyword_facts("begin").not_nil!
      rescue_facts = @source_index.keyword_facts("rescue").not_nil!
      else_facts = @source_index.keyword_facts("else").not_nil!
      ensure_facts = @source_index.keyword_facts("ensure").not_nil!

      begin_fact_counts = keyword_fact_span_counts(begin_facts)
      rescue_fact_counts = keyword_fact_span_counts(rescue_facts)
      else_fact_counts = keyword_fact_span_counts(else_facts)
      ensure_fact_counts = keyword_fact_span_counts(ensure_facts)
      begin_owner_header_counts = Hash(Tuple(Int64, Int64), Int32).new(0)
      handlers.each do |index|
        header = @nodes[index]?.try(&.header_span)
        increment_span_count(begin_owner_header_counts, header) if header
      end

      explicit_begin_counts = Hash(Tuple(Int64, Int64), Int32).new(0)
      rescue_key_counts = Hash(Tuple(Int64, Int64), Int32).new(0)
      else_key_counts = Hash(Tuple(Int64, Int64), Int32).new(0)
      ensure_key_counts = Hash(Tuple(Int64, Int64), Int32).new(0)

      handlers.each do |index|
        node = @nodes[index]?
        unless node && valid_handler?(index, @parents, @slots)
          mark_unadmitted(node, node.try(&.header_span) || node.try(&.span))
          next
        end

        if header = node.header_span
          increment_span_count(explicit_begin_counts, header)
        else
          @implicit_handler_indices << index
        end
        @family_indices << index
        @proc_assignment_route_indices << index if proc_assignment_owns?(index, @parents, @slots)

        node.children.skip(1).each do |arm_ref|
          arm_index = arm_ref.index.to_i32
          arm = @nodes[arm_index]?
          arm_slot = @slots[arm_index]?
          unless arm && @parents[arm_index]? == index && arm_slot && arm_slot > 0
            mark_unadmitted(arm, arm.try(&.header_span) || arm.try(&.span))
            next
          end

          case arm.kind
          when .rescue_arm?
            header = arm.header_span
            keyword = header.try do |span|
              SourceSpan.new(@revision, span.start_byte, span.start_byte + "rescue".bytesize.to_i64)
            end
            if keyword
              increment_span_count(rescue_key_counts, keyword)
            else
              mark_unadmitted(arm, arm.span)
            end
            @admitted_family_tag_indices << arm_index
            if type_ref = arm.children.first?.try { |ref| @nodes[ref.index.to_i32]? }
              if type_ref.kind.rescue_type_list? && @parents[type_ref.ref.index.to_i32]? == arm_index &&
                 @slots[type_ref.ref.index.to_i32]? == 0
                @admitted_family_tag_indices << type_ref.ref.index.to_i32
              end
            end
          when .exception_else_arm?
            header = arm.header_span
            if header
              increment_span_count(else_key_counts, header)
            else
              mark_unadmitted(arm, arm.span)
            end
            @admitted_family_tag_indices << arm_index
          when .exception_ensure_arm?
            header = arm.header_span
            if header
              increment_span_count(ensure_key_counts, header)
            else
              mark_unadmitted(arm, arm.span)
            end
            @admitted_family_tag_indices << arm_index
          else
            mark_unadmitted(arm, arm.span)
          end
        end
      end

      begin_expressions.each do |index|
        node = @nodes[index]?
        unless node && valid_begin_expression?(node)
          mark_unadmitted(node, node.try(&.header_span) || node.try(&.span))
          next
        end
        @begin_expression_indices << index
        header = node.header_span
        if header
          increment_span_count(begin_owner_header_counts, header)
          increment_span_count(explicit_begin_counts, header)
        else
          mark_unadmitted(node, node.span)
        end
      end

      begin_facts.each do |fact|
        matches = span_count(begin_owner_header_counts, fact.span)
        explicit_matches = span_count(explicit_begin_counts, fact.span)
        source_matches = span_count(begin_fact_counts, fact.span)
        mark_unadmitted(root_node, fact.span) unless matches == 1 && explicit_matches == 1 && source_matches == 1
      end
      explicit_begin_counts.each do |key, count|
        next if count == 1 && (begin_fact_counts[key]? || 0) == 1
        mark_unadmitted(root_node, nil)
      end

      rescue_facts.each do |fact|
        mark_unadmitted(root_node, fact.span) unless span_count(rescue_key_counts, fact.span) == 1 &&
                                                     span_count(rescue_fact_counts, fact.span) == 1
      end
      rescue_key_counts.each do |key, count|
        next if count == 1 && (rescue_fact_counts[key]? || 0) == 1
        mark_unadmitted(root_node, SourceSpan.new(@revision, key[0], key[1]))
      end

      ensure_facts.each do |fact|
        mark_unadmitted(root_node, fact.span) unless span_count(ensure_key_counts, fact.span) == 1 &&
                                                     span_count(ensure_fact_counts, fact.span) == 1
      end
      ensure_key_counts.each do |key, count|
        next if count == 1 && (ensure_fact_counts[key]? || 0) == 1
        mark_unadmitted(root_node, SourceSpan.new(@revision, key[0], key[1]))
      end

      # `else` is also owned by If and Case. Every exception else wrapper must
      # be unique and exact, but the shared keyword inventory is not an else
      # owner table for the other constructs.
      else_arms.each do |index|
        arm = @nodes[index]?
        header = arm.try(&.header_span)
        matches = header.try { |span| span_count(else_fact_counts, span) }
        owned = header.try { |span| span_count(else_key_counts, span) }
        mark_unadmitted(arm, header || arm.try(&.span)) unless matches == 1 && owned == 1
      end

      (rescue_arms + type_lists + else_arms + ensure_arms).each do |index|
        next if @admitted_family_tag_indices.includes?(index)
        node = @nodes[index]?
        mark_unadmitted(node, node.try(&.header_span) || node.try(&.span))
      end

      handlers.each do |index|
        next if @family_indices.includes?(index)
        node = @nodes[index]?
        mark_unadmitted(node, node.try(&.header_span) || node.try(&.span))
      end
    end

    private def valid_begin_expression?(node : SyntaxNode) : Bool
      return false unless node.kind.begin_expression? && node.children.size == 1
      header = node.header_span
      ending = node.end_span
      body = node.children.first?.try { |ref| @nodes[ref.index.to_i32]? }
      return false unless header && ending && body && handler_body_root?(body)
      return false unless @source_index.keyword_fact_at?(header, "begin") &&
                          @source_index.keyword_fact_at?(ending, "end") &&
                          @source_index.same_code_scope?(header, "begin", ending, "end")
      return false unless node.span.start_byte == header.start_byte && node.span.end_byte == ending.end_byte
      valid_handler_region?(body, header.end_byte, ending.start_byte)
    rescue ArgumentError
      false
    end

    private def valid_handler?(handler_index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      handler = @nodes[handler_index]?
      return false unless handler && handler.kind.exception_handler?
      children = resolved_children(handler)
      return false unless children && children.size >= 2
      protected_body = children.first?
      return false unless protected_body && handler_body_root?(protected_body)

      explicit = !handler.header_span.nil?
      return false if explicit != !handler.end_span.nil?
      implicit_owner : Tuple(SyntaxNode, SourceSpan, Int64, SourceSpan, String)? = nil
      implicit_owner = implicit_owner_details(handler_index, parents, slots) unless explicit
      return false unless explicit || implicit_owner
      closing_span = handler.end_span
      closing_span = implicit_owner.not_nil![1] unless explicit
      delimiter_start = if explicit
                          header = handler.header_span.not_nil!
                          return false unless @source_index.keyword_fact_at?(header, "begin") &&
                                              @layout.keyword_span_matches?(header, "begin")
                          header.end_byte
                        else
                          return false unless implicit_owner
                          implicit_owner.not_nil![2]
                        end
      return false unless closing_span
      end_fact = @source_index.keyword_fact_at?(closing_span, "end")
      return false unless end_fact
      scope_anchor = if explicit
                       handler.header_span.not_nil!
                     else
                       implicit_owner.not_nil![3]
                     end
      return false unless scope_anchor
      scope_spelling = explicit ? "begin" : implicit_owner.not_nil![4]
      scope_fact = @source_index.keyword_fact_at?(scope_anchor, scope_spelling)
      return false unless scope_fact && scope_fact.code_scope_id == end_fact.code_scope_id

      if explicit
        return false unless handler.span.start_byte == handler.header_span.not_nil!.start_byte &&
                            handler.span.end_byte == closing_span.end_byte &&
                            handler.span.end_byte > closing_span.start_byte
      else
        return false unless handler.span.start_byte == protected_body.span.start_byte &&
                            handler.span.end_byte == closing_span.start_byte
        owner = implicit_owner.not_nil![0]
        return false unless owner.span.end_byte == closing_span.end_byte
        if scope_spelling == "def"
          body = @nodes[parents[handler_index]? || -1]?
          return false unless body && body.kind.in?(SyntaxNodeKind::MethodBody, SyntaxNodeKind::FunctionBody) &&
                              body.children.size == 1 && body.children.first == handler.ref && same_span?(body.span, handler.span)
        else
          return false unless scope_spelling == "do" && owner.kind.block? && owner.children.size == 1 &&
                              owner.children.first == handler.ref
        end
      end

      rescue_count = 0
      catch_all_seen = false
      else_seen = false
      ensure_seen = false
      children.skip(1).each_with_index do |arm, offset|
        arm_index = arm.ref.index.to_i32
        return false unless parents[arm_index]? == handler_index && slots[arm_index]? == offset + 1
        header = arm.header_span
        return false unless header

        case arm.kind
        when .rescue_arm?
          return false if else_seen || ensure_seen || catch_all_seen
          rescue_count += 1
          body_slot = rescue_body_slot(arm)
          return false unless body_slot
          type_list = if body_slot == 1
                        @nodes[arm.children.first.index.to_i32]?
                      else
                        nil
                      end
          return false if body_slot == 1 && (!type_list || !type_list.kind.rescue_type_list? ||
                          parents[type_list.ref.index.to_i32]? != arm_index || slots[type_list.ref.index.to_i32]? != 0)
          catch_all_seen = type_list.nil?
          keyword = SourceSpan.new(@revision, header.start_byte, header.start_byte + "rescue".bytesize.to_i64)
          return false unless @source_index.keyword_fact_at?(keyword, "rescue") &&
                              same_keyword_scope?(scope_anchor, scope_spelling, keyword, "rescue")
          body = @nodes[arm.children[body_slot].index.to_i32]?
          return false unless body && valid_handler_region?(body, header.end_byte, next_handler_boundary(children, offset + 1, closing_span.start_byte))
        when .exception_else_arm?
          return false if else_seen || ensure_seen || rescue_count == 0
          else_seen = true
          return false unless @source_index.keyword_fact_at?(header, "else") &&
                              same_keyword_scope?(scope_anchor, scope_spelling, header, "else")
          body = @nodes[arm.children.first.index.to_i32]?
          return false unless body && valid_handler_region?(body, header.end_byte, next_handler_boundary(children, offset + 1, closing_span.start_byte))
        when .exception_ensure_arm?
          return false if ensure_seen
          ensure_seen = true
          return false unless @source_index.keyword_fact_at?(header, "ensure") &&
                              same_keyword_scope?(scope_anchor, scope_spelling, header, "ensure")
          body = @nodes[arm.children.first.index.to_i32]?
          return false unless body && valid_handler_region?(body, header.end_byte, next_handler_boundary(children, offset + 1, closing_span.start_byte))
        else
          return false
        end
      end
      return false if rescue_count == 0 && !ensure_seen
      return false unless valid_handler_region?(protected_body, delimiter_start, first_handler_boundary(children, closing_span.start_byte))
      return false unless same_code_scope_for_handler?(handler, scope_anchor, scope_spelling, closing_span)

      true
    rescue ArgumentError
      false
    end

    private def handler_body_root?(node : SyntaxNode) : Bool
      !node.kind.in?(SyntaxNodeKind::RescueArm, SyntaxNodeKind::RescueTypeList,
        SyntaxNodeKind::ExceptionElseArm, SyntaxNodeKind::ExceptionEnsureArm,
        SyntaxNodeKind::BeginRescue, SyntaxNodeKind::BeginEnsure, SyntaxNodeKind::EnsureArm)
    end

    private def valid_handler_region?(body : SyntaxNode, preceding_end : Int64, next_start : Int64) : Bool
      return false if preceding_end > next_start || body.span.start_byte < preceding_end || body.span.end_byte > next_start
      if body.kind.nop?
        return body.children.empty? && body.span.start_byte == next_start && body.span.end_byte == next_start &&
          has_required_separator?(preceding_end, next_start)
      end
      body_consumed_end = @layout.expression_consumed_end(body, @nodes)
      return false unless body.span.start_byte < body.span.end_byte && body_consumed_end &&
                          body.span.end_byte <= body_consumed_end && body_consumed_end <= next_start &&
                          has_required_separator?(preceding_end, body.span.start_byte) &&
                          has_required_separator?(body_consumed_end, next_start)

      true
    end

    private def first_handler_boundary(children : Array(SyntaxNode), fallback : Int64) : Int64
      children[1]?.try(&.span.start_byte) || fallback
    end

    private def next_handler_boundary(children : Array(SyntaxNode), next_slot : Int32, fallback : Int64) : Int64
      children[next_slot + 1]?.try(&.span.start_byte) || fallback
    end

    private def rescue_body_slot(arm : SyntaxNode) : Int32?
      return nil unless arm.kind.rescue_arm?
      if first = arm.children.first?.try { |ref| @nodes[ref.index.to_i32]? }
        return 1 if first.kind.rescue_type_list? && arm.children.size == 2
      end
      arm.children.size == 1 ? 0 : nil
    end

    private def body_handler_index(parent_index : Int32, child_slot : Int32) : Int32?
      return nil unless parent_index >= 0 && parent_index < @nodes.size
      parent = @nodes[parent_index]?
      return nil unless parent
      if parent.kind.exception_handler?
        return parent_index if child_slot == 0
        return nil
      end

      body_slot = if parent.kind.rescue_arm?
                    rescue_body_slot(parent)
                  elsif parent.kind.in?(SyntaxNodeKind::ExceptionElseArm, SyntaxNodeKind::ExceptionEnsureArm)
                    parent.children.size == 1 ? 0 : nil
                  else
                    nil
                  end
      return nil unless body_slot == child_slot
      handler_index = @parents[parent_index]?
      handler_slot = @slots[parent_index]?
      return nil unless handler_index && handler_index >= 0 && handler_slot && handler_slot > 0
      handler = @nodes[handler_index]?
      return nil unless handler && handler.kind.exception_handler? &&
                        handler.children[handler_slot]? == parent.ref
      handler_index
    end

    private def same_keyword_scope?(
      anchor : SourceSpan,
      anchor_spelling : String,
      keyword : SourceSpan,
      spelling : String,
    ) : Bool
      @source_index.same_code_scope?(anchor, anchor_spelling, keyword, spelling)
    end

    private def same_code_scope_for_handler?(
      handler : SyntaxNode,
      anchor : SourceSpan,
      anchor_spelling : String,
      ending : SourceSpan,
    ) : Bool
      return false unless same_keyword_scope?(anchor, anchor_spelling, ending, "end")
      handler.children.skip(1).all? do |ref|
        arm = @nodes[ref.index.to_i32]?
        header = arm.try(&.header_span)
        next false unless arm && header
        spelling = case arm.kind
                   when .rescue_arm?           then "rescue"
                   when .exception_else_arm?   then "else"
                   when .exception_ensure_arm? then "ensure"
                   else                             next false
                   end
        keyword = if spelling == "rescue"
                    SourceSpan.new(@revision, header.start_byte, header.start_byte + "rescue".bytesize.to_i64)
                  else
                    header
                  end
        same_keyword_scope?(anchor, anchor_spelling, keyword, spelling)
      end
    end

    private def implicit_definition_details(
      handler_index : Int32,
      parents : Array(Int32),
    ) : Tuple(SyntaxNode, SourceSpan, Int64)?
      body_index = parents[handler_index]?
      return nil unless body_index && body_index >= 0
      body = @nodes[body_index]?
      return nil unless body && body.kind.in?(SyntaxNodeKind::MethodBody, SyntaxNodeKind::FunctionBody) &&
                        body.children.size == 1 && body.children.first == @nodes[handler_index].ref
      definition_index = parents[body_index]?
      return nil unless definition_index && definition_index >= 0
      definition = @nodes[definition_index]?
      return nil unless definition && definition.kind.in?(SyntaxNodeKind::MethodDef, SyntaxNodeKind::FunctionDef)

      signature_index = if definition.kind.method_def?
                          first = definition.children.first?.try { |ref| @nodes[ref.index.to_i32]? }
                          has_receiver = first.try(&.kind.method_self_receiver?) || false
                          return nil unless definition.children.size == (has_receiver ? 3 : 2)
                          has_receiver ? 1 : 0
                        elsif definition.kind.function_def? && definition.children.size == 2
                          0
                        else
                          return nil
                        end
      signature = @nodes[definition.children[signature_index].index.to_i32]?
      return nil unless signature && signature.kind.in?(SyntaxNodeKind::MethodSignature, SyntaxNodeKind::FunctionSignature)
      body_slot = definition.children.index(body.ref)
      return nil unless body_slot == definition.children.size - 1

      ending = if definition.kind.method_def?
                 definition.end_span
               else
                 return nil if definition.span.end_byte < 3
                 SourceSpan.new(@revision, definition.span.end_byte - 3, definition.span.end_byte)
               end
      return nil unless ending && @layout.keyword_span_matches?(ending, "end") &&
                        definition.span.end_byte == ending.end_byte &&
                        @source_index.keyword_fact_at?(ending, "end")
      return nil unless @layout.complete_statement_separator_gap?(signature.span.end_byte, body.span.start_byte)
      {definition, ending, signature.span.end_byte}
    rescue ArgumentError
      nil
    end

    private def definition_keyword_span(handler_index : Int32, parents : Array(Int32)) : SourceSpan?
      details = implicit_definition_details(handler_index, parents)
      return nil unless details
      definition = details[0]
      span = SourceSpan.new(@revision, definition.span.start_byte, definition.span.start_byte + "def".bytesize.to_i64)
      @source_index.keyword_fact_at?(span, "def") ? span : nil
    rescue ArgumentError
      nil
    end

    private def implicit_owner_details(
      handler_index : Int32,
      parents : Array(Int32),
      slots : Array(Int32),
    ) : Tuple(SyntaxNode, SourceSpan, Int64, SourceSpan, String)?
      if definition = implicit_definition_details(handler_index, parents)
        anchor = definition_keyword_span(handler_index, parents)
        return {definition[0], definition[1], definition[2], anchor, "def"} if anchor
        return nil
      end

      if call_block = implicit_call_block_details(handler_index, parents, slots)
        block, ending, body_start, anchor = call_block
        return {block, ending, body_start, anchor, "do"}
      end

      nil
    rescue ArgumentError
      nil
    end

    private def implicit_call_block_details(
      handler_index : Int32,
      parents : Array(Int32),
      slots : Array(Int32),
    ) : Tuple(SyntaxNode, SourceSpan, Int64, SourceSpan)?
      handler = @nodes[handler_index]?
      return nil unless handler && handler.kind.exception_handler? && handler.header_span.nil? && handler.end_span.nil?
      return nil unless handler.children.size >= 2

      block_index = parents[handler_index]?
      return nil unless block_index && block_index >= 0 && slots[handler_index]? == 0
      block = @nodes[block_index]?
      return nil unless block && block.kind.block? && block.children.size == 1 && block.children.first == handler.ref

      wrapper_index = parents[block_index]?
      return nil unless wrapper_index && wrapper_index >= 0 && slots[block_index]? == 1
      wrapper = @nodes[wrapper_index]?
      return nil unless wrapper && wrapper.kind.call_with_block? && wrapper.children.size == 2 &&
                        wrapper.children[1] == block.ref
      call = @nodes[wrapper.children[0].index.to_i32]?
      return nil unless call && call.kind.call?

      validator = @call_block_source_shape_validator ||= CallBlockSourceShapeValidator.new(@revision, @layout, @nodes)
      return nil unless validator.valid_wrapper?(wrapper, call, block)

      ending = block.end_span
      return nil unless ending && block.span.start_byte + 2 <= ending.start_byte &&
                        block.span.end_byte == ending.end_byte &&
                        @source_index.keyword_fact_at?(ending, "end") &&
                        @layout.keyword_span_matches?(ending, "end")
      do_keyword = SourceSpan.new(@revision, block.span.start_byte, block.span.start_byte + "do".bytesize.to_i64)
      return nil unless @source_index.keyword_fact_at?(do_keyword, "do") &&
                        @layout.keyword_span_matches?(do_keyword, "do") &&
                        @source_index.same_code_scope?(do_keyword, "do", ending, "end")

      protected_body = @nodes[handler.children.first.index.to_i32]?
      return nil unless protected_body && handler.span.start_byte == protected_body.span.start_byte &&
                        handler.span.end_byte == ending.start_byte &&
                        @source_index.do_block_owns_body_span?(block.span, handler.span)

      body_start = block.header_span.try(&.end_byte) || block.span.start_byte + "do".bytesize.to_i64
      {block, ending, body_start, do_keyword}
    rescue ArgumentError
      nil
    end

    private def source_owned_handler?(handler_index : Int32, parents : Array(Int32)) : Bool
      return false unless @family_indices.includes?(handler_index)
      return true unless @implicit_handler_indices.includes?(handler_index)

      !implicit_owner_details(handler_index, parents, @slots).nil?
    end

    private def handler_descends_through_body?(
      handler_index : Int32,
      ancestor_index : Int32,
      parents : Array(Int32),
      slots : Array(Int32),
    ) : Bool
      cursor = handler_index
      path = [] of Int32
      while cursor != ancestor_index
        parent = parents[cursor]?
        return false unless parent && parent >= 0
        path << cursor
        cursor = parent
        return false if path.size > @nodes.size
      end
      child_index = path.last?
      return false unless child_index
      child_slot = slots[child_index]?
      return false unless child_slot && child_slot >= 0
      direct_child = @nodes[child_index]?
      return false unless direct_child && @nodes[ancestor_index].children[child_slot]? == direct_child.ref
      return true if child_slot == 0

      clause = direct_child
      if clause.kind.rescue_arm?
        body_slot = rescue_body_slot(clause)
        return false unless body_slot
        cursor = handler_index
        while parents[cursor]? != child_index
          parent = parents[cursor]?
          return false unless parent && parent >= 0
          cursor = parent
          return false if cursor == ancestor_index
        end
        slots[cursor]? == body_slot
      elsif clause.kind.in?(SyntaxNodeKind::ExceptionElseArm, SyntaxNodeKind::ExceptionEnsureArm)
        cursor = handler_index
        while parents[cursor]? != child_index
          parent = parents[cursor]?
          return false unless parent && parent >= 0
          cursor = parent
          return false if cursor == ancestor_index
        end
        slots[cursor]? == 0
      else
        false
      end
    end

    private def proc_owned_handler?(handler_index : Int32) : Bool
      proc_owned_expression_path?(handler_index)
    end

    # Walk expression-parent edges to the actual ProcLiteralBody. The syntax
    # and source validators authenticate each intermediate node; this check
    # only ensures that the occurrence remains in that Proc's expression/body
    # corridor and does not cross a method, block, or nested owner boundary.
    private def proc_owned_expression_path?(expression_index : Int32) : Bool
      return false unless expression_index >= 0 && expression_index < @nodes.size
      cursor = expression_index
      seen = Set(Int32).new
      loop do
        return false unless seen.add?(cursor)
        parent_index = @parents[cursor]?
        return false unless parent_index && parent_index >= 0
        slot = @slots[cursor]?
        parent = @nodes[parent_index]?
        child = @nodes[cursor]?
        return false unless slot && slot >= 0 && parent && child && parent.children[slot]? == child.ref

        case parent.kind
        when .proc_literal_body?
          return proc_body_owns_expression?(parent_index, cursor, slot)
        when .exception_handler?
          return false unless @family_indices.includes?(parent_index) &&
                              handler_descends_through_body?(cursor, parent_index, @parents, @slots)
        when .rescue_arm?, .exception_else_arm?, .exception_ensure_arm?
          return false unless handler_arm_body_contains?(cursor, parent_index)
        when .assign?
          return false unless proc_assignment_value_edge?(parent_index, cursor, slot)
        when .expressions?
          # This is the source-separated sequence container produced by the
          # shared statement continuation, not a value-expression grant.
        else
          return false unless SyntaxNodeExpressionValidator.ordinary_expression_kind?(parent.kind)
        end
        cursor = parent_index
      end
    end

    private def proc_body_owns_expression?(body_index : Int32, child_index : Int32, child_slot : Int32) : Bool
      body = @nodes[body_index]?
      child = @nodes[child_index]?
      return false unless body && child && body.kind.proc_literal_body? && child_slot >= 0 &&
                          body.children[child_slot]? == child.ref
      proc_index = @parents[body_index]?
      proc_slot = @slots[body_index]?
      proc_literal = proc_index.try { |index| index >= 0 ? @nodes[index]? : nil }
      return false unless proc_slot && proc_literal && proc_literal.kind.proc_literal? &&
                          proc_literal.children.last? == body.ref && proc_slot == proc_literal.children.size - 1
      refs = proc_literal.children
      return false unless refs.size >= 2
      arrow = refs.first?.try { |ref| @nodes[ref.index.to_i32]? }
      !!(arrow && arrow.kind.proc_literal_arrow? && refs[1...-1].all? do |ref|
        @nodes[ref.index.to_i32]?.try(&.kind.proc_literal_parameter?) == true
      end)
    end

    private def proc_assignment_value_edge?(assignment_index : Int32, child_index : Int32, child_slot : Int32) : Bool
      assignment = @nodes[assignment_index]?
      child = @nodes[child_index]?
      return false unless assignment && child && assignment.kind.assign? && child_slot == 1 &&
                          assignment.children.size == 2 && assignment.children[1]? == child.ref
      target = @nodes[assignment.children[0].index.to_i32]?
      return false unless target && target.kind.var? && target.children.empty?
      name = target.name
      !!(name && name != "_" && ContextualNameGrammar.local_binding_name?(name) &&
        @layout.valid_identifier_spelling?(name, allow_suffix: false) &&
        @layout.span_matches?(target.span, name) &&
        @layout.valid_horizontal_assignment_layout?(assignment.span, target.span, child.span))
    end

    private def handler_arm_body_contains?(descendant_index : Int32, arm_index : Int32) : Bool
      arm = @nodes[arm_index]?
      return false unless arm && arm.kind.in?(SyntaxNodeKind::RescueArm,
                            SyntaxNodeKind::ExceptionElseArm, SyntaxNodeKind::ExceptionEnsureArm)
      body_slot = if arm.kind.rescue_arm?
                    rescue_body_slot(arm)
                  else
                    arm.children.size == 1 ? 0 : nil
                  end
      return false unless body_slot
      cursor = descendant_index
      seen = Set(Int32).new
      loop do
        return false unless seen.add?(cursor)
        parent = @parents[cursor]?
        return false unless parent && parent >= 0
        return @slots[cursor]? == body_slot if parent == arm_index
        cursor = parent
      end
    end

    private def proc_assignment_owns?(handler_index : Int32, parents : Array(Int32), slots : Array(Int32)) : Bool
      handler = @nodes[handler_index]?
      return false unless handler && handler.kind.exception_handler?

      assignment_index = parents[handler_index]?
      return false unless assignment_index && assignment_index >= 0 && slots[handler_index]? == 1
      assignment = @nodes[assignment_index]?
      return false unless assignment && assignment.kind.assign? && assignment.children.size == 2 &&
                          assignment.children[1] == handler.ref
      target = @nodes[assignment.children[0].index.to_i32]?
      return false unless target && target.kind.var? && target.children.empty?
      name = target.name
      return false unless name && name != "_" && ContextualNameGrammar.local_binding_name?(name) &&
                          @layout.valid_identifier_spelling?(name, allow_suffix: false) &&
                          @layout.span_matches?(target.span, name) &&
                          @layout.valid_horizontal_assignment_layout?(assignment.span, target.span, handler.span)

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

    private def keyword_fact_span_counts(
      facts : Array(NamedCallArgumentsScopedKeywordFact),
    ) : Hash(Tuple(Int64, Int64), Int32)
      counts = Hash(Tuple(Int64, Int64), Int32).new(0)
      facts.each { |fact| increment_span_count(counts, fact.span) }
      counts
    end

    private def span_count(counts : Hash(Tuple(Int64, Int64), Int32), span : SourceSpan) : Int32
      counts[span_key(span)]? || 0
    end

    private def increment_span_count(counts : Hash(Tuple(Int64, Int64), Int32), span : SourceSpan) : Nil
      key = span_key(span)
      counts[key] = (counts[key]? || 0) + 1
      nil
    end

    private def span_key(span : SourceSpan) : Tuple(Int64, Int64)
      {span.start_byte, span.end_byte}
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
